process RECONST_QBALL {
    tag "$meta.id"
    label 'process_medium'

    container "scilus/scilpy:2.2.2_cpu"

    input:
    tuple val(meta), path(dwi), path(bval), path(bvec), path(mask)

    output:
    tuple val(meta), path("*__qball.nii.gz")        , emit: qball, optional: true
    tuple val(meta), path("*__gfa.nii.gz")          , emit: gfa, optional: true
    tuple val(meta), path("*__peaks.nii.gz")        , emit: peaks, optional: true
    tuple val(meta), path("*__peak_indices.nii.gz") , emit: peak_indices, optional: true
    tuple val(meta), path("*__nufo.nii.gz")         , emit: nufo, optional: true
    tuple val(meta), path("*__a_power.nii.gz")      , emit: a_power, optional: true
    path "versions.yml"                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def args = task.ext.args ?: ''
    def prefix = task.ext.prefix ?: "${meta.id}"
    // Numeric options use `!= null`: 0 is a valid value for scilpy.
    def b0_threshold = task.ext.b0_threshold != null ? task.ext.b0_threshold : 20
    def sh_order = task.ext.sh_order != null ? task.ext.sh_order : 4
    if ( !(sh_order.toString().isInteger() && sh_order.toString().toInteger() >= 0 && sh_order.toString().toInteger() % 2 == 0) ) {
        error "[RECONST_QBALL] ext.sh_order must be an even integer >= 0, got: ${sh_order}."
    }
    def use_qball = task.ext.use_qball ? "--use_qball" : ""
    def nthreads = task.ext.single_thread ? 1 : task.cpus

    // Metrics: unset means computed, set false to skip it.
    def metrics = [
        gfa          : [task.ext.gfa, "--gfa"],
        peaks        : [task.ext.peaks, "--peaks"],
        peak_indices : [task.ext.peak_indices, "--peak_indices"],
        qball        : [task.ext.qball, "--sh"],
        nufo         : [task.ext.nufo, "--nufo"],
        a_power      : [task.ext.a_power, "--a_power"]
    ].findAll { _name, opt -> opt[0] == null || opt[0] }
    if ( !metrics ) {
        error "[RECONST_QBALL] All metrics are disabled: set at least one of ext.qball, ext.gfa, ext.peaks, ext.peak_indices, ext.nufo or ext.a_power to true."
    }

    if ( mask ) args += " --mask $mask"
    metrics.each { name, opt -> args += " ${opt[1]} ${prefix}__${name}.nii.gz" }

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_qball_metrics $dwi $bval $bvec --not_all $args $use_qball \
        --b0_threshold $b0_threshold --sh_order $sh_order --processes $nthreads

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def sh_order = task.ext.sh_order != null ? task.ext.sh_order : 4
    if ( !(sh_order.toString().isInteger() && sh_order.toString().toInteger() >= 0 && sh_order.toString().toInteger() % 2 == 0) ) {
        error "[RECONST_QBALL] ext.sh_order must be an even integer >= 0, got: ${sh_order}."
    }
    def metrics = [
        task.ext.gfa, task.ext.peaks, task.ext.peak_indices, task.ext.qball, task.ext.nufo, task.ext.a_power
    ].findAll { it == null || it }
    if ( !metrics ) {
        error "[RECONST_QBALL] All metrics are disabled: set at least one of ext.qball, ext.gfa, ext.peaks, ext.peak_indices, ext.nufo or ext.a_power to true."
    }

    """
    scil_qball_metrics -h

    touch ${prefix}__gfa.nii.gz
    touch ${prefix}__peaks.nii.gz
    touch ${prefix}__peak_indices.nii.gz
    touch ${prefix}__qball.nii.gz
    touch ${prefix}__nufo.nii.gz
    touch ${prefix}__a_power.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
