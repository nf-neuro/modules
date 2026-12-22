process RECONST_SHSIGNAL {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(dwi), path(bval), path(bvec), path(mask) /* optional, value = [] */

    output:
        tuple val(meta), path("*__dwi_sh.nii.gz")   , emit: sh_signal
        path "versions.yml"                         , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def args = task.ext.args ?: ''
    def prefix = task.ext.prefix ?: "${meta.id}"
    // Numeric options use `!= null`: 0 is a valid value for scilpy.
    def max_shell_bvalue = task.ext.max_shell_bvalue != null ? task.ext.max_shell_bvalue : 1500
    def b0_thr_extract_b0 = task.ext.b0_thr_extract_b0 != null ? task.ext.b0_thr_extract_b0 : 20
    def sh_order = task.ext.sh_order != null ? task.ext.sh_order : 4
    def sh_basis = task.ext.sh_basis ?: "descoteaux07_legacy"
    def allowed_sh_basis = ["descoteaux07", "tournier07", "descoteaux07_legacy", "tournier07_legacy"]
    if ( !allowed_sh_basis.contains(sh_basis.toString()) ) {
        error "[RECONST_SHSIGNAL] ext.sh_basis must be one of ${allowed_sh_basis}, got: ${sh_basis}."
    }
    if ( !(sh_order.toString().isInteger() && sh_order.toString().toInteger() >= 0 && sh_order.toString().toInteger() % 2 == 0) ) {
        error "[RECONST_SHSIGNAL] ext.sh_order must be an even integer >= 0, got: ${sh_order}."
    }
    if ( !task.ext.shell_to_fit && max_shell_bvalue <= b0_thr_extract_b0 ) {
        error "[RECONST_SHSIGNAL] ext.max_shell_bvalue (${max_shell_bvalue}) must be greater than ext.b0_thr_extract_b0 (${b0_thr_extract_b0}), otherwise no shell is selected."
    }
    def smoothing = task.ext.smoothing != null ? task.ext.smoothing : 0.006
    def attenuation_only = task.ext.fit_attenuation_only ? "--use_attenuation" : ""
    def shell_to_fit = task.ext.shell_to_fit ?: "\$(cut -d ' ' --output-delimiter=\$'\\n' -f 1- $bval | awk -F' ' '{v=int(\$1)}{if(v<=$max_shell_bvalue|| v<=$b0_thr_extract_b0)print v}' | sort | uniq)"

    if ( mask ) args += " --mask $mask"
    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_dwi_extract_shell $dwi $bval $bvec $shell_to_fit \
        dwi_sh_shells.nii.gz bval_sh_shells bvec_sh_shells -f

    scil_dwi_to_sh dwi_sh_shells.nii.gz bval_sh_shells bvec_sh_shells \
        ${prefix}__dwi_sh.nii.gz \
        --sh_order $sh_order --sh_basis $sh_basis --smooth $smoothing \
        $attenuation_only --b0_threshold $b0_thr_extract_b0 $args

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def max_shell_bvalue = task.ext.max_shell_bvalue != null ? task.ext.max_shell_bvalue : 1500
    def b0_thr_extract_b0 = task.ext.b0_thr_extract_b0 != null ? task.ext.b0_thr_extract_b0 : 20
    def sh_order = task.ext.sh_order != null ? task.ext.sh_order : 4
    def sh_basis = task.ext.sh_basis ?: "descoteaux07_legacy"
    def allowed_sh_basis = ["descoteaux07", "tournier07", "descoteaux07_legacy", "tournier07_legacy"]
    if ( !allowed_sh_basis.contains(sh_basis.toString()) ) {
        error "[RECONST_SHSIGNAL] ext.sh_basis must be one of ${allowed_sh_basis}, got: ${sh_basis}."
    }
    if ( !(sh_order.toString().isInteger() && sh_order.toString().toInteger() >= 0 && sh_order.toString().toInteger() % 2 == 0) ) {
        error "[RECONST_SHSIGNAL] ext.sh_order must be an even integer >= 0, got: ${sh_order}."
    }
    if ( !task.ext.shell_to_fit && max_shell_bvalue <= b0_thr_extract_b0 ) {
        error "[RECONST_SHSIGNAL] ext.max_shell_bvalue (${max_shell_bvalue}) must be greater than ext.b0_thr_extract_b0 (${b0_thr_extract_b0}), otherwise no shell is selected."
    }

    """
    scil_dwi_extract_shell -h
    scil_dwi_to_sh -h

    touch ${prefix}__dwi_sh.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
