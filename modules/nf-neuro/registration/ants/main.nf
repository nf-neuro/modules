
process REGISTRATION_ANTS {
    tag "$meta.id"
    label 'process_medium'

    container "scilus/scilus:2.3.0"

    input:
        tuple val(meta), path(fixed_image), path(moving_image), path(fixed_mask), path(moving_mask)

    output:
        tuple val(meta), path("*_warped.nii.gz")                           , emit: image_warped
        tuple val(meta), path("*_warped_reference.nii.gz")                 , emit: fixed_warped
        tuple val(meta), path("*_forward1_affine.mat")                     , emit: forward_affine, optional: true
        tuple val(meta), path("*_forward0_warp.nii.gz")                    , emit: forward_warp, optional: true
        tuple val(meta), path("*_backward1_warp.nii.gz")                   , emit: backward_warp, optional: true
        tuple val(meta), path("*_backward0_affine.mat")                    , emit: backward_affine, optional: true
        tuple val(meta), path("*_forward*.{nii.gz,mat}", arity: '1..2')    , emit: forward_image_transform
        tuple val(meta), path("*_backward*.{nii.gz,mat}", arity: '1..2')   , emit: backward_image_transform
        tuple val(meta), path("*_backward*.{nii.gz,mat}", arity: '1..2')   , emit: forward_tractogram_transform
        tuple val(meta), path("*_forward*.{nii.gz,mat}", arity: '1..2')    , emit: backward_tractogram_transform
        tuple val(meta), path("*_registration_ants_mqc.gif")               , emit: mqc, optional: true
        path "versions.yml"                                                , emit: versions

    when:
        task.ext.when == null || task.ext.when

    script:
    if ( task.ext.ants_rng_seed == 0 ) log.warn "[REGISTRATION_ANTS] ext.ants_rng_seed = 0 does not fix the seed (ANTs treats 0 as no fixed seed). Use a non-zero value, or leave it unset."
    def transform_choices = ["t", "r", "a", "s", "sr", "so", "b", "br", "bo"]
    def initialization_types = ["geometric center": 0, "intensities": 1, "origin": 2]
    def precision_types = ["float": "f", "double": "d"]
    def transform = !(task.ext.transform in [null, ""]) ? task.ext.transform.toString() : "s"
    if ( !(transform in transform_choices) ) {
        error "[REGISTRATION_ANTS] ext.transform must be one of ${transform_choices}, got: ${task.ext.transform}."
    }
    if ( !(task.ext.initial_transform in [null, ""]) && !(task.ext.initial_transform in initialization_types.keySet()) ) {
        error "[REGISTRATION_ANTS] ext.initial_transform must be one of ${initialization_types.keySet() as List}, got: ${task.ext.initial_transform}."
    }
    if ( !(task.ext.precision in [null, ""]) && !(task.ext.precision in precision_types.keySet()) ) {
        error "[REGISTRATION_ANTS] ext.precision must be one of ${precision_types.keySet() as List}, got: ${task.ext.precision}."
    }
    if ( !(task.ext.dimension in [null, ""]) && !(task.ext.dimension.toString() in ["2", "3"]) ) {
        error "[REGISTRATION_ANTS] ext.dimension must be 2 or 3, got: ${task.ext.dimension}."
    }
    ["gradient_step", "spline_distance"].each { opt ->
        def v = task.ext."${opt}"
        if ( !(v in [null, ""]) && !(v.toString().isNumber() && (v as double) > 0) ) {
            error "[REGISTRATION_ANTS] ext.${opt} must be a number > 0, got: ${v}."
        }
    }
    if ( !(task.ext.histogram_bins in [null, ""]) && !(task.ext.histogram_bins.toString().isInteger() && (task.ext.histogram_bins as int) > 0) ) {
        error "[REGISTRATION_ANTS] ext.histogram_bins must be an integer > 0, got: ${task.ext.histogram_bins}."
    }
    if ( !(task.ext.histogram_bins in [null, ""]) && !task.ext.quick ) {
        log.warn "[REGISTRATION_ANTS] ext.histogram_bins is only used with ext.quick = true (antsRegistrationSyN.sh reads -r as the CC radius): it is ignored."
    }
    if ( task.ext.collapse_output != null ) {
        log.warn "[REGISTRATION_ANTS] ext.collapse_output was removed: the module always collapses the output transforms (ANTs default). It is ignored."
    }
    def args = task.ext.args ?: ''
    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.suffix ? "${task.ext.suffix}_warped" : "warped"
    def suffix_qc = task.ext.suffix_qc ? "${task.ext.suffix_qc}_" : ""
    def ants = task.ext.quick ? "antsRegistrationSyNQuick.sh" : "antsRegistrationSyN.sh"
    def dimension_value = !(task.ext.dimension in [null, ""]) ? task.ext.dimension : 3
    def dimension = "-d ${dimension_value}"
    def run_qc = task.ext.run_qc as Boolean || false
    def nthreads = task.ext.single_thread ? 1 : task.cpus
    args += " -n $nthreads"

    if ( !(task.ext.initial_transform in [null, ""]) ) args += " -i [$fixed_image,$moving_image,${initialization_types[task.ext.initial_transform]}]"
    if ( task.ext.quick && !(task.ext.histogram_bins in [null, ""]) ) args += " -r $task.ext.histogram_bins"
    if ( !(task.ext.spline_distance in [null, ""]) ) args += " -s $task.ext.spline_distance"
    if ( !(task.ext.gradient_step in [null, ""]) ) args += " -g $task.ext.gradient_step"
    if ( !(task.ext.precision in [null, ""]) ) args += " -p ${precision_types[task.ext.precision]}"
    // antsRegistrationSyN.sh reads -j and -y as 0/1: "true" is not understood by -y (repro mode stays off).
    if ( task.ext.histogram_matching ) args += " -j 1"
    if ( task.ext.repro_mode ) args += " -y 1"
    if ( fixed_mask || moving_mask ) args += " -x \"${fixed_mask ?: ''},${moving_mask ?: ''}\""

    """
    export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=${task.ext.single_thread ? 1 : task.cpus}
    ${task.ext.ants_rng_seed != null ? "export ANTS_RANDOM_SEED=${task.ext.ants_rng_seed}" : ""}
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    $ants $dimension -f $fixed_image -m $moving_image -o output -t $transform $args${task.ext.ants_rng_seed != null ? " -e ${task.ext.ants_rng_seed}" : ""}

    moving_base=\$(basename "${moving_image}")
    ext=\${moving_base#*.}
    moving_id=\${moving_base%.\${ext}}
    moving_id=\${moving_id#${prefix}_*}

    mv outputWarped.nii.gz ${prefix}_\${moving_id}_${suffix}.nii.gz
    mv outputInverseWarped.nii.gz ${prefix}_${suffix}_reference.nii.gz

    # antsRegistrationSyN.sh always writes the affine, also for "so" and "bo" (identity initialization).
    mv output0GenericAffine.mat ${prefix}_forward1_affine.mat

    if [ $transform != "t" ] && [ $transform != "r" ] && [ $transform != "a" ]; then
        mv output1InverseWarp.nii.gz ${prefix}_backward1_warp.nii.gz
        mv output1Warp.nii.gz ${prefix}_forward0_warp.nii.gz
    fi

    antsApplyTransforms -d ${dimension_value} -t [${prefix}_forward1_affine.mat,1] \
        -o Linear[${prefix}_backward0_affine.mat]

    ### ** QC ** ###
    if $run_qc; then
        mv $fixed_image fixed_image.nii.gz
        extract_dim=\$(mrinfo fixed_image.nii.gz -size)
        read sagittal_dim coronal_dim axial_dim <<< "\${extract_dim}"

        # Get the middle slice
        coronal_dim=\$((\$coronal_dim / 2))
        axial_dim=\$((\$axial_dim / 2))
        sagittal_dim=\$((\$sagittal_dim / 2))

        # Get fixed ID, moving ID already computed
        fixed_id=\$(basename $fixed_image .nii.gz)
        fixed_id=\${fixed_id#${prefix}_*}

        # Set viz params.
        viz_params="--display_slice_number --display_lr --size 256 256"
        # Iterate over images.
        for image in fixed_image warped; do
            mrconvert *\${image}.nii.gz \${image}_viz.nii.gz -stride -1,2,3
            scil_viz_volume_screenshot \${image}_viz.nii.gz \${image}_coronal.png \
                --slices \$coronal_dim --axis coronal \$viz_params
            scil_viz_volume_screenshot \${image}_viz.nii.gz \${image}_sagittal.png \
                --slices \$sagittal_dim --axis sagittal \$viz_params
            scil_viz_volume_screenshot \${image}_viz.nii.gz \${image}_axial.png \
                --slices \$axial_dim --axis axial \$viz_params

            if [ \$image != fixed_image ]; then
                title="Warped \${moving_id^^}"
            else
                title="Reference \${fixed_id^^}"
            fi

            convert +append \${image}_coronal*.png \${image}_axial*.png \
                \${image}_sagittal*.png \${image}_mosaic.png
            convert -annotate +20+230 "\${title}" -fill white -pointsize 30 \
                \${image}_mosaic.png \${image}_mosaic.png

            # Clean up.
            rm \${image}_coronal*.png \${image}_sagittal*.png \${image}_axial*.png
        done

        # Create GIF.
        convert -delay 10 -loop 0 -morph 10 \
            warped_mosaic.png fixed_image_mosaic.png warped_mosaic.png \
            ${prefix}_${suffix_qc}registration_ants_mqc.gif

        # Clean up.
        rm *_mosaic.png
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        ants: \$(antsRegistration --version | grep "Version" | sed -E 's/.*: v?([0-9.a-zA-Z-]+).*/\\1/')
        imagemagick: \$(convert -version | grep "Version:" | sed -E 's/.*ImageMagick ([0-9.-]+).*/\\1/')
        mrtrix: \$(mrinfo -version 2>&1 | grep "== mrinfo" | sed -E 's/== mrinfo ([0-9.]+).*/\\1/')
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    if ( task.ext.ants_rng_seed == 0 ) log.warn "[REGISTRATION_ANTS] ext.ants_rng_seed = 0 does not fix the seed (ANTs treats 0 as no fixed seed). Use a non-zero value, or leave it unset."
    def transform_choices = ["t", "r", "a", "s", "sr", "so", "b", "br", "bo"]
    def initialization_types = ["geometric center": 0, "intensities": 1, "origin": 2]
    def precision_types = ["float": "f", "double": "d"]
    def transform = !(task.ext.transform in [null, ""]) ? task.ext.transform.toString() : "s"
    if ( !(transform in transform_choices) ) {
        error "[REGISTRATION_ANTS] ext.transform must be one of ${transform_choices}, got: ${task.ext.transform}."
    }
    if ( !(task.ext.initial_transform in [null, ""]) && !(task.ext.initial_transform in initialization_types.keySet()) ) {
        error "[REGISTRATION_ANTS] ext.initial_transform must be one of ${initialization_types.keySet() as List}, got: ${task.ext.initial_transform}."
    }
    if ( !(task.ext.precision in [null, ""]) && !(task.ext.precision in precision_types.keySet()) ) {
        error "[REGISTRATION_ANTS] ext.precision must be one of ${precision_types.keySet() as List}, got: ${task.ext.precision}."
    }
    if ( !(task.ext.dimension in [null, ""]) && !(task.ext.dimension.toString() in ["2", "3"]) ) {
        error "[REGISTRATION_ANTS] ext.dimension must be 2 or 3, got: ${task.ext.dimension}."
    }
    ["gradient_step", "spline_distance"].each { opt ->
        def v = task.ext."${opt}"
        if ( !(v in [null, ""]) && !(v.toString().isNumber() && (v as double) > 0) ) {
            error "[REGISTRATION_ANTS] ext.${opt} must be a number > 0, got: ${v}."
        }
    }
    if ( !(task.ext.histogram_bins in [null, ""]) && !(task.ext.histogram_bins.toString().isInteger() && (task.ext.histogram_bins as int) > 0) ) {
        error "[REGISTRATION_ANTS] ext.histogram_bins must be an integer > 0, got: ${task.ext.histogram_bins}."
    }
    if ( !(task.ext.histogram_bins in [null, ""]) && !task.ext.quick ) {
        log.warn "[REGISTRATION_ANTS] ext.histogram_bins is only used with ext.quick = true (antsRegistrationSyN.sh reads -r as the CC radius): it is ignored."
    }
    if ( task.ext.collapse_output != null ) {
        log.warn "[REGISTRATION_ANTS] ext.collapse_output was removed: the module always collapses the output transforms (ANTs default). It is ignored."
    }
    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.suffix ? "${task.ext.suffix}_warped" : "warped"
    def suffix_qc = task.ext.suffix_qc ? "${task.ext.suffix_qc}_" : ""
    def run_qc = task.ext.run_qc as Boolean || false

    """
    set +e
    function handle_code () {
        local code=\$?
        ignore=( 1 )
        [[ " \${ignore[@]} " =~ " \$code " ]] || exit \$code
    }

    # Local trap to ignore awaited non-zero exit codes
    {
        trap 'handle_code' ERR
        antsRegistrationSyNQuick.sh -h
    }

    antsApplyTransforms -h
    convert -help .
    scil_viz_volume_screenshot -h

    moving_base=\$(basename "${moving_image}")
    ext=\${moving_base#*.}
    moving_id=\${moving_base%.\${ext}}
    moving_id=\${moving_id#${prefix}_*}

    touch ${prefix}_\${moving_id}_${suffix}.nii.gz
    touch ${prefix}_${suffix}_reference.nii.gz
    touch ${prefix}_forward1_affine.mat
    if [ $transform != "t" ] && [ $transform != "r" ] && [ $transform != "a" ]; then
        touch ${prefix}_forward0_warp.nii.gz
        touch ${prefix}_backward1_warp.nii.gz
    fi
    touch ${prefix}_backward0_affine.mat

    if $run_qc; then
        touch ${prefix}_${suffix_qc}registration_ants_mqc.gif
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        ants: \$(antsRegistration --version | grep "Version" | sed -E 's/.*: v?([0-9.a-zA-Z-]+).*/\\1/')
        imagemagick: \$(convert -version | grep "Version:" | sed -E 's/.*ImageMagick ([0-9.-]+).*/\\1/')
        mrtrix: \$(mrinfo -version 2>&1 | grep "== mrinfo" | sed -E 's/== mrinfo ([0-9.]+).*/\\1/')
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
