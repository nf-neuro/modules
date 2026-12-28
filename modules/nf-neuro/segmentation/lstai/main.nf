process SEGMENTATION_LSTAI {
    tag "$meta.id"
    label 'process_high'
    label 'process_high_memory'

    container "${ task.ext.gpu ?
        "jqmcginnis/lst-ai:v2.0.0rc1" :
        "jqmcginnis/lst-ai:v2.0.0rc1-cpu"}"
    containerOptions((workflow.containerEngine == 'docker') ? '--entrypoint "" --user $(id -u):$(id -g)' : '')

    input:
    tuple val(meta), path(t1), path(flair)

    output:
    tuple val(meta), path("*__space-flair_label-WMlesion_desc-lst_mask.nii.gz")     , emit: lesion_mask
    tuple val(meta), path("*__space-flair_seg-WMlesion_desc-lst_probseg.nii.gz")    , emit: lesion_probseg
    tuple val(meta), path("*__mask_lesion_stats.csv")                               , emit: lesion_stats
    tuple val(meta), path("*__space-flair_seg-WMlesion_desc-lst_dseg.nii.gz")       , emit: lesion_dseg, optional: true
    tuple val(meta), path("*__annotated_lesion_stats.csv")                          , emit: lesion_stats_dseg, optional: true
    path "versions.yml"                                                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    if ( !(task.ext.threshold in [null, ""]) && !(task.ext.threshold.toString().isNumber() && (task.ext.threshold as double) >= 0 && (task.ext.threshold as double) <= 1) ) {
        error "[SEGMENTATION_LSTAI] ext.threshold must be a number between 0 and 1 (lesion probability), got: ${task.ext.threshold}."
    }
    if ( !(task.ext.lesion_threshold in [null, ""]) && !(task.ext.lesion_threshold.toString().isNumber() && (task.ext.lesion_threshold as double) >= 0) ) {
        error "[SEGMENTATION_LSTAI] ext.lesion_threshold must be a number >= 0 (minimum lesion size in mm^3), got: ${task.ext.lesion_threshold}."
    }
    // --clipping: lower and upper percentiles, 0 <= lower < upper <= 100.
    def clipping_values = [task.ext.clipping].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( clipping_values && !(clipping_values.size() == 2 && clipping_values.every{ it.isNumber() } && (clipping_values[0] as double) >= 0 && (clipping_values[0] as double) < (clipping_values[1] as double) && (clipping_values[1] as double) <= 100) ) {
        error "[SEGMENTATION_LSTAI] ext.clipping must be 2 percentiles, lower then upper, with 0 <= lower < upper <= 100 (e.g. '0.5 99.5'), got: ${task.ext.clipping}."
    }
    def device = task.ext.gpu ? "--device 0" : "--device cpu"
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    def threshold = !(task.ext.threshold in [null, ""]) ? "--threshold ${task.ext.threshold}" : ""
    def lesion_threshold = !(task.ext.lesion_threshold in [null, ""]) ? "--lesion_threshold ${task.ext.lesion_threshold}" : ""
    def clipping = clipping_values ? "--clipping ${clipping_values.join(" ")}" : ""
    def stripped = task.ext.stripped ? "--stripped" : ""
    def segment_only = task.ext.segment_only ? "--segment_only" : ""
    def fast_mode = task.ext.fast_mode ? "--fast-mode" : ""

    """
    export OMP_NUM_THREADS=$nthreads
    export MKL_NUM_THREADS=$nthreads
    export OPENBLAS_NUM_THREADS=$nthreads
    export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=$nthreads

    lst \
        $device \
        --t1 $t1 \
        --flair $flair \
        --output lst_output \
        --temp lst_temp \
        --threads $nthreads \
        --probability_map \
        $threshold \
        $lesion_threshold \
        $clipping \
        $stripped \
        $segment_only \
        $fast_mode

    mv lst_output/space-flair_seg-lst.nii.gz ${prefix}__space-flair_label-WMlesion_desc-lst_mask.nii.gz
    mv lst_output/lesion_stats.csv ${prefix}__mask_lesion_stats.csv
    mv lst_temp/*space-FLAIR_seg-lst_prob.nii.gz ${prefix}__space-flair_seg-WMlesion_desc-lst_probseg.nii.gz

    if [[ -f lst_output/space-flair_desc-annotated_seg-lst.nii.gz ]]; then
        mv lst_output/space-flair_desc-annotated_seg-lst.nii.gz ${prefix}__space-flair_seg-WMlesion_desc-lst_dseg.nii.gz
        mv lst_output/annotated_lesion_stats.csv ${prefix}__annotated_lesion_stats.csv
    fi

    rm -rf lst_temp lst_output

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        lst-ai: \$(pip show lst-ai 2>/dev/null | sed -n 's/^Version: //p')
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    if ( !(task.ext.threshold in [null, ""]) && !(task.ext.threshold.toString().isNumber() && (task.ext.threshold as double) >= 0 && (task.ext.threshold as double) <= 1) ) {
        error "[SEGMENTATION_LSTAI] ext.threshold must be a number between 0 and 1 (lesion probability), got: ${task.ext.threshold}."
    }
    if ( !(task.ext.lesion_threshold in [null, ""]) && !(task.ext.lesion_threshold.toString().isNumber() && (task.ext.lesion_threshold as double) >= 0) ) {
        error "[SEGMENTATION_LSTAI] ext.lesion_threshold must be a number >= 0 (minimum lesion size in mm^3), got: ${task.ext.lesion_threshold}."
    }
    // --clipping: lower and upper percentiles, 0 <= lower < upper <= 100.
    def clipping_values = [task.ext.clipping].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString().trim().split(/[\s,]+/) }.flatten().findAll{ it }
    if ( clipping_values && !(clipping_values.size() == 2 && clipping_values.every{ it.isNumber() } && (clipping_values[0] as double) >= 0 && (clipping_values[0] as double) < (clipping_values[1] as double) && (clipping_values[1] as double) <= 100) ) {
        error "[SEGMENTATION_LSTAI] ext.clipping must be 2 percentiles, lower then upper, with 0 <= lower < upper <= 100 (e.g. '0.5 99.5'), got: ${task.ext.clipping}."
    }

    """
    lst -h

    touch ${prefix}__space-flair_label-WMlesion_desc-lst_mask.nii.gz
    touch ${prefix}__space-flair_seg-WMlesion_desc-lst_probseg.nii.gz
    touch ${prefix}__mask_lesion_stats.csv
    if [[ "${task.ext.segment_only ?: false}" != "true" ]]; then
        touch ${prefix}__space-flair_seg-WMlesion_desc-lst_dseg.nii.gz
        touch ${prefix}__annotated_lesion_stats.csv
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        lst-ai: \$(pip show lst-ai 2>/dev/null | sed -n 's/^Version: //p')
    END_VERSIONS
    """
}
