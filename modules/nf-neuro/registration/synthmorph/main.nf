process REGISTRATION_SYNTHMORPH {
    tag "$meta.id"
    label 'process_high'

    container "freesurfer/synthmorph:4"
    containerOptions((workflow.containerEngine == 'docker') ? '--entrypoint ""' : "")

    input:
    tuple val(meta), path(fixed_image), path(moving_image)

    output:
    tuple val(meta), path("*_warped.nii.gz")                               , emit: image_warped
    tuple val(meta), path("*_warped_reference.nii.gz")                     , emit: fixed_warped
    tuple val(meta), path("*_forward{0,1,_standalone}_affine.lta")         , emit: forward_affine, optional: true
    tuple val(meta), path("*_forward0_deform.nii.gz")                      , emit: forward_warp, optional: true
    tuple val(meta), path("*_backward1_deform.nii.gz")                     , emit: backward_warp, optional: true
    tuple val(meta), path("*_backward{0,_standalone}_affine.lta")          , emit: backward_affine, optional: true
    tuple val(meta), path("*_forward[!_]*.{lta,nii.gz}", arity: '1..*')    , emit: forward_image_transform
    tuple val(meta), path("*_backward[!_]*.{lta,nii.gz}", arity: '1..*')   , emit: backward_image_transform
    tuple val(meta), path("*_backward[!_]*.{lta,nii.gz}", arity: '1..*')   , emit: forward_tractogram_transform
    tuple val(meta), path("*_forward[!_]*.{lta,nii.gz}", arity: '1..*')    , emit: backward_tractogram_transform
    path "versions.yml"                                                    , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def model_choices = ["rigid", "affine", "deform", "joint"]
    def models = [task.ext.models].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString() } ?: ["affine", "deform"]
    if ( !models.every{ it in model_choices } ) {
        error "[REGISTRATION_SYNTHMORPH] ext.models must be a list of ${model_choices}, got: ${task.ext.models}."
    }
    def weight_values = task.ext.weights in [null, "", []] ? [] : [task.ext.weights].flatten().collect{ it in [null, ""] ? "none" : it.toString() }
    def weights_needed = models.size() + models.count{ it == "joint" }
    if ( weight_values && weight_values.size() != weights_needed ) {
        error "[REGISTRATION_SYNTHMORPH] ext.weights must have one entry per model (two for 'joint', 'none' for the default weights): ${weights_needed} expected for ${models}, got: ${task.ext.weights}."
    }
    def weight_idx = 0
    models.each{ m ->
        if ( m == "joint" && weight_values && ((weight_values[weight_idx] == "none") != (weight_values[weight_idx + 1] == "none")) ) {
            error "[REGISTRATION_SYNTHMORPH] ext.weights for 'joint' must be 2 weights (affine and deformable) or 2 'none', got: ${weight_values[weight_idx..weight_idx + 1]}."
        }
        weight_idx += m == "joint" ? 2 : 1
    }
    if ( !(task.ext.regularization in [null, ""]) && !(task.ext.regularization.toString().isNumber() && (task.ext.regularization as double) > 0 && (task.ext.regularization as double) < 1) ) {
        error "[REGISTRATION_SYNTHMORPH] ext.regularization must be a number strictly between 0 and 1, got: ${task.ext.regularization}."
    }
    if ( !(task.ext.steps in [null, ""]) && !(task.ext.steps.toString().isInteger() && (task.ext.steps as int) >= 5) ) {
        error "[REGISTRATION_SYNTHMORPH] ext.steps must be an integer >= 5 (integration steps), got: ${task.ext.steps}."
    }
    if ( !(task.ext.extent in [null, ""]) && !(task.ext.extent.toString() in ["192", "256"]) ) {
        error "[REGISTRATION_SYNTHMORPH] ext.extent must be 192 or 256, got: ${task.ext.extent}."
    }
    def suffix = task.ext.suffix ? "${task.ext.suffix}_warped" : "warped"
    def weights = (weight_values ?: ["none"] * weights_needed).join(" ")
    def use_gpu = task.ext.use_gpu ? "-g" : ""
    def regularization = "-r ${!(task.ext.regularization in [null, ""]) ? task.ext.regularization : 0.5}"
    def steps = "-n ${!(task.ext.steps in [null, ""]) ? task.ext.steps : 7}"
    def extent = "-e ${!(task.ext.extent in [null, ""]) ? task.ext.extent : 256}"
    def update_header = task.ext.disable_resampling ? "-H" : ""
    def nthreads = task.ext.single_thread ? 1 : task.cpus

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}
    ${task.ext.use_gpu ? "" : 'export CUDA_VISIBLE_DEVICES="-1"'}

    echo "Available memory : ${task.memory}"

    moving_base=\$(basename "${moving_image}")
    ext=\${moving_base#*.}
    moving_id=\${moving_base%.\${ext}}
    moving_id=\${moving_id#${prefix}_*}

    moving=$moving_image
    mv $fixed_image fixed.nii.gz

    declare -A extension=(  ["affine"]="lta" \
                            ["rigid"]="lta" \
                            ["deform"]="nii.gz" \
                            ["joint"]="nii.gz" )

    weights=( $weights )

    i=0
    skip=0
    j=${models.size()}
    initializer=""
    init_assoc=""
    backward_transform=()

    for model in ${models.join(" ")}; do
        echo "Processing model: \$model"
        # Post-incrementation ensure no error on last index = 0
        ((j--))

        # One weight entry per model, two for "joint" (affine and deformable), "none" for the default weights.
        weight=""
        if [ "\${weights[i + skip]}" != "none" ]; then
            weight="-w \${weights[i + skip]}"
        fi
        if [ "\$model" = "joint" ]; then
            # Pre-incrementation ensure no error on first index = 0
            ((++skip))
            if [ "\${weights[i + skip]}" != "none" ]; then
                weight="\$weight -w \${weights[i + skip]}"
            fi
        fi

        args=""
        if [ \$model = "joint" ] || [ \$model = "deform" ]; then
            args="$regularization $steps"
        else
            args="$update_header"
        fi

        if [ \$initializer ]; then
            args="\$args -i \$initializer"
        fi

        current_backward=${prefix}_backward\${i}_\$model.\${extension[\$model]}

        mri_synthmorph register \$moving fixed.nii.gz -v -m \$model \$weight \$args \\
            -t ${prefix}_forward\${j}_\$model.\${extension[\$model]} \\
            -T \$current_backward \\
            -o warped.nii.gz -j ${nthreads} $extent $use_gpu

        if [ \$initializer ]; then
            standalone_initializer=\$(echo "\$initializer" | sed -r 's/(_forward|_backward)[[:digit:]]+/\\1_standalone/')
            standalone_backward=\$(echo "\$init_assoc" | sed -r 's/(_forward|_backward)[[:digit:]]+/\\1_standalone/')

            # Retag initializer and associated backward transform.
            mv \$initializer \$standalone_initializer
            mv \$init_assoc \$standalone_backward

            # -T output includes the initializer, so drop it from the chain.
            unset 'backward_transform[-1]'
        fi

        if [ \${extension[\$model]} = "lta" ]; then
            initializer=${prefix}_forward\${j}_\$model.\${extension[\$model]}
            init_assoc=${prefix}_backward\${i}_\$model.\${extension[\$model]}
        else
            moving=warped.nii.gz
        fi

        # Add the backward transform generated by the current registration.
        backward_transform+=( "\$current_backward" )

        # Pre-incrementation ensure no error on first index = 0
        ((++i))
    done

    echo "Backward transforms:"
    printf '  %s\\n' "\${backward_transform[@]}"

    # Apply the inverse registration transforms in reverse order.
    # A transform used as an initializer (-i) is not in the list,
    # because the next -T output already includes it.
    #
    # Example with models ["affine", "deform"]:
    #   backward_transform=( test_backward1_deform.nii.gz )

    current_image=fixed.nii.gz

    for (( k=\${#backward_transform[@]}-1; k>=0; k-- )); do
        transform="\${backward_transform[k]}"

        if [ "\$k" -eq 0 ]; then
            output_image=${prefix}_${suffix}_reference.nii.gz
        else
            output_image=${prefix}_${suffix}_reference_\$k.nii.gz
        fi

        echo "Applying backward transform: \$transform"
        echo "  Input : \$current_image"
        echo "  Output: \$output_image"

        mri_synthmorph apply \\
            "\$transform" \\
            "\$current_image" \\
            "\$output_image"

        current_image="\$output_image"
    done

    mv warped.nii.gz ${prefix}_\${moving_id}_${suffix}.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        synthmorph: 4
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def model_choices = ["rigid", "affine", "deform", "joint"]
    def models = [task.ext.models].flatten().findAll{ !(it in [null, ""]) }.collect{ it.toString() } ?: ["affine", "deform"]
    if ( !models.every{ it in model_choices } ) {
        error "[REGISTRATION_SYNTHMORPH] ext.models must be a list of ${model_choices}, got: ${task.ext.models}."
    }
    def weight_values = task.ext.weights in [null, "", []] ? [] : [task.ext.weights].flatten().collect{ it in [null, ""] ? "none" : it.toString() }
    def weights_needed = models.size() + models.count{ it == "joint" }
    if ( weight_values && weight_values.size() != weights_needed ) {
        error "[REGISTRATION_SYNTHMORPH] ext.weights must have one entry per model (two for 'joint', 'none' for the default weights): ${weights_needed} expected for ${models}, got: ${task.ext.weights}."
    }
    def weight_idx = 0
    models.each{ m ->
        if ( m == "joint" && weight_values && ((weight_values[weight_idx] == "none") != (weight_values[weight_idx + 1] == "none")) ) {
            error "[REGISTRATION_SYNTHMORPH] ext.weights for 'joint' must be 2 weights (affine and deformable) or 2 'none', got: ${weight_values[weight_idx..weight_idx + 1]}."
        }
        weight_idx += m == "joint" ? 2 : 1
    }
    if ( !(task.ext.regularization in [null, ""]) && !(task.ext.regularization.toString().isNumber() && (task.ext.regularization as double) > 0 && (task.ext.regularization as double) < 1) ) {
        error "[REGISTRATION_SYNTHMORPH] ext.regularization must be a number strictly between 0 and 1, got: ${task.ext.regularization}."
    }
    if ( !(task.ext.steps in [null, ""]) && !(task.ext.steps.toString().isInteger() && (task.ext.steps as int) >= 5) ) {
        error "[REGISTRATION_SYNTHMORPH] ext.steps must be an integer >= 5 (integration steps), got: ${task.ext.steps}."
    }
    if ( !(task.ext.extent in [null, ""]) && !(task.ext.extent.toString() in ["192", "256"]) ) {
        error "[REGISTRATION_SYNTHMORPH] ext.extent must be 192 or 256, got: ${task.ext.extent}."
    }
    def suffix = task.ext.suffix ? "${task.ext.suffix}_warped" : "warped"

    """
    mri_synthmorph -h

    moving_base=\$(basename "${moving_image}")
    ext=\${moving_base#*.}
    moving_id=\${moving_base%.\${ext}}
    moving_id=\${moving_id#${prefix}_*}

    touch ${prefix}_\${moving_id}_${suffix}.nii.gz
    touch ${prefix}_${suffix}_reference.nii.gz
    touch ${prefix}_forward1_affine.lta
    touch ${prefix}_forward0_warp.nii.gz
    touch ${prefix}_backward1_warp.nii.gz
    touch ${prefix}_backward0_affine.lta

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        synthmorph: 4
    END_VERSIONS
    """
}
