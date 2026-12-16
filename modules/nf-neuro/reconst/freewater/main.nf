
process RECONST_FREEWATER {
    tag "$meta.id"
    label 'process_low'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(dwi), path(bval), path(bvec), path(mask), path(kernels), val(para_diff), val(iso_diff), val(perp_diff_min), val(perp_diff_max)

    output:
        tuple val(meta), path("*__dwi_fw_corrected.nii.gz")  , emit: dwi_fw_corrected, optional: true
        tuple val(meta), path("*__dir.nii.gz")               , emit: dir, optional: true
        tuple val(meta), path("*__fibervolume.nii.gz")       , emit: fibervolume, optional: true
        tuple val(meta), path("*__fwf.nii.gz")               , emit: fwf, optional: true
        tuple val(meta), path("*__nrmse.nii.gz")             , emit: nrmse, optional: true
        path("kernels")                                      , emit: kernels, optional: true
        path "versions.yml"                                  , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    // scil_freewater_maps --b_thr only accepts integers.
    if ( task.ext.b_thr != null && !( "${task.ext.b_thr}".isInteger() && (task.ext.b_thr as int) >= 0 ) ) {
        error "[RECONST_FREEWATER] ext.b_thr must be an integer >= 0 (b-value tolerance in s/mm2), got: ${task.ext.b_thr}."
    }
    // ext.para_diff, ext.iso_diff, ext.perp_diff_min and ext.perp_diff_max take precedence
    // over the inputs of the same name.
    def priors = [para_diff: para_diff, iso_diff: iso_diff, perp_diff_min: perp_diff_min, perp_diff_max: perp_diff_max]
    def priors_args = priors.collect { name, input_value ->
        def ext_value = task.ext[name]
        if ( ext_value != null && input_value ) {
            log.warn "[RECONST_FREEWATER] ext.${name} (${ext_value}) is set: the ${name} input (${input_value}) is ignored."
        }
        ext_value != null ? "--${name} ${ext_value}" : input_value ? "--${name} ${input_value}" : ""
    }.join(" ")
    if ( task.ext.compute_only && kernels ) {
        log.warn "[RECONST_FREEWATER] ext.compute_only is ignored: the kernels input is given, so the kernels are loaded and the maps are fitted."
    }
    def lambda1 = task.ext.fw_lambda1 != null ? "--lambda1 " + task.ext.fw_lambda1 : ""
    def lambda2 = task.ext.fw_lambda2 != null ? "--lambda2 " + task.ext.fw_lambda2 : ""
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    def b_thr = task.ext.b_thr != null ? "--b_thr " + task.ext.b_thr : ""
    def set_kernels = kernels ? "--load_kernels $kernels" : "--save_kernels kernels/"
    def set_mask = mask ? "--mask $mask" : ""
    def compute_only = task.ext.compute_only && !kernels ? "--compute_only" : ""

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}
    export OPENBLAS_NUM_THREADS=1
    # Set home directory. This is problematic if the container is run
    # with non-root user which does not create a home directory, whilst
    # AMICO attempts to write in the home directory, raising an error.
    export HOME=/tmp

    scil_freewater_maps $dwi $bval $bvec $priors_args \
        $lambda1 $lambda2 --processes $nthreads $b_thr \
        $set_mask $set_kernels $compute_only

    if [ -z "${compute_only}" ]; then
        mv results/DWI_corrected.nii.gz ${prefix}__dwi_fw_corrected.nii.gz
        mv results/fit_dir.nii.gz ${prefix}__dir.nii.gz
        mv results/fit_FiberVolume.nii.gz ${prefix}__fibervolume.nii.gz
        mv results/fit_FW.nii.gz ${prefix}__fwf.nii.gz
        mv results/fit_NRMSE.nii.gz ${prefix}__nrmse.nii.gz

        rm -rf results
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    // scil_freewater_maps --b_thr only accepts integers.
    if ( task.ext.b_thr != null && !( "${task.ext.b_thr}".isInteger() && (task.ext.b_thr as int) >= 0 ) ) {
        error "[RECONST_FREEWATER] ext.b_thr must be an integer >= 0 (b-value tolerance in s/mm2), got: ${task.ext.b_thr}."
    }

    """
    # Set home directory. This is problematic if the container is run
    # with non-root user which does not create a home directory, whilst
    # AMICO attempts to write in the home directory, raising an error.
    export HOME=/tmp

    scil_freewater_maps -h
    mkdir kernels
    touch "${prefix}__dwi_fw_corrected.nii.gz"
    touch "${prefix}__dir.nii.gz"
    touch "${prefix}__fibervolume.nii.gz"
    touch "${prefix}__fwf.nii.gz"
    touch "${prefix}__nrmse.nii.gz"

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
