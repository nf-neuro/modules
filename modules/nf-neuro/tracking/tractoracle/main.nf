process TRACKING_TRACTORACLE {
    tag "${meta.id}"
    label 'process_single'

    container 'mrzarfir/tractoracle-irt:base'

    input:
    tuple val(meta), path(wm), path(gm), path(csf), path(fodf)

    output:
    tuple val(meta), path("*__tracking.trk"), emit: trk
    tuple val(meta), path("*__interface.nii.gz"), emit: interface_mask
    path "versions.yml", emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    ["n_actor", "npv"].findAll{ task.ext[it] != null && task.ext[it] < 1 }.each{
        error "[TRACKING_TRACTORACLE] ext.${it} must be an integer >= 1, got: ${task.ext[it]}."
    }
    if ( task.ext.compress != null && task.ext.compress < 0 ) {
        error "[TRACKING_TRACTORACLE] ext.compress must be >= 0 (mm, 0 means no compression), got: ${task.ext.compress}."
    }
    if ( task.ext.min_length != null && task.ext.min_length < 0 ) {
        error "[TRACKING_TRACTORACLE] ext.min_length must be >= 0 (mm), got: ${task.ext.min_length}."
    }
    def min_length = task.ext.min_length != null ? task.ext.min_length : 20
    def max_length = task.ext.max_length != null ? task.ext.max_length : 200
    if ( max_length < min_length ) {
        error "[TRACKING_TRACTORACLE] ext.max_length (${max_length}) must be >= ext.min_length (${min_length})."
    }

    def compress = task.ext.compress != null ? task.ext.compress : 0.1
    def n_actor = task.ext.n_actor != null ? task.ext.n_actor : 10000
    def npv = task.ext.npv != null ? task.ext.npv : 1
    def agent_checkpoint = task.ext.agent_checkpoint ?: "public://sac_irt_inferno"
    def rng_seed = task.ext.tractoracle_rng_seed != null ? "--rng_seed ${task.ext.tractoracle_rng_seed}" : ""

    """
    uv run scil_tracking_pft_maps.py ${wm} ${gm} ${csf} \
        --include ${prefix}__map_include.nii.gz \
        --exclude ${prefix}__map_exclude.nii.gz \
        --interface ${prefix}__interface.nii.gz -f

    uv run /tractoracle_irt/tractoracle_irt/runners/ttl_track.py \
        ${fodf} \
        ${prefix}__interface.nii.gz \
        ${wm} \
        --out_tractogram ${prefix}__tracking.trk \
        --agent_checkpoint ${agent_checkpoint} \
        --compress ${compress} \
        --n_actor ${n_actor} \
        --npv ${npv} \
        --min_length ${min_length} \
        --max_length ${max_length} \
        ${rng_seed}

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        tractoracle-irt: \$(uv pip -q -n list | grep tractoracle-irt | tr -s ' ' | cut -d' ' -f2)
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"

    ["n_actor", "npv"].findAll{ task.ext[it] != null && task.ext[it] < 1 }.each{
        error "[TRACKING_TRACTORACLE] ext.${it} must be an integer >= 1, got: ${task.ext[it]}."
    }
    if ( task.ext.compress != null && task.ext.compress < 0 ) {
        error "[TRACKING_TRACTORACLE] ext.compress must be >= 0 (mm, 0 means no compression), got: ${task.ext.compress}."
    }
    if ( task.ext.min_length != null && task.ext.min_length < 0 ) {
        error "[TRACKING_TRACTORACLE] ext.min_length must be >= 0 (mm), got: ${task.ext.min_length}."
    }
    def min_length = task.ext.min_length != null ? task.ext.min_length : 20
    def max_length = task.ext.max_length != null ? task.ext.max_length : 200
    if ( max_length < min_length ) {
        error "[TRACKING_TRACTORACLE] ext.max_length (${max_length}) must be >= ext.min_length (${min_length})."
    }

    """

    touch ${prefix}__interface.nii.gz
    touch ${prefix}__tracking.trk

    uv run scil_tracking_pft_maps.py -h
    uv run /tractoracle_irt/tractoracle_irt/runners/ttl_track.py -h

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        tractoracle-irt: \$(uv pip -q -n list | grep tractoracle-irt | tr -s ' ' | cut -d' ' -f2)
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
