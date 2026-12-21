process SEGMENTATION_SHIVAI {
    tag "$meta.id"
    label 'process_medium'

    container 'stanislasthoumyre/shivai:2.0.0'

    input:
    tuple val(meta), path(t1), path(flair), path(swi)

    output:
    tuple val(meta), path("*__space-*_seg-pvs_desc-shivai_dseg.nii.gz"), emit: pvs_dseg, optional: true
    tuple val(meta), path("*__space-*_seg-wmh_desc-shivai_dseg.nii.gz"), emit: wmh_dseg, optional: true
    tuple val(meta), path("*__space-*_seg-cmb_desc-shivai_dseg.nii.gz"), emit: cmb_dseg, optional: true
    tuple val(meta), path("*__space-*_seg-lac_desc-shivai_dseg.nii.gz"), emit: lac_dseg, optional: true
    tuple val(meta), path("*__shivai_report.pdf")                      , emit: report  , optional: true
    path "versions.yml"                                                , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    // Option checks (same in script and stub). An unset option or "" passes nothing to SHiVAi.
    def predictions = ["PVS", "PVS2", "WMH", "CMB", "LAC", "all"]
    def prediction_values = [task.ext.prediction].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it } ?: ["all"]
    if ( !prediction_values.every{ it in predictions } ) {
        error "[SEGMENTATION_SHIVAI] ext.prediction must be one or more of ${predictions} (e.g. 'WMH PVS'), got: ${task.ext.prediction}."
    }
    // Brain segmentation methods that need no extra input file.
    def brain_segs = ["shiva", "shiva_gpu", "synthseg", "synthseg_cpu", "premasked"]
    def brain_seg = task.ext.brain_seg ?: "shiva"
    if ( !(brain_seg in brain_segs) ) {
        error "[SEGMENTATION_SHIVAI] ext.brain_seg must be one of ${brain_segs} (the other SHiVAi methods need files this module does not take), got: ${brain_seg}."
    }
    if ( !(task.ext.input_type in [null, ""]) && task.ext.input_type != "standard" ) {
        log.warn "[SEGMENTATION_SHIVAI] the module always gives SHiVAi a 'standard' input folder: ext.input_type (${task.ext.input_type}) is ignored."
    }
    if ( task.ext.preproc_only && task.ext.postproc_only ) {
        error "[SEGMENTATION_SHIVAI] ext.preproc_only and ext.postproc_only cannot both be true."
    }
    if ( !(task.ext.ai_threads in [null, ""]) && !(task.ext.ai_threads.toString().isInteger() && (task.ext.ai_threads as int) >= 1) ) {
        error "[SEGMENTATION_SHIVAI] ext.ai_threads must be an integer >= 1, got: ${task.ext.ai_threads}."
    }
    if ( task.ext.single_thread && !(task.ext.ai_threads in [null, ""]) ) {
        log.warn "[SEGMENTATION_SHIVAI] ext.single_thread = true runs on 1 thread: ext.ai_threads (${task.ext.ai_threads}) is ignored."
    }
    ["threshold", "threshold_pvs", "threshold_wmh", "threshold_cmb", "threshold_lac"].findAll{ !(task.ext[it] in [null, ""]) }.each{ name ->
        def v = task.ext[name].toString()
        if ( !(v.isNumber() && (v as double) >= 0 && (v as double) <= 1) ) {
            error "[SEGMENTATION_SHIVAI] ext.${name} must be a number between 0 and 1 (probability), got: ${v}."
        }
    }
    if ( !(task.ext.percentile in [null, ""]) && !(task.ext.percentile.toString().isNumber() && (task.ext.percentile as double) > 0 && (task.ext.percentile as double) <= 100) ) {
        error "[SEGMENTATION_SHIVAI] ext.percentile must be a number > 0 and <= 100, got: ${task.ext.percentile}."
    }
    ["min_pvs_size", "min_wmh_size", "min_cmb_size", "min_lac_size"].findAll{ !(task.ext[it] in [null, ""]) }.each{ name ->
        def v = task.ext[name].toString()
        if ( !(v.isInteger() && (v as int) >= 0) ) {
            error "[SEGMENTATION_SHIVAI] ext.${name} must be an integer >= 0 (voxels), got: ${v}."
        }
    }
    def final_dimensions_values = [task.ext.final_dimensions].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( final_dimensions_values && !(final_dimensions_values.size() == 3 && final_dimensions_values.every{ it.isInteger() && (it as int) > 0 }) ) {
        error "[SEGMENTATION_SHIVAI] ext.final_dimensions must be 3 positive integers (e.g. '160 214 176'), got: ${task.ext.final_dimensions}."
    }
    def voxels_size_values = [task.ext.voxels_size].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( voxels_size_values && !(voxels_size_values.size() == 3 && voxels_size_values.every{ it.isNumber() && (it as double) > 0 }) ) {
        error "[SEGMENTATION_SHIVAI] ext.voxels_size must be 3 numbers > 0 (mm, e.g. '1.0 1.0 1.0'), got: ${task.ext.voxels_size}."
    }
    def voxels_tolerance_values = [task.ext.voxels_tolerance].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( voxels_tolerance_values && !(voxels_tolerance_values.size() == 3 && voxels_tolerance_values.every{ it.isNumber() && (it as double) >= 0 }) ) {
        error "[SEGMENTATION_SHIVAI] ext.voxels_tolerance must be 3 numbers >= 0 (e.g. '0.01 0.01 0.01'), got: ${task.ext.voxels_tolerance}."
    }
    def prediction = prediction_values.join(" ")

    def inverse_t2       = task.ext.inverse_t2              ? '--inverse_t2'                                  : ''
    def use_t1           = task.ext.use_t1                  ? '--use_t1'                                      : ''
    def prereg_flair     = task.ext.prereg_flair            ? '--prereg_flair'                                : ''
    def preproc_only     = task.ext.preproc_only            ? '--preproc_only'                                : ''
    def postproc_only    = task.ext.postproc_only           ? '--postproc_only'                               : ''
    def threads          = task.ext.single_thread ? 1 : (!(task.ext.ai_threads in [null, ""]) ? task.ext.ai_threads : task.cpus)
    def use_cpu          = task.ext.use_cpu         != null ? (task.ext.use_cpu ? '--use_cpu' : '')           : '--use_cpu'
    def percentile       = !(task.ext.percentile in [null, ""])    ? "--percentile ${task.ext.percentile}"       : ''
    def threshold        = !(task.ext.threshold in [null, ""])     ? "--threshold ${task.ext.threshold}"         : ''
    def threshold_pvs    = !(task.ext.threshold_pvs in [null, ""]) ? "--threshold_pvs ${task.ext.threshold_pvs}" : ''
    def threshold_wmh    = !(task.ext.threshold_wmh in [null, ""]) ? "--threshold_wmh ${task.ext.threshold_wmh}" : ''
    def threshold_cmb    = !(task.ext.threshold_cmb in [null, ""]) ? "--threshold_cmb ${task.ext.threshold_cmb}" : ''
    def threshold_lac    = !(task.ext.threshold_lac in [null, ""]) ? "--threshold_lac ${task.ext.threshold_lac}" : ''
    def min_pvs_size     = !(task.ext.min_pvs_size in [null, ""])  ? "--min_pvs_size ${task.ext.min_pvs_size}"   : ''
    def min_wmh_size     = !(task.ext.min_wmh_size in [null, ""])  ? "--min_wmh_size ${task.ext.min_wmh_size}"   : ''
    def min_cmb_size     = !(task.ext.min_cmb_size in [null, ""])  ? "--min_cmb_size ${task.ext.min_cmb_size}"   : ''
    def min_lac_size     = !(task.ext.min_lac_size in [null, ""])  ? "--min_lac_size ${task.ext.min_lac_size}"   : ''
    def final_dimensions = final_dimensions_values ? "--final_dimensions ${final_dimensions_values.join(' ')}" : ''
    def voxels_size      = voxels_size_values      ? "--voxels_size ${voxels_size_values.join(' ')}"           : ''
    def voxels_tolerance = voxels_tolerance_values ? "--voxels_tolerance ${voxels_tolerance_values.join(' ')}" : ''
    """
    export OMP_NUM_THREADS=${threads}
    export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=${threads}
    export PATH="/opt/shivai-venv/bin:/opt/SynthSeg/scripts:/opt/ants-2.4.3/bin:\$PATH"

    mkdir -p shiva_input/${prefix}/t1
    cp $t1 shiva_input/${prefix}/t1/T1.nii.gz

    if [[ -f "$flair" ]]; then
        mkdir -p shiva_input/${prefix}/flair
        cp $flair shiva_input/${prefix}/flair/FLAIR.nii.gz
    fi

    if [[ -f "$swi" ]]; then
        mkdir -p shiva_input/${prefix}/swi
        cp $swi shiva_input/${prefix}/swi/SWI.nii.gz
    fi

    shiva \
        --in shiva_input \
        --out shiva_out \
        --prediction $prediction \
        --input_type standard \
        --brain_seg $brain_seg \
        --model /opt/shivai/models \
        --config /opt/shivai/shiva_config.yaml \
        --ai_threads ${threads}  \
        $use_cpu \
        $inverse_t2 \
        $use_t1 \
        $prereg_flair \
        $preproc_only \
        $postproc_only \
        $percentile \
        $threshold \
        $threshold_pvs \
        $threshold_wmh \
        $threshold_cmb \
        $threshold_lac \
        $min_pvs_size \
        $min_wmh_size \
        $min_cmb_size \
        $min_lac_size \
        $final_dimensions \
        $voxels_size \
        $voxels_tolerance

    for seg in pvs wmh lac; do
        seg_dir="shiva_out/results/segmentations/\${seg}_segmentation/${prefix}"
        if [[ -f "\${seg_dir}/labelled_\${seg}_flair-native-space.nii.gz" ]] && [[ -f "$flair" ]]; then
            antsApplyTransforms -d 3 \
                -i  "\${seg_dir}/labelled_\${seg}_flair-native-space.nii.gz" \
                -r  "$flair" \
                -o  "${prefix}__space-flair_seg-\${seg}_desc-shivai_dseg.nii.gz" \
                -u short \
                --interpolation NearestNeighbor

        elif [[ -f "\${seg_dir}/labelled_\${seg}_t1-native-space.nii.gz" ]]; then
            antsApplyTransforms -d 3 \
                -i  "\${seg_dir}/labelled_\${seg}_t1-native-space.nii.gz" \
                -r  "$t1" \
                -o  "${prefix}__space-t1_seg-\${seg}_desc-shivai_dseg.nii.gz" \
                -u short \
                --interpolation NearestNeighbor

        fi
    done

    cmb_src="shiva_out/results/segmentations/cmb_segmentation_swi-space/${prefix}/labelled_cmb_swi-native-space.nii.gz"
    if [[ -f "\${cmb_src}" ]] && [[ -f "$swi" ]]; then
        antsApplyTransforms -d 3 \
            -i  "\${cmb_src}" \
            -r  "$swi" \
            -o  "${prefix}__space-swi_seg-cmb_desc-shivai_dseg.nii.gz" \
            -u short \
            --interpolation NearestNeighbor

    fi

    find shiva_out/results/report/${prefix} \\
        -name "*.pdf" \\
        -exec cp {} ${prefix}__shivai_report.pdf \\; 2>/dev/null || true

    rm -rf shiva_input shiva_out .cache

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        shivai: \$(shiva --version 2>/dev/null | grep -oE '^[0-9]+(\\.[0-9]+)+\$' | tail -n 1)
        ants: \$(antsRegistration --version | grep "Version" | sed -E 's/.*: v?([0-9.a-zA-Z-]+).*/\\1/')
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"

    // Option checks (same in script and stub). An unset option or "" passes nothing to SHiVAi.
    def predictions = ["PVS", "PVS2", "WMH", "CMB", "LAC", "all"]
    def prediction_values = [task.ext.prediction].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it } ?: ["all"]
    if ( !prediction_values.every{ it in predictions } ) {
        error "[SEGMENTATION_SHIVAI] ext.prediction must be one or more of ${predictions} (e.g. 'WMH PVS'), got: ${task.ext.prediction}."
    }
    // Brain segmentation methods that need no extra input file.
    def brain_segs = ["shiva", "shiva_gpu", "synthseg", "synthseg_cpu", "premasked"]
    def brain_seg = task.ext.brain_seg ?: "shiva"
    if ( !(brain_seg in brain_segs) ) {
        error "[SEGMENTATION_SHIVAI] ext.brain_seg must be one of ${brain_segs} (the other SHiVAi methods need files this module does not take), got: ${brain_seg}."
    }
    if ( !(task.ext.input_type in [null, ""]) && task.ext.input_type != "standard" ) {
        log.warn "[SEGMENTATION_SHIVAI] the module always gives SHiVAi a 'standard' input folder: ext.input_type (${task.ext.input_type}) is ignored."
    }
    if ( task.ext.preproc_only && task.ext.postproc_only ) {
        error "[SEGMENTATION_SHIVAI] ext.preproc_only and ext.postproc_only cannot both be true."
    }
    if ( !(task.ext.ai_threads in [null, ""]) && !(task.ext.ai_threads.toString().isInteger() && (task.ext.ai_threads as int) >= 1) ) {
        error "[SEGMENTATION_SHIVAI] ext.ai_threads must be an integer >= 1, got: ${task.ext.ai_threads}."
    }
    if ( task.ext.single_thread && !(task.ext.ai_threads in [null, ""]) ) {
        log.warn "[SEGMENTATION_SHIVAI] ext.single_thread = true runs on 1 thread: ext.ai_threads (${task.ext.ai_threads}) is ignored."
    }
    ["threshold", "threshold_pvs", "threshold_wmh", "threshold_cmb", "threshold_lac"].findAll{ !(task.ext[it] in [null, ""]) }.each{ name ->
        def v = task.ext[name].toString()
        if ( !(v.isNumber() && (v as double) >= 0 && (v as double) <= 1) ) {
            error "[SEGMENTATION_SHIVAI] ext.${name} must be a number between 0 and 1 (probability), got: ${v}."
        }
    }
    if ( !(task.ext.percentile in [null, ""]) && !(task.ext.percentile.toString().isNumber() && (task.ext.percentile as double) > 0 && (task.ext.percentile as double) <= 100) ) {
        error "[SEGMENTATION_SHIVAI] ext.percentile must be a number > 0 and <= 100, got: ${task.ext.percentile}."
    }
    ["min_pvs_size", "min_wmh_size", "min_cmb_size", "min_lac_size"].findAll{ !(task.ext[it] in [null, ""]) }.each{ name ->
        def v = task.ext[name].toString()
        if ( !(v.isInteger() && (v as int) >= 0) ) {
            error "[SEGMENTATION_SHIVAI] ext.${name} must be an integer >= 0 (voxels), got: ${v}."
        }
    }
    def final_dimensions_values = [task.ext.final_dimensions].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( final_dimensions_values && !(final_dimensions_values.size() == 3 && final_dimensions_values.every{ it.isInteger() && (it as int) > 0 }) ) {
        error "[SEGMENTATION_SHIVAI] ext.final_dimensions must be 3 positive integers (e.g. '160 214 176'), got: ${task.ext.final_dimensions}."
    }
    def voxels_size_values = [task.ext.voxels_size].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( voxels_size_values && !(voxels_size_values.size() == 3 && voxels_size_values.every{ it.isNumber() && (it as double) > 0 }) ) {
        error "[SEGMENTATION_SHIVAI] ext.voxels_size must be 3 numbers > 0 (mm, e.g. '1.0 1.0 1.0'), got: ${task.ext.voxels_size}."
    }
    def voxels_tolerance_values = [task.ext.voxels_tolerance].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( voxels_tolerance_values && !(voxels_tolerance_values.size() == 3 && voxels_tolerance_values.every{ it.isNumber() && (it as double) >= 0 }) ) {
        error "[SEGMENTATION_SHIVAI] ext.voxels_tolerance must be 3 numbers >= 0 (e.g. '0.01 0.01 0.01'), got: ${task.ext.voxels_tolerance}."
    }
    def prediction = prediction_values.join(" ")

    """

    export PATH="/opt/shivai-venv/bin:/opt/SynthSeg/scripts:/opt/ants-2.4.3/bin:\$PATH"

    shiva -h

    antsApplyTransforms -h

    anat_space="t1"
    if [[ -f "$flair" ]] && [[ "${task.ext.prereg_flair ?: false}" != "true" ]]; then
        anat_space="flair"
    fi

    if [[ "$prediction" == "all" || "$prediction" == *PVS* ]]; then
        touch ${prefix}__space-\${anat_space}_seg-pvs_desc-shivai_dseg.nii.gz
    fi
    if [[ "$prediction" == "all" || "$prediction" == *WMH* ]] && [[ -f "$flair" ]]; then
        touch ${prefix}__space-\${anat_space}_seg-wmh_desc-shivai_dseg.nii.gz
    fi
    if [[ "$prediction" == "all" || "$prediction" == *CMB* ]] && [[ -f "$swi" ]]; then
        touch ${prefix}__space-swi_seg-cmb_desc-shivai_dseg.nii.gz
    fi
    if [[ "$prediction" == "all" || "$prediction" == *LAC* ]] && [[ -f "$flair" ]]; then
        touch ${prefix}__space-\${anat_space}_seg-lac_desc-shivai_dseg.nii.gz
    fi

    touch ${prefix}__shivai_report.pdf

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        shivai: \$(shiva --version 2>/dev/null | grep -oE '^[0-9]+(\\.[0-9]+)+\$' | tail -n 1)
        ants: \$(antsRegistration --version | grep "Version" | sed -E 's/.*: v?([0-9.a-zA-Z-]+).*/\\1/')
    END_VERSIONS
    """
}
