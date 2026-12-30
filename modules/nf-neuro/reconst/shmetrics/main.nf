
process RECONST_SHMETRICS {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilus:2.2.2"

    input:
        tuple val(meta), path(sh), path(mask), path(fa), path(md)

    output:
        tuple val(meta), path("*peaks.nii.gz")          , emit: peaks, optional: true
        tuple val(meta), path("*peak_indices.nii.gz")   , emit: peak_indices, optional: true
        tuple val(meta), path("*peak_values.nii.gz")    , emit: peak_values, optional: true
        tuple val(meta), path("*afd_max.nii.gz")        , emit: afd_max, optional: true
        tuple val(meta), path("*afd_total.nii.gz")      , emit: afd_total, optional: true
        tuple val(meta), path("*afd_sum.nii.gz")        , emit: afd_sum, optional: true
        tuple val(meta), path("*nufo.nii.gz")           , emit: nufo, optional: true
        tuple val(meta), path("*ventricles_mask.nii.gz"), emit: vent_mask, optional: true
        path "versions.yml"                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    def sh_basis = task.ext.sh_basis ?: "descoteaux07_legacy"
    def allowed_sh_basis = ["descoteaux07", "tournier07", "descoteaux07_legacy", "tournier07_legacy"]
    if ( !allowed_sh_basis.contains(sh_basis.toString()) ) {
        error "[RECONST_SHMETRICS] ext.sh_basis must be one of ${allowed_sh_basis}, got: ${sh_basis}."
    }
    // Numeric options use `!= null`: 0 is a valid value.
    def relative_threshold = task.ext.relative_threshold != null ? task.ext.relative_threshold : 0.1
    def fodf_metrics_a_factor = task.ext.fodf_metrics_a_factor != null ? task.ext.fodf_metrics_a_factor : 2.0
    def fa_threshold = task.ext.fa_threshold != null ? task.ext.fa_threshold : 0.1
    def md_threshold = task.ext.md_threshold != null ? task.ext.md_threshold : 0.003
    def absolute_peaks = task.ext.absolute_peaks ? "--abs_peaks_and_values" : ""
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    def set_mask = mask ? "--mask $mask" : ""

    // Metrics: unset means computed, set false to skip it.
    def metrics = [
        peaks        : task.ext.peaks,
        peak_values  : task.ext.peak_values,
        peak_indices : task.ext.peak_indices,
        afd_max      : task.ext.afd_max,
        afd_total    : task.ext.afd_total,
        afd_sum      : task.ext.afd_sum,
        nufo         : task.ext.nufo
    ].findAll { _name, value -> value == null || value }
    if ( !metrics ) {
        error "[RECONST_SHMETRICS] All metrics are disabled: set at least one of ext.peaks, ext.peak_values, ext.peak_indices, ext.afd_max, ext.afd_total, ext.afd_sum or ext.nufo to true."
    }
    def metrics_args = metrics.collect { name, _value -> "--${name} ${prefix}__${name}.nii.gz" }.join(" ")
    def vent_mask = task.ext.ventricles_mask == null || task.ext.ventricles_mask ? "--out_mask ${prefix}__ventricles_mask.nii.gz" : ""

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_fodf_max_in_ventricles $sh $fa $md \
        --max_value_output ventricles_fodf_max_value.txt --sh_basis $sh_basis \
        --fa_threshold $fa_threshold --md_threshold $md_threshold $vent_mask -f

    echo "Maximal peak value in ventricle in file : \$(cat ventricles_fodf_max_value.txt)"

    a_factor=$fodf_metrics_a_factor
    v_max=\$(sed -E 's/([+-]?[0-9.]+)[eE]\\+?(-?)([0-9]+)/(\\1*10^\\2\\3)/g' <<<"\$(cat ventricles_fodf_max_value.txt)")

    echo "Maximal peak value in ventricles : \${v_max}"

    a_threshold=\$(echo "scale=10; \${a_factor} * \${v_max}" | bc)
    if (( \$(echo "\${a_threshold} <= 0" | bc -l) )); then
        a_threshold=1E-10
    fi

    echo "Computing fodf metrics with absolute threshold : \${a_threshold}"

    scil_fodf_metrics $sh \
        $set_mask --sh_basis $sh_basis $absolute_peaks \
        $metrics_args \
        --rt $relative_threshold --not_all --at \${a_threshold} \
        --processes $nthreads

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def sh_basis = task.ext.sh_basis ?: "descoteaux07_legacy"
    def allowed_sh_basis = ["descoteaux07", "tournier07", "descoteaux07_legacy", "tournier07_legacy"]
    if ( !allowed_sh_basis.contains(sh_basis.toString()) ) {
        error "[RECONST_SHMETRICS] ext.sh_basis must be one of ${allowed_sh_basis}, got: ${sh_basis}."
    }
    def metrics = [
        task.ext.peaks, task.ext.peak_values, task.ext.peak_indices,
        task.ext.afd_max, task.ext.afd_total, task.ext.afd_sum, task.ext.nufo
    ].findAll { it == null || it }
    if ( !metrics ) {
        error "[RECONST_SHMETRICS] All metrics are disabled: set at least one of ext.peaks, ext.peak_values, ext.peak_indices, ext.afd_max, ext.afd_total, ext.afd_sum or ext.nufo to true."
    }

    """
    scil_fodf_max_in_ventricles -h
    scil_fodf_metrics -h

    touch ${prefix}__peaks.nii.gz
    touch ${prefix}__peak_values.nii.gz
    touch ${prefix}__peak_indices.nii.gz
    touch ${prefix}__afd_max.nii.gz
    touch ${prefix}__afd_total.nii.gz
    touch ${prefix}__afd_sum.nii.gz
    touch ${prefix}__nufo.nii.gz
    touch ${prefix}__ventricles_mask.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
