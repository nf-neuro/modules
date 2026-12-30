process SEGMENTATION_SAMSEG {
    tag "$meta.id"
    label 'process_high'
    label 'process_high_memory'

    container "freesurfer/freesurfer:7.4.1"

    input:
    tuple val(meta), path(t1), path(flair), path(fs_license)

    output:
    tuple val(meta), path("*__space-t1_label-WMlesion_desc-samseg_mask.nii.gz")    , emit: lesion_mask
    tuple val(meta), path("*__space-t1_seg-WMlesion_desc-samseg_probseg.nii.gz")   , emit: lesion_probseg
    tuple val(meta), path("*__space-t1_desc-samseg_dseg.nii.gz")                   , emit: samseg_dseg
    path "versions.yml"                                                            , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    // --lesion-mask-pattern: one value per input contrast (T1w, then FLAIR), each -1, 0 or 1.
    def lesion_mask_pattern_values = [task.ext.lesion_mask_pattern].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( lesion_mask_pattern_values && !(lesion_mask_pattern_values.size() == 2 && lesion_mask_pattern_values.every{ it in ["-1", "0", "1"] }) ) {
        error "[SEGMENTATION_SAMSEG] ext.lesion_mask_pattern must be 2 values (T1w, then FLAIR), each -1, 0 or 1 (e.g. '0 1'), got: ${task.ext.lesion_mask_pattern}."
    }
    if ( !(task.ext.threshold in [null, ""]) && !(task.ext.threshold.toString().isNumber() && (task.ext.threshold as double) >= 0 && (task.ext.threshold as double) <= 1) ) {
        error "[SEGMENTATION_SAMSEG] ext.threshold must be a number between 0 and 1 (lesion probability), got: ${task.ext.threshold}."
    }
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    def lesion_mask_pattern = lesion_mask_pattern_values ? lesion_mask_pattern_values.join(" ") : "0 1"
    def threshold = !(task.ext.threshold in [null, ""]) ? "--threshold ${task.ext.threshold}" : ""
    def samseg_rng_seed = task.ext.samseg_rng_seed != null ? "--random-seed ${task.ext.samseg_rng_seed}" : ""

    """
    export OMP_NUM_THREADS=$nthreads
    export MKL_NUM_THREADS=$nthreads
    export OPENBLAS_NUM_THREADS=$nthreads
    export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=$nthreads
    export FS_LICENSE=\$PWD/$fs_license

    # SAMSEG reads input arrays directly without resampling/reorienting secondary modalities.
    # Reslice FLAIR onto T1w's voxel grid so differing orientations (e.g. LAS vs RAS) align.
    mri_convert --reslice_like $t1 $flair samseg_flair_in_t1.nii.gz

    # --save-posteriors takes structure-name substrings, not label numbers.
    # Label 99 (lesions) is named "Lesions" in the samseg atlas, written to posteriors/Lesions.mgz.
    run_samseg \
        --input $t1 samseg_flair_in_t1.nii.gz \
        --output samseg_out \
        --lesion \
        --lesion-mask-pattern $lesion_mask_pattern \
        --pallidum-separate \
        --save-posteriors Lesions \
        --threads $nthreads \
        $threshold \
        $samseg_rng_seed

    if [[ ! -f samseg_out/seg.mgz ]]; then
        echo "Error: SAMSEG output seg.mgz is missing." >&2
        exit 1
    fi

    if [[ ! -f samseg_out/posteriors/Lesions.mgz ]]; then
        echo "Error: SAMSEG lesion posterior is missing. Content of samseg_out/posteriors:" >&2
        ls samseg_out/posteriors >&2 || true
        exit 1
    fi

    mri_convert samseg_out/seg.mgz ${prefix}__space-t1_desc-samseg_dseg.nii.gz

    mri_binarize --i samseg_out/seg.mgz --match 99 \
        --o samseg_out/lesion_mask_int.nii.gz
    mri_convert --no_scale 1 --out_data_type uchar \
        -i samseg_out/lesion_mask_int.nii.gz \
        -o ${prefix}__space-t1_label-WMlesion_desc-samseg_mask.nii.gz

    mri_convert samseg_out/posteriors/Lesions.mgz ${prefix}__space-t1_seg-WMlesion_desc-samseg_probseg.nii.gz
    rm -rf samseg_out samseg_flair_in_t1.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        freesurfer: \$(mri_convert -version | grep "freesurfer" | sed -E 's/.* ([0-9.]+).*/\\1/')
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    // --lesion-mask-pattern: one value per input contrast (T1w, then FLAIR), each -1, 0 or 1.
    def lesion_mask_pattern_values = [task.ext.lesion_mask_pattern].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( lesion_mask_pattern_values && !(lesion_mask_pattern_values.size() == 2 && lesion_mask_pattern_values.every{ it in ["-1", "0", "1"] }) ) {
        error "[SEGMENTATION_SAMSEG] ext.lesion_mask_pattern must be 2 values (T1w, then FLAIR), each -1, 0 or 1 (e.g. '0 1'), got: ${task.ext.lesion_mask_pattern}."
    }
    if ( !(task.ext.threshold in [null, ""]) && !(task.ext.threshold.toString().isNumber() && (task.ext.threshold as double) >= 0 && (task.ext.threshold as double) <= 1) ) {
        error "[SEGMENTATION_SAMSEG] ext.threshold must be a number between 0 and 1 (lesion probability), got: ${task.ext.threshold}."
    }

    """
    set +e
    function handle_code () {
    local code=\$?
    ignore=( 1 )
    [[ " \${ignore[@]} " =~ " \$code " ]] || exit \$code
    }
    trap 'handle_code' ERR

    run_samseg --help
    mri_binarize --help
    mri_convert --help

    touch ${prefix}__space-t1_label-WMlesion_desc-samseg_mask.nii.gz
    touch ${prefix}__space-t1_seg-WMlesion_desc-samseg_probseg.nii.gz
    touch ${prefix}__space-t1_desc-samseg_dseg.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        freesurfer: \$(mri_convert -version | grep "freesurfer" | sed -E 's/.* ([0-9.]+).*/\\1/')
    END_VERSIONS
    """
}
