
process RECONST_IHMT {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
    tuple val(meta), path(altpn), path(altnp), path(pos), path(neg), path(mtoff_pd),
        path(mtoff_t1), path(mask), path(jsons), val(acq_params), path(b1), path(b1_fit)

    output:
    tuple val(meta), path("ihMT_native_maps")        , emit: ihmt_maps
    tuple val(meta), path("Complementary_maps")      , emit: comp_maps, optional: true
    path "versions.yml"                              , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    // B1 correction options: fixed choices and values scil_mti_maps_ihMT can use.
    def b1_methods = ["empiric", "model_based"]
    def b1_method = task.ext.b1_correction_method != null ? task.ext.b1_correction_method : "empiric"
    if ( !(b1_method in b1_methods) ) {
        error "[RECONST_IHMT] ext.b1_correction_method must be one of ${b1_methods}, got: ${b1_method}."
    }
    if ( task.ext.b1_nominal != null && !( "${task.ext.b1_nominal}".isNumber() && (task.ext.b1_nominal as double) > 0 ) ) {
        error "[RECONST_IHMT] ext.b1_nominal must be a number above 0 (the B1 map is divided by it), got: ${task.ext.b1_nominal}."
    }
    if ( task.ext.b1_smooth != null && !( "${task.ext.b1_smooth}".isInteger() && (task.ext.b1_smooth as int) >= 1 ) ) {
        error "[RECONST_IHMT] ext.b1_smooth must be an integer >= 1 (smoothing window, in voxels), got: ${task.ext.b1_smooth}."
    }
    if ( b1 && b1_method == "model_based" && !b1_fit ) {
        error "[RECONST_IHMT] ext.b1_correction_method = 'model_based' needs the b1_fit input (B1 fit values .mat files)."
    }
    // The B1 options only apply with the b1 input: warn when a non-default value is dropped.
    def use_b1_fit = b1_fit ? true : false
    if ( !b1 ) {
        if ( b1_method != "empiric" ) {
            log.warn "[RECONST_IHMT] ext.b1_correction_method only applies with the b1 input, which is not given: ext.b1_correction_method is ignored."
        }
        if ( task.ext.b1_nominal != null && (task.ext.b1_nominal as double) != 100 ) {
            log.warn "[RECONST_IHMT] ext.b1_nominal only applies with the b1 input, which is not given: ext.b1_nominal is ignored."
        }
        if ( task.ext.b1_smooth != null && (task.ext.b1_smooth as int) != 5 ) {
            log.warn "[RECONST_IHMT] ext.b1_smooth only applies with the b1 input, which is not given: ext.b1_smooth is ignored."
        }
        if ( use_b1_fit ) {
            log.warn "[RECONST_IHMT] The b1_fit input only applies with the b1 input, which is not given: b1_fit is ignored."
            use_b1_fit = false
        }
    }
    else if ( use_b1_fit && b1_method != "model_based" ) {
        log.warn "[RECONST_IHMT] The b1_fit input only applies with ext.b1_correction_method = 'model_based', but it is '${b1_method}': b1_fit is ignored."
        use_b1_fit = false
    }

    def extended = task.ext.extended ? "--extended" : ""
    def filtering = task.ext.filtering ? "--filtering" : ""
    def set_jsons = jsons ? "--in_jsons $jsons" : ""
    def set_acq_params = acq_params ? "--in_acq_parameters ${acq_params.join(" ")}" : ""
    def set_mtoff_t1 = mtoff_t1 ? "--in_mtoff_t1 $mtoff_t1" : ""
    def set_mask = mask ? "--mask $mask" : ""
    def set_b1 = b1 ? "--in_B1_map $b1" : ""
    def set_b1_method = b1 ? "--B1_correction_method " + b1_method : ""
    def set_b1_fitvalues = use_b1_fit ? "--B1_fitvalues $b1_fit" : ""
    def b1_nominal = b1 && task.ext.b1_nominal != null ? "--B1_nominal " + task.ext.b1_nominal : ""
    def b1_smooth = b1 && task.ext.b1_smooth != null ? "--B1_smooth_dims " + task.ext.b1_smooth : ""

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_mti_maps_ihMT . --in_altpn $altpn --in_altnp $altnp --in_positive $pos \
        --in_negative $neg --in_mtoff_pd $mtoff_pd $set_mtoff_t1 --out_prefix $prefix \
        $set_mask $set_jsons $set_acq_params $set_b1 $set_b1_method \
        $set_b1_fitvalues $b1_nominal $b1_smooth $extended $filtering

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    // B1 correction options: fixed choices and values scil_mti_maps_ihMT can use.
    def b1_methods = ["empiric", "model_based"]
    def b1_method = task.ext.b1_correction_method != null ? task.ext.b1_correction_method : "empiric"
    if ( !(b1_method in b1_methods) ) {
        error "[RECONST_IHMT] ext.b1_correction_method must be one of ${b1_methods}, got: ${b1_method}."
    }
    if ( task.ext.b1_nominal != null && !( "${task.ext.b1_nominal}".isNumber() && (task.ext.b1_nominal as double) > 0 ) ) {
        error "[RECONST_IHMT] ext.b1_nominal must be a number above 0 (the B1 map is divided by it), got: ${task.ext.b1_nominal}."
    }
    if ( task.ext.b1_smooth != null && !( "${task.ext.b1_smooth}".isInteger() && (task.ext.b1_smooth as int) >= 1 ) ) {
        error "[RECONST_IHMT] ext.b1_smooth must be an integer >= 1 (smoothing window, in voxels), got: ${task.ext.b1_smooth}."
    }
    if ( b1 && b1_method == "model_based" && !b1_fit ) {
        error "[RECONST_IHMT] ext.b1_correction_method = 'model_based' needs the b1_fit input (B1 fit values .mat files)."
    }

    """
    scil_mti_maps_ihMT -h
    mkdir ihMT_native_maps
    mkdir Complementary_maps

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
