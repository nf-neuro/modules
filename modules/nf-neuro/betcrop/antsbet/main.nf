
process BETCROP_ANTSBET {
    tag "$meta.id"
    label 'process_high'

    container 'scilus/scilus:2.2.2'

    input:
    tuple val(meta), path(t1), path(template), path(tissues_probabilities), path(mask), path(initial_affine)

    output:
    tuple val(meta), path("*t1_bet.nii.gz")     , emit: t1
    tuple val(meta), path("*t1_bet_mask.nii.gz"), emit: mask
    path "versions.yml"                         , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    if ( task.ext.ants_rng_seed == 0 ) log.warn "[BETCROP_ANTSBET] ext.ants_rng_seed = 0 does not fix the seed (ANTs treats 0 as no fixed seed). Use a non-zero value, or leave it unset."
    def prefix = task.ext.prefix ?: "${meta.id}"
    def args = []
    if (mask) args += ["-f $mask"]
    if (initial_affine) args += ["-r $initial_affine"]

    """
    export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=${task.ext.single_thread ? 1 : task.cpus}
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}
    ${task.ext.ants_rng_seed != null ? "export ANTS_RANDOM_SEED=${task.ext.ants_rng_seed}" : ""}

    antsBrainExtraction.sh -d 3 -a $t1 -o bet/ -u 0 \
        -e $template -m $tissues_probabilities ${args.join(' ')}
    scil_volume_math convert bet/BrainExtractionMask.nii.gz \
        ${prefix}__t1_bet_mask.nii.gz --data_type uint8
    scil_volume_math multiplication $t1 ${prefix}__t1_bet_mask.nii.gz \
        ${prefix}__t1_bet.nii.gz --data_type float32

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
        ants: \$(antsRegistration --version | grep "Version" | sed -E 's/.*: v?([0-9.a-zA-Z-]+).*/\\1/')
    END_VERSIONS
    """

    stub:
    if ( task.ext.ants_rng_seed == 0 ) log.warn "[BETCROP_ANTSBET] ext.ants_rng_seed = 0 does not fix the seed (ANTs treats 0 as no fixed seed). Use a non-zero value, or leave it unset."
    def prefix = task.ext.prefix ?: "${meta.id}"

    """
    set +e
    function handle_code () {
    local code=\$?
    ignore=( 1 )
    [[ " \${ignore[@]} " =~ " \$code " ]] || exit \$code
    }
    trap 'handle_code' ERR

    antsBrainExtraction.sh
    scil_volume_math -h

    touch ${prefix}__t1_bet.nii.gz
    touch ${prefix}__t1_bet_mask.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
        ants: \$(antsRegistration --version | grep "Version" | sed -E 's/.*: v?([0-9.a-zA-Z-]+).*/\\1/')
    END_VERSIONS
    """
}
