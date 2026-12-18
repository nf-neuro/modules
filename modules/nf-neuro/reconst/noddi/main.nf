process RECONST_NODDI {
    tag "$meta.id"
    label 'process_medium'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(dwi), path(bval), path(bvec), path(mask), path(kernels), val(para_diff), val(iso_diff)

    output:
        tuple val(meta), path("*__dir.nii.gz")          , emit: dir, optional: true
        tuple val(meta), path("*__isovf.nii.gz")        , emit: isovf, optional: true
        tuple val(meta), path("*__icvf.nii.gz")         , emit: icvf, optional: true
        tuple val(meta), path("*__ecvf.nii.gz")         , emit: ecvf, optional: true
        tuple val(meta), path("*__odi.nii.gz")          , emit: odi, optional: true
        path("kernels")                                 , emit: kernels, optional: true
        path "versions.yml"                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    // scil_NODDI_maps --tolerance only accepts integers; the shell check needs a value >= 0.
    if ( task.ext.b_thr != null && !( "${task.ext.b_thr}".isInteger() && (task.ext.b_thr as int) >= 0 ) ) {
        error "[RECONST_NODDI] ext.b_thr must be an integer >= 0 (b-value tolerance in s/mm2), got: ${task.ext.b_thr}."
    }
    // The para_diff and iso_diff inputs take precedence; ext.para_diff and ext.iso_diff are the fallback.
    def para_diff_given = !(para_diff in [null, [], ""])
    def iso_diff_given = !(iso_diff in [null, [], ""])
    if ( task.ext.para_diff != null && para_diff_given ) {
        log.warn "[RECONST_NODDI] the para_diff input (${para_diff}) is given: ext.para_diff (${task.ext.para_diff}) is ignored."
    }
    if ( task.ext.iso_diff != null && iso_diff_given ) {
        log.warn "[RECONST_NODDI] the iso_diff input (${iso_diff}) is given: ext.iso_diff (${task.ext.iso_diff}) is ignored."
    }
    if ( task.ext.compute_only && kernels ) {
        log.warn "[RECONST_NODDI] ext.compute_only is ignored: the kernels input is given, so the kernels are loaded and the maps are fitted."
    }
    def para_diff_str = para_diff_given ? "--para_diff " + para_diff : task.ext.para_diff != null ? "--para_diff " + task.ext.para_diff : ""
    def iso_diff_str = iso_diff_given ? "--iso_diff " + iso_diff : task.ext.iso_diff != null ? "--iso_diff " + task.ext.iso_diff : ""
    def lambda1 = task.ext.noddi_lambda1 != null ? "--lambda1 " + task.ext.noddi_lambda1 : ""
    def lambda2 = task.ext.noddi_lambda2 != null ? "--lambda2 " + task.ext.noddi_lambda2 : ""
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    // Same b-value tolerance for the shell check below and for scil_NODDI_maps (scilpy default: 20).
    def b_threshold = task.ext.b_thr != null ? task.ext.b_thr : 20
    def b_thr = "--tolerance " + b_threshold
    def set_kernels = kernels ? "--load_kernels $kernels" : "--save_kernels kernels/"
    def set_mask = mask ? "--mask $mask" : ""
    def compute_only = task.ext.compute_only && !kernels ? "--compute_only" : ""

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}
    export OPENBLAS_NUM_THREADS=1

    # Check if data are multi-shell based on b-values and set number of clusters accordingly
    # Same tolerance as scil_NODDI_maps --tolerance (ext.b_thr, default 20)
    b_threshold=${b_threshold}

    # Load sorted values - handle both space and newline separated b-values
    vals=(\$(cat "$bval" | tr ' ' '\\n' | awk '{print int(\$1 + 0.5)}' | sort -n | uniq))

    clusters=1
    uniq_bvals=("\${vals[0]}")

    for ((i=1; i<\${#vals[@]}; i++)); do
        if (( \${vals[\$i]} - \${vals[\$i-1]} > \$b_threshold )); then
            ((clusters++))
            uniq_bvals+=("\${vals[\$i]}")
        fi
    done

    if [ \$clusters -lt 3 ]; then
        echo "Error: NODDI reconstruction requires multi-shell data (at least 2 non-zero b-value shells). Detected only \$clusters shell(s) with b-values: \${uniq_bvals[@]}"
        exit 1
    else
        echo "Detected \$clusters unique b-value shells: \${uniq_bvals[@]}"
    fi

    # Set home directory. This is problematic if the container is run
    # with non-root user which does not create a home directory, whilst
    # AMICO attempts to write in the home directory, raising an error.
    export HOME=/tmp

    scil_NODDI_maps $dwi $bval $bvec $para_diff_str $iso_diff_str $lambda1 \
        $lambda2 --processes $nthreads $b_thr $set_mask $set_kernels --skip_b0_check $compute_only

    if [ -z "${compute_only}" ];
    then
        mv results/fit_dir.nii.gz ${prefix}__dir.nii.gz
        mv results/fit_NDI.nii.gz ${prefix}__icvf.nii.gz    # ICVF -> NDI
        mv results/fit_FWF.nii.gz ${prefix}__isovf.nii.gz   # ISOVF -> FWF
        mv results/fit_ODI.nii.gz ${prefix}__odi.nii.gz     # ODI -> OD

        scil_volume_math subtraction 1 ${prefix}__icvf.nii.gz ${prefix}__ecvf.nii.gz

        rm -rf results
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    // scil_NODDI_maps --tolerance only accepts integers; the shell check needs a value >= 0.
    if ( task.ext.b_thr != null && !( "${task.ext.b_thr}".isInteger() && (task.ext.b_thr as int) >= 0 ) ) {
        error "[RECONST_NODDI] ext.b_thr must be an integer >= 0 (b-value tolerance in s/mm2), got: ${task.ext.b_thr}."
    }

    """
    # Set home directory. This is problematic if the container is run
    # with non-root user which does not create a home directory, whilst
    # AMICO attempts to write in the home directory, raising an error.
    export HOME=/tmp

    scil_NODDI_maps -h
    scil_volume_math -h

    mkdir kernels

    touch "${prefix}__dir.nii.gz"
    touch "${prefix}__icvf.nii.gz"
    touch "${prefix}__isovf.nii.gz"
    touch "${prefix}__ecvf.nii.gz"
    touch "${prefix}__odi.nii.gz"

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
