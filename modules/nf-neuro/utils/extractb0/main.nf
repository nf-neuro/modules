process UTILS_EXTRACTB0 {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
    tuple val(meta), path(dwi), path(bval), path(bvec)

    output:
    tuple val(meta), path("*_b0*.nii.gz"), emit: b0
    tuple val(meta), path("*_copy_dwi.bval"), emit: bval, optional: true
    tuple val(meta), path("*_copy_dwi.bvec"), emit: bvec, optional: true
    path "versions.yml", emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def strategy = task.ext.b0_extraction_strategy ?: "mean"
    def strategies = ["all", "mean", "cluster-mean", "cluster-first"]
    if ( !(strategy in strategies) ) {
        error "[UTILS_EXTRACTB0] ext.b0_extraction_strategy must be one of ${strategies}, got: ${strategy}."
    }
    if ( task.ext.output_series && strategy == "mean" ) {
        log.warn "[UTILS_EXTRACTB0] ext.output_series only applies when several b0 volumes are extracted (ext.b0_extraction_strategy 'all', 'cluster-mean' or 'cluster-first'), but the strategy is 'mean': ext.output_series is ignored."
    }
    def extraction_strategy = "--${strategy}"
    def b0_threshold = !(task.ext.b0_threshold in [null, ""]) ? "--b0_threshold ${task.ext.b0_threshold}" : ""
    def output_series = task.ext.output_series ? "" : "--single-image"
    def extract_bval_bvec = task.ext.extract_bval_bvec ?: ""
    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_dwi_extract_b0 $dwi $bval $bvec ${prefix}_b0.nii.gz \
        $output_series $extraction_strategy $b0_threshold --skip_b0_check

    if [[ "$extract_bval_bvec" ]];
    then
        cp $bval ${prefix}_copy_dwi.bval
        cp $bvec ${prefix}_copy_dwi.bvec
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def strategy = task.ext.b0_extraction_strategy ?: "mean"
    def strategies = ["all", "mean", "cluster-mean", "cluster-first"]
    if ( !(strategy in strategies) ) {
        error "[UTILS_EXTRACTB0] ext.b0_extraction_strategy must be one of ${strategies}, got: ${strategy}."
    }
    if ( task.ext.output_series && strategy == "mean" ) {
        log.warn "[UTILS_EXTRACTB0] ext.output_series only applies when several b0 volumes are extracted (ext.b0_extraction_strategy 'all', 'cluster-mean' or 'cluster-first'), but the strategy is 'mean': ext.output_series is ignored."
    }
    def extract_bval_bvec = task.ext.extract_bval_bvec ?: ""

    """
    scil_dwi_extract_b0 -h

    touch ${prefix}_b0.nii.gz

    if [[ "$extract_bval_bvec" ]];
    then
        touch ${prefix}_copy_dwi.bval
        touch ${prefix}_copy_dwi.bvec
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
