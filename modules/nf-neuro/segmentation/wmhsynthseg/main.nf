process SEGMENTATION_WMHSYNTHSEG {
    tag "$meta.id"
    label 'process_high_memory'

    container "stanislasthoumyre/wmh-synthseg-minimal:1.0.0"

    input:
    tuple val(meta), path(flair)

    output:
    tuple val(meta), path("*__space-flair_seg-wmh_desc-wmhsynthseg_dseg.nii.gz")    , emit: lesion_mask
    tuple val(meta), path("*__space-flair_seg-wmh_desc-wmhsynthseg_probseg.nii.gz") , emit: lesion_probseg
    path "versions.yml"                                     , emit: versions


    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix   = task.ext.prefix ?: "${meta.id}"
    if ( !(task.ext.label_id in [null, ""]) && !(task.ext.label_id.toString().isInteger() && (task.ext.label_id as int) >= 1) ) {
        error "[SEGMENTATION_WMHSYNTHSEG] ext.label_id must be an integer >= 1 (WMH label in the multiclass segmentation), got: ${task.ext.label_id}."
    }
    if ( task.ext.gpu && task.ext.single_thread ) {
        log.warn "[SEGMENTATION_WMHSYNTHSEG] ext.single_thread only applies to CPU inference, but ext.gpu = true: ext.single_thread is ignored."
    }
    def label_id = !(task.ext.label_id in [null, ""]) ? task.ext.label_id : 77
    def gpu      = task.ext.gpu ?: false
    def threads  = (!gpu && task.ext.single_thread) ? 1 : task.cpus
    def device   = gpu ? "--device cuda" : "--device cpu --threads ${threads}"
    """
    export FREESURFER_HOME=/usr/local/freesurfer
    export PATH=\${FREESURFER_HOME}/bin:\${FREESURFER_HOME}/python/bin:\${PATH}
    export HOME="\$(pwd)"
    export TORCH_HOME="\$(pwd)/.cache/torch"
    export MPLCONFIGDIR="\$(pwd)/.cache/matplotlib"
    export OMP_NUM_THREADS=${threads}
    export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=${threads}

    # Squeeze singleton 4th dim (X,Y,Z,1) -> (X,Y,Z); no-op for 3D inputs
    fspython -c "import sys, nibabel as nib; nib.save(nib.squeeze_image(nib.load(sys.argv[1])), sys.argv[2])" \\
        ${flair} flair_3d.nii.gz

    mri_WMHsynthseg --i flair_3d.nii.gz \\
        --o multiclass.nii.gz \\
        --save_lesion_probabilities \\
        ${device}

    fspython \${FREESURFER_HOME}/bin/conform_synthseg.py \\
        --input multiclass.nii.gz \\
        --ref flair_3d.nii.gz \\
        --output ${prefix}__space-flair_seg-wmh_desc-wmhsynthseg_dseg.nii.gz \\
        --label_id ${label_id}

    fspython \${FREESURFER_HOME}/bin/conform_synthseg.py \\
        --input multiclass.lesion_probs.nii.gz \\
        --ref flair_3d.nii.gz \\
        --output ${prefix}__space-flair_seg-wmh_desc-wmhsynthseg_probseg.nii.gz \\
        --continuous

    rm -f flair_3d.nii.gz multiclass.nii.gz multiclass.lesion_probs.nii.gz
    rm -rf .cache matlab

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        Freesurfer: \$(cat /usr/local/freesurfer/build-stamp.txt | grep -oP '\\d+\\.\\d+\\.\\d+' | head -1)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    if ( !(task.ext.label_id in [null, ""]) && !(task.ext.label_id.toString().isInteger() && (task.ext.label_id as int) >= 1) ) {
        error "[SEGMENTATION_WMHSYNTHSEG] ext.label_id must be an integer >= 1 (WMH label in the multiclass segmentation), got: ${task.ext.label_id}."
    }
    if ( task.ext.gpu && task.ext.single_thread ) {
        log.warn "[SEGMENTATION_WMHSYNTHSEG] ext.single_thread only applies to CPU inference, but ext.gpu = true: ext.single_thread is ignored."
    }

    """

    export FREESURFER_HOME=/usr/local/freesurfer
    export PATH=\${FREESURFER_HOME}/bin:\${FREESURFER_HOME}/python/bin:\${PATH}
    export HOME="\$(pwd)"

    mri_WMHsynthseg -h
    fspython \${FREESURFER_HOME}/bin/conform_synthseg.py -h

    touch ${prefix}__space-flair_seg-wmh_desc-wmhsynthseg_dseg.nii.gz
    touch ${prefix}__space-flair_seg-wmh_desc-wmhsynthseg_probseg.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        Freesurfer: \$(cat /usr/local/freesurfer/build-stamp.txt | grep -oP '\\d+\\.\\d+\\.\\d+' | head -1)
    END_VERSIONS
    """
}
