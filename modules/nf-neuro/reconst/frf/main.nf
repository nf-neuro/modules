

process RECONST_FRF {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(dwi), path(bval), path(bvec), path(mask), path(wm_mask), path(gm_mask), path(csf_mask)

    output:
        tuple val(meta), path("*__frf.txt")             , emit: frf, optional: true
        tuple val(meta), path("*__wm_frf.txt")          , emit: wm_frf, optional: true
        tuple val(meta), path("*__gm_frf.txt")          , emit: gm_frf, optional: true
        tuple val(meta), path("*__csf_frf.txt")         , emit: csf_frf, optional: true
        path "versions.yml"                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def method = task.ext.method ?: "ssst"
    def methods = ["ssst", "msmt"]
    if ( !(method in methods) ) {
        error "[RECONST_FRF] ext.method must be one of ${methods}, got: ${method}."
    }
    if ( task.ext.precision != null && !( "${task.ext.precision}".isInteger() && (task.ext.precision as int) >= 1 ) ) {
        error "[RECONST_FRF] ext.precision must be an integer >= 1 (number of decimals), got: ${task.ext.precision}."
    }
    if ( task.ext.set_frf && method == "ssst" && !task.ext.manual_frf ) {
        error "[RECONST_FRF] ext.set_frf = true with ext.method = 'ssst' needs ext.manual_frf (e.g. '15,4,4')."
    }
    if ( task.ext.set_frf && method == "msmt" ) {
        def missing = ["manual_wm_frf", "manual_gm_frf", "manual_csf_frf"].findAll{ !task.ext[it] }
        if ( missing ) {
            error "[RECONST_FRF] ext.set_frf = true with ext.method = 'msmt' needs ext.manual_wm_frf, ext.manual_gm_frf and ext.manual_csf_frf (e.g. '15,4,4,12,3,3'), missing: ${missing.collect{ "ext." + it }.join(", ")}."
        }
    }
    // Options that only apply to one method: warn and drop them otherwise.
    def ssst_only = ["fa", "fa_min", "dti_shells", "manual_frf"]
    def msmt_only = [
        "fodf_shells", "fa_thr_wm", "fa_thr_gm", "fa_thr_csf", "md_thr_gm", "md_thr_csf",
        "manual_wm_frf", "manual_gm_frf", "manual_csf_frf"
    ]
    (method == "ssst" ? msmt_only : ssst_only).findAll{ task.ext[it] != null }.each{
        log.warn "[RECONST_FRF] ext.${it} only applies to ext.method = '${method == "ssst" ? "msmt" : "ssst"}', but method is '${method}': ext.${it} is ignored."
    }
    def manual_options = method == "ssst" ? ["manual_frf"] : ["manual_wm_frf", "manual_gm_frf", "manual_csf_frf"]
    if ( !task.ext.set_frf ) {
        manual_options.findAll{ task.ext[it] != null }.each{
            log.warn "[RECONST_FRF] ext.${it} is only used with ext.set_frf = true: ext.${it} is ignored."
        }
    }

    def fa = task.ext.fa != null ? "--fa_thresh " + task.ext.fa : ""
    def fa_min = task.ext.fa_min != null ? "--min_fa_thresh " + task.ext.fa_min : ""
    def nvox_min = task.ext.nvox_min != null ? "--min_nvox " + task.ext.nvox_min : ""
    def roi_radius = !(task.ext.roi_radius in [null, ""]) ? "--roi_radii " + task.ext.roi_radius : ""
    def dwi_shell_tolerance = task.ext.dwi_shell_tolerance != null ? "--tolerance " + task.ext.dwi_shell_tolerance : ""
    def max_dti_shell_value = task.ext.max_dti_shell_value != null ? task.ext.max_dti_shell_value : 1500
    def min_fodf_shell_value = task.ext.min_fodf_shell_value != null ? task.ext.min_fodf_shell_value : 100
    def b0_thr_extract_b0 = task.ext.b0_thr_extract_b0 != null ? task.ext.b0_thr_extract_b0 : 10
    def dti_shells = task.ext.dti_shells ?: "\$(cut -d ' ' --output-delimiter=\$'\\n' -f 1- $bval | awk -F' ' '{v=int(\$1)}{if(v<=$max_dti_shell_value|| v<=$b0_thr_extract_b0)print v}' | sort | uniq)"
    def fodf_shells = task.ext.fodf_shells ? "0 " + task.ext.fodf_shells : "\$(cut -d ' ' --output-delimiter=\$'\\n' -f 1- $bval | awk -F' ' '{v=int(\$1)}{if(v>=$min_fodf_shell_value|| v<=$b0_thr_extract_b0)print v}' | sort | uniq)"
    def precision = task.ext.precision != null ? "--precision " + task.ext.precision : ""

    def fa_thr_wm = task.ext.fa_thr_wm != null ? "--fa_thr_wm " + task.ext.fa_thr_wm : ""
    def fa_thr_gm = task.ext.fa_thr_gm != null ? "--fa_thr_gm " + task.ext.fa_thr_gm : ""
    def fa_thr_csf = task.ext.fa_thr_csf != null ? "--fa_thr_csf " + task.ext.fa_thr_csf : ""
    def md_thr_gm = task.ext.md_thr_gm != null ? "--md_thr_gm " + task.ext.md_thr_gm : ""
    def md_thr_csf = task.ext.md_thr_csf != null ? "--md_thr_csf " + task.ext.md_thr_csf : ""

    def set_mask = mask ? "--mask $mask" : ""
    def set_wm_mask = wm_mask ? "--mask_wm $wm_mask" : ""
    def set_gm_mask = gm_mask ? "--mask_gm $gm_mask" : ""
    def set_csf_mask = csf_mask ? "--mask_csf $csf_mask" : ""

    def run_frf = ""
    if ( method == "ssst" ) {
        run_frf = """
        scil_dwi_extract_shell $dwi $bval $bvec $dti_shells \\
            dwi_dti_shells.nii.gz bval_dti_shells bvec_dti_shells \\
            $dwi_shell_tolerance -f -v

        scil_frf_ssst dwi_dti_shells.nii.gz bval_dti_shells bvec_dti_shells ${prefix}__frf.txt \\
            $set_mask $fa $fa_min $nvox_min $roi_radius --b0_threshold $b0_thr_extract_b0 $precision -v
        """
        if ( task.ext.set_frf ) {
            run_frf += """
            scil_frf_set_diffusivities ${prefix}__frf.txt "${task.ext.manual_frf}" \\
                ${prefix}__frf.txt $precision -f -v
            """
        }
    }
    else {
        run_frf = """
        scil_dwi_extract_shell $dwi $bval $bvec $fodf_shells \\
            dwi_fodf_shells.nii.gz bval_fodf_shells bvec_fodf_shells \\
            $dwi_shell_tolerance -f -v

        scil_frf_msmt dwi_fodf_shells.nii.gz bval_fodf_shells bvec_fodf_shells \\
            ${prefix}__wm_frf.txt ${prefix}__gm_frf.txt ${prefix}__csf_frf.txt \\
            $set_mask $set_wm_mask $set_gm_mask $set_csf_mask $fa_thr_wm $fa_thr_gm \\
            $fa_thr_csf $md_thr_gm $md_thr_csf $nvox_min $roi_radius \\
            $dwi_shell_tolerance --dti_bval_limit $max_dti_shell_value $precision -v
        """
        if ( task.ext.set_frf ) {
            run_frf += """
            scil_frf_set_diffusivities ${prefix}__wm_frf.txt "${task.ext.manual_wm_frf}" \\
                ${prefix}__wm_frf.txt $precision -f -v
            scil_frf_set_diffusivities ${prefix}__gm_frf.txt "${task.ext.manual_gm_frf}" \\
                ${prefix}__gm_frf.txt $precision -f -v
            scil_frf_set_diffusivities ${prefix}__csf_frf.txt "${task.ext.manual_csf_frf}" \\
                ${prefix}__csf_frf.txt $precision -f -v
            """
        }
    }

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    $run_frf

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def method = task.ext.method ?: "ssst"
    def methods = ["ssst", "msmt"]
    if ( !(method in methods) ) {
        error "[RECONST_FRF] ext.method must be one of ${methods}, got: ${method}."
    }
    if ( task.ext.precision != null && !( "${task.ext.precision}".isInteger() && (task.ext.precision as int) >= 1 ) ) {
        error "[RECONST_FRF] ext.precision must be an integer >= 1 (number of decimals), got: ${task.ext.precision}."
    }
    if ( task.ext.set_frf && method == "ssst" && !task.ext.manual_frf ) {
        error "[RECONST_FRF] ext.set_frf = true with ext.method = 'ssst' needs ext.manual_frf (e.g. '15,4,4')."
    }
    if ( task.ext.set_frf && method == "msmt" ) {
        def missing = ["manual_wm_frf", "manual_gm_frf", "manual_csf_frf"].findAll{ !task.ext[it] }
        if ( missing ) {
            error "[RECONST_FRF] ext.set_frf = true with ext.method = 'msmt' needs ext.manual_wm_frf, ext.manual_gm_frf and ext.manual_csf_frf (e.g. '15,4,4,12,3,3'), missing: ${missing.collect{ "ext." + it }.join(", ")}."
        }
    }

    """
    scil_dwi_extract_shell -h
    scil_frf_ssst -h
    scil_frf_set_diffusivities -h
    scil_frf_msmt -h

    touch ${prefix}__frf.txt
    touch ${prefix}__wm_frf.txt
    touch ${prefix}__gm_frf.txt
    touch ${prefix}__csf_frf.txt

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
