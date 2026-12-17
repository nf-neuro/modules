
process TRACKING_PFTTRACKING {
    tag "$meta.id"
    label 'process_high_memory'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(wm), path(gm), path(csf), path(fodf), path(fa)

    output:
        tuple val(meta), path("*__pft_tracking.trk")            , emit: trk
        tuple val(meta), path("*__pft_tracking_config.json")    , emit: config
        tuple val(meta), path("*__map_include.nii.gz")          , emit: includes
        tuple val(meta), path("*__map_exclude.nii.gz")          , emit: excludes
        tuple val(meta), path("*__pft_seeding_mask.nii.gz")     , emit: seeding
        tuple val(meta), path("*__pft_tracking_mqc.png")        , emit: mqc, optional: true
        tuple val(meta), path("*__pft_tracking_stats.json")     , emit: global_mqc, optional: true
        path "versions.yml"                                     , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    def mask_types = ["wm", "fa", "interface"]
    def pft_seeding_mask = task.ext.pft_seeding_mask_type ?: "wm"
    if ( !(pft_seeding_mask in mask_types) ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding_mask_type must be one of ${mask_types}, got: ${pft_seeding_mask}."
    }
    if ( !fa && pft_seeding_mask == "fa" ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding_mask_type = 'fa' needs the fa input."
    }
    def seeding_types = ["npv", "nt"]
    def pft_seeding = task.ext.pft_seeding ?: "npv"
    if ( !(pft_seeding in seeding_types) ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding must be one of ${seeding_types}, got: ${pft_seeding}."
    }
    if ( task.ext.pft_nbr_seeds == null && pft_seeding == "nt" ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding = 'nt' needs ext.pft_nbr_seeds (total number of seeds, e.g. 100000)."
    }
    if ( task.ext.pft_nbr_seeds != null && task.ext.pft_nbr_seeds < 1 ) {
        error "[TRACKING_PFTTRACKING] ext.pft_nbr_seeds must be an integer >= 1, got: ${task.ext.pft_nbr_seeds}."
    }
    def algos = ["det", "prob"]
    def pft_algo = task.ext.pft_algo ?: "prob"
    if ( !(pft_algo in algos) ) {
        error "[TRACKING_PFTTRACKING] ext.pft_algo must be one of ${algos}, got: ${pft_algo}."
    }
    def sh_bases = ["descoteaux07_legacy", "descoteaux07", "tournier07", "tournier07_legacy"]
    if ( task.ext.basis && !(task.ext.basis in sh_bases) ) {
        error "[TRACKING_PFTTRACKING] ext.basis must be one of ${sh_bases}, got: ${task.ext.basis}."
    }
    def positive = [
        pft_step: "mm", pft_step_pct: "% of the smallest voxel dimension", pft_min_len: "mm",
        pft_particles: "number of particles", pft_back: "mm", pft_front: "mm"
    ]
    positive.findAll{ name, unit -> task.ext[name] != null && task.ext[name] <= 0 }.each{ name, unit ->
        error "[TRACKING_PFTTRACKING] ext.${name} must be > 0 (${unit}), got: ${task.ext[name]}."
    }
    // An unset length uses scilpy's default: 10 mm (min), 300 mm (max).
    def pft_min_len_used = task.ext.pft_min_len != null ? task.ext.pft_min_len : 10.0
    def pft_max_len_used = task.ext.pft_max_len != null ? task.ext.pft_max_len : 300.0
    if ( pft_max_len_used < pft_min_len_used ) {
        error "[TRACKING_PFTTRACKING] ext.pft_max_len (${pft_max_len_used}) must be >= ext.pft_min_len (${pft_min_len_used}). An unset length uses scilpy's default (min 10 mm, max 300 mm)."
    }
    if ( task.ext.pft_compress_value != null && task.ext.pft_compress_value < 0 ) {
        error "[TRACKING_PFTTRACKING] ext.pft_compress_value must be >= 0 (mm, 0 disables compression), got: ${task.ext.pft_compress_value}."
    }
    // Options that only apply to another mode: warn and drop them.
    if ( task.ext.pft_step != null && task.ext.pft_step_pct != null ) {
        log.warn "[TRACKING_PFTTRACKING] ext.pft_step and ext.pft_step_pct are both set: ext.pft_step is used and ext.pft_step_pct is ignored."
    }

    def pft_fa_threshold = task.ext.pft_fa_seeding_mask_threshold != null ? task.ext.pft_fa_seeding_mask_threshold : 0.1
    def pft_wm_threshold = task.ext.pft_wm_seeding_mask_threshold != null ? task.ext.pft_wm_seeding_mask_threshold : 0.5

    def pft_rng_seed = task.ext.pft_rng_seed != null ? "--seed " + task.ext.pft_rng_seed : ""
    def compress = task.ext.pft_compress_value ? "--compress " + task.ext.pft_compress_value : ""
    def algo = "--algo " + pft_algo
    def pft_nbr_seeds_used = task.ext.pft_nbr_seeds != null ? task.ext.pft_nbr_seeds : 5
    def pft_nbr_seeds = "--" + pft_seeding + " " + pft_nbr_seeds_used
    def pft_step = task.ext.pft_step != null ? "--step "  + task.ext.pft_step : ""
    def pft_step_pct = task.ext.pft_step != null || task.ext.pft_step_pct == null ? "" : task.ext.pft_step_pct
    def pft_theta = task.ext.pft_theta != null ? "--theta "  + task.ext.pft_theta : ""
    def pft_sfthres = task.ext.pft_sfthres != null ? "--sfthres "  + task.ext.pft_sfthres : ""
    def pft_sfthres_init = task.ext.pft_sfthres_init != null ? "--sfthres_init "  + task.ext.pft_sfthres_init : ""
    def pft_min_len = task.ext.pft_min_len != null ? "--min_length "  + task.ext.pft_min_len : ""
    def pft_max_len = task.ext.pft_max_len != null ? "--max_length "  + task.ext.pft_max_len : ""
    def pft_particles = task.ext.pft_particles != null ? "--particles "  + task.ext.pft_particles : ""
    def pft_back = task.ext.pft_back != null ? "--back "  + task.ext.pft_back : ""
    def pft_front = task.ext.pft_front != null ? "--forward "  + task.ext.pft_front : ""
    def basis = task.ext.basis ? "--sh_basis "  + task.ext.basis : ""
    def run_qc = task.ext.run_qc ? true : false

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    scil_tracking_pft_maps $wm $gm $csf \
        --include ${prefix}__map_include.nii.gz \
        --exclude ${prefix}__map_exclude.nii.gz \
        --interface ${prefix}__interface.nii.gz -f

    cp $wm tmp_anat_qc.nii.gz

    if [ "${pft_seeding_mask}" == "wm" ]; then
        scil_volume_math lower_threshold $wm $pft_wm_threshold ${prefix}__pft_seeding_mask.nii.gz \
            --data_type uint8 -f
        scil_volume_math union ${prefix}__pft_seeding_mask.nii.gz \
            ${prefix}__interface.nii.gz ${prefix}__pft_seeding_mask.nii.gz \
            --data_type uint8 -f

    elif [ "${pft_seeding_mask}" == "interface" ]; then
        mv ${prefix}__interface.nii.gz ${prefix}__pft_seeding_mask.nii.gz

    elif [ "${pft_seeding_mask}" == "fa" ]; then
        scil_volume_math lower_threshold $fa $pft_fa_threshold \
            ${prefix}__pft_seeding_mask.nii.gz --data_type uint8 -f
    fi

    pft_step_size="$pft_step"
    if [[ -z "$pft_step" ]] && [[ -n "$pft_step_pct" ]]; then
        pixdim=\$(scil_header_print_info $wm --keys pixdim | tr -d '[]' | awk '{for(i=2;i<=4;i++) if(\$i>0 && (\$i<min || min=="")) min=\$i} END {print min}')
        pft_step_size=\$(awk -v pixdim="\$pixdim" -v pct="$pft_step_pct" 'BEGIN {printf "--step %.6f", pixdim * pct / 100}')
    fi
    pft_step_json=\${pft_step_size#--step }

    scil_tracking_pft $fodf ${prefix}__pft_seeding_mask.nii.gz \
        ${prefix}__map_include.nii.gz ${prefix}__map_exclude.nii.gz \
        ${prefix}__pft_tracking.trk \
        $algo $pft_nbr_seeds \
        $pft_rng_seed \$pft_step_size $pft_theta \
        $pft_sfthres $pft_sfthres_init $pft_min_len $pft_max_len \
        $pft_particles $pft_back $pft_front $compress $basis -f

    scil_tractogram_remove_invalid ${prefix}__pft_tracking.trk \
        ${prefix}__pft_tracking.trk \
        --remove_single_point -f

    cat <<-TRACKING_INFO > ${prefix}__pft_tracking_config.json
    {"algorithm": "${pft_algo}",
    "seeding_type": "${pft_seeding}",
    "nb_seed": $pft_nbr_seeds_used,
    "seeding_mask": "${pft_seeding_mask}",
    "random_seed": $task.ext.pft_rng_seed,
    "is_compress": "${compress ? true : false}",
    "compress_value": $task.ext.pft_compress_value,
    "step": \${pft_step_json:-null},
    "theta": $task.ext.pft_theta,
    "sfthres": $task.ext.pft_sfthres,
    "sfthres_init": $task.ext.pft_sfthres_init,
    "min_len": $task.ext.pft_min_len,
    "max_len": $task.ext.pft_max_len,
    "particles": $task.ext.pft_particles,
    "back": $task.ext.pft_back,
    "forward": $task.ext.pft_front,
    "sh_basis": ${task.ext.basis ? '"' + task.ext.basis + '"' : 'null'}}
    TRACKING_INFO

    if $run_qc;
    then
        scil_viz_bundle_screenshot_mosaic tmp_anat_qc.nii.gz ${prefix}__pft_tracking.trk\
            ${prefix}__pft_tracking_mqc.png --opacity_background 1 --light_screenshot
        scil_tractogram_print_info ${prefix}__pft_tracking.trk >> ${prefix}__pft_tracking_stats.json
    fi
    rm -f tmp_anat_qc.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"

    def mask_types = ["wm", "fa", "interface"]
    def pft_seeding_mask = task.ext.pft_seeding_mask_type ?: "wm"
    if ( !(pft_seeding_mask in mask_types) ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding_mask_type must be one of ${mask_types}, got: ${pft_seeding_mask}."
    }
    if ( !fa && pft_seeding_mask == "fa" ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding_mask_type = 'fa' needs the fa input."
    }
    def seeding_types = ["npv", "nt"]
    def pft_seeding = task.ext.pft_seeding ?: "npv"
    if ( !(pft_seeding in seeding_types) ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding must be one of ${seeding_types}, got: ${pft_seeding}."
    }
    if ( task.ext.pft_nbr_seeds == null && pft_seeding == "nt" ) {
        error "[TRACKING_PFTTRACKING] ext.pft_seeding = 'nt' needs ext.pft_nbr_seeds (total number of seeds, e.g. 100000)."
    }
    if ( task.ext.pft_nbr_seeds != null && task.ext.pft_nbr_seeds < 1 ) {
        error "[TRACKING_PFTTRACKING] ext.pft_nbr_seeds must be an integer >= 1, got: ${task.ext.pft_nbr_seeds}."
    }
    def algos = ["det", "prob"]
    def pft_algo = task.ext.pft_algo ?: "prob"
    if ( !(pft_algo in algos) ) {
        error "[TRACKING_PFTTRACKING] ext.pft_algo must be one of ${algos}, got: ${pft_algo}."
    }
    def sh_bases = ["descoteaux07_legacy", "descoteaux07", "tournier07", "tournier07_legacy"]
    if ( task.ext.basis && !(task.ext.basis in sh_bases) ) {
        error "[TRACKING_PFTTRACKING] ext.basis must be one of ${sh_bases}, got: ${task.ext.basis}."
    }
    def positive = [
        pft_step: "mm", pft_step_pct: "% of the smallest voxel dimension", pft_min_len: "mm",
        pft_particles: "number of particles", pft_back: "mm", pft_front: "mm"
    ]
    positive.findAll{ name, unit -> task.ext[name] != null && task.ext[name] <= 0 }.each{ name, unit ->
        error "[TRACKING_PFTTRACKING] ext.${name} must be > 0 (${unit}), got: ${task.ext[name]}."
    }
    // An unset length uses scilpy's default: 10 mm (min), 300 mm (max).
    def pft_min_len_used = task.ext.pft_min_len != null ? task.ext.pft_min_len : 10.0
    def pft_max_len_used = task.ext.pft_max_len != null ? task.ext.pft_max_len : 300.0
    if ( pft_max_len_used < pft_min_len_used ) {
        error "[TRACKING_PFTTRACKING] ext.pft_max_len (${pft_max_len_used}) must be >= ext.pft_min_len (${pft_min_len_used}). An unset length uses scilpy's default (min 10 mm, max 300 mm)."
    }
    if ( task.ext.pft_compress_value != null && task.ext.pft_compress_value < 0 ) {
        error "[TRACKING_PFTTRACKING] ext.pft_compress_value must be >= 0 (mm, 0 disables compression), got: ${task.ext.pft_compress_value}."
    }

    """
    scil_tracking_pft -h
    scil_tracking_pft_maps -h
    scil_volume_math -h
    scil_tractogram_remove_invalid -h
    scil_viz_bundle_screenshot_mosaic -h
    scil_tractogram_print_info -h

    touch ${prefix}__map_include.nii.gz
    touch ${prefix}__map_exclude.nii.gz
    touch ${prefix}__pft_seeding_mask.nii.gz
    touch ${prefix}__pft_tracking.trk
    touch ${prefix}__pft_tracking_config.json
    touch ${prefix}__pft_tracking_mqc.png
    touch ${prefix}__pft_tracking_stats.json

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
