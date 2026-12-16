
process DENOISING_NLMEANS {
    tag "$meta.id"
    label 'process_medium'

    container "scilus/scilpy:2.2.2_cpu"

    input:
    tuple val(meta), path(image), path(mask), path(mask_sigma)

    output:
    tuple val(meta), path("*__denoised.nii.gz")     , emit: image
    tuple val(meta), path("*__piesno_mask.nii.gz")  , emit: piesno_mask, optional: true
    path "versions.yml"                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def gaussian = task.ext.gaussian ? "--gaussian" : ""
    // scil_denoising_nlmeans needs exactly one of --sigma, --piesno or --basic_sigma.
    def method = task.ext.noise_method ?: "basic_sigma"
    def methods = ["basic_sigma", "piesno", "sigma"]
    if ( !(method in methods) ) {
        error "[DENOISING_NLMEANS] ext.noise_method must be one of ${methods}, got: ${method}."
    }
    if ( method == "sigma" && task.ext.sigma == null ) {
        error "[DENOISING_NLMEANS] ext.noise_method = 'sigma' needs ext.sigma (the noise standard deviation)."
    }
    if ( method != "sigma" && task.ext.sigma != null ) {
        log.warn "[DENOISING_NLMEANS] ext.sigma is only used with ext.noise_method = 'sigma', but noise_method is '${method}': ext.sigma is ignored."
    }
    def noise_method = method == "sigma" ? "--sigma ${task.ext.sigma}" : "--${method}"
    // scilpy needs the number of coils for basic_sigma and piesno (at least 1 for piesno).
    if ( method in ["basic_sigma", "piesno"] && task.ext.number_of_coils == null ) {
        error "[DENOISING_NLMEANS] ext.noise_method = '${method}' needs ext.number_of_coils (e.g. 1)."
    }
    if ( method == "piesno" && task.ext.number_of_coils < 1 ) {
        error "[DENOISING_NLMEANS] ext.noise_method = 'piesno' needs ext.number_of_coils >= 1, got: ${task.ext.number_of_coils}."
    }
    // Options that scilpy only accepts with one noise estimation method: ignore them otherwise.
    def use_sigma_from_all_voxels = task.ext.sigma_from_all_voxels ? true : false
    def use_mask_sigma = mask_sigma ? true : false
    def use_save_piesno_mask = task.ext.save_piesno_mask ? true : false
    if ( use_sigma_from_all_voxels && method != "basic_sigma" ) {
        log.warn "[DENOISING_NLMEANS] ext.sigma_from_all_voxels only applies to ext.noise_method = 'basic_sigma', but noise_method is '${method}': ext.sigma_from_all_voxels is ignored."
        use_sigma_from_all_voxels = false
    }
    if ( use_mask_sigma && method != "basic_sigma" ) {
        log.warn "[DENOISING_NLMEANS] The mask_sigma input only applies to ext.noise_method = 'basic_sigma', but noise_method is '${method}': mask_sigma is ignored."
        use_mask_sigma = false
    }
    if ( use_mask_sigma && use_sigma_from_all_voxels ) {
        error "[DENOISING_NLMEANS] The mask_sigma input and ext.sigma_from_all_voxels cannot both be used: choose one."
    }
    if ( use_save_piesno_mask && method != "piesno" ) {
        log.warn "[DENOISING_NLMEANS] ext.save_piesno_mask only applies to ext.noise_method = 'piesno', but noise_method is '${method}': ext.save_piesno_mask is ignored."
        use_save_piesno_mask = false
    }
    def ncoils = task.ext.number_of_coils != null ? "--number_coils $task.ext.number_of_coils" : ""
    def sigma_from_all_voxels = use_sigma_from_all_voxels ? "--sigma_from_all_voxels" : ""
    def save_piesno_mask = use_save_piesno_mask ? "--save_piesno_mask ${prefix}__piesno_mask.nii.gz" : ""
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    def args = ["--processes $nthreads"]
    if (mask) args += ["--mask_denoise $mask"]
    if (use_mask_sigma) args += ["--mask_sigma $mask_sigma"]

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_denoising_nlmeans $image ${prefix}__denoised.nii.gz \
        $gaussian $noise_method $ncoils $save_piesno_mask $sigma_from_all_voxels ${args.join(" ")}

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"

    """
    scil_denoising_nlmeans -h

    touch ${prefix}__denoised.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
