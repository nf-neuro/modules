process TRACKING_LOCALTRACKING {
    tag "$meta.id"
    label 'process_high_memory'

    container "scilus/scilpy:2.2.2_gpu"

    input:
    tuple val(meta), path(wm), path(fodf), path(fa)

    output:
    tuple val(meta), path("*__local_tracking.trk"), emit: trk
    tuple val(meta), path("*__local_tracking_config.json"), emit: config
    tuple val(meta), path("*__local_seeding_mask.nii.gz"), emit: seedmask
    tuple val(meta), path("*__local_tracking_mask.nii.gz"), emit: trackmask
    tuple val(meta), path("*__local_tracking_mqc.png"), emit: mqc, optional: true
    tuple val(meta), path("*__local_tracking_stats.json"), emit: global_mqc, optional: true
    path "versions.yml"           , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    def mask_types = ["wm", "fa"]
    def local_tracking_mask = task.ext.local_tracking_mask_type ?: "wm"
    def local_seeding_mask = task.ext.local_seeding_mask_type ?: "wm"
    if ( !(local_tracking_mask in mask_types) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_tracking_mask_type must be one of ${mask_types}, got: ${local_tracking_mask}."
    }
    if ( !(local_seeding_mask in mask_types) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_seeding_mask_type must be one of ${mask_types}, got: ${local_seeding_mask}."
    }
    if ( !fa && "fa" in [local_tracking_mask, local_seeding_mask] ) {
        error "[TRACKING_LOCALTRACKING] ext.local_tracking_mask_type or ext.local_seeding_mask_type is 'fa': this needs the fa input."
    }
    def seeding_types = ["npv", "nt"]
    def local_seeding = task.ext.local_seeding ?: "npv"
    if ( !(local_seeding in seeding_types) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_seeding must be one of ${seeding_types}, got: ${local_seeding}."
    }
    if ( task.ext.local_nbr_seeds == null && local_seeding == "nt" ) {
        error "[TRACKING_LOCALTRACKING] ext.local_seeding = 'nt' needs ext.local_nbr_seeds (total number of seeds, e.g. 100000)."
    }
    if ( task.ext.local_nbr_seeds != null && task.ext.local_nbr_seeds < 1 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_nbr_seeds must be an integer >= 1, got: ${task.ext.local_nbr_seeds}."
    }
    def algos = ["det", "prob", "ptt", "eudx"]
    def local_algo = task.ext.local_algo ?: "prob"
    if ( !(local_algo in algos) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_algo must be one of ${algos}, got: ${local_algo}."
    }
    if ( task.ext.enable_gpu && local_algo != "prob" ) {
        error "[TRACKING_LOCALTRACKING] ext.enable_gpu = true only supports ext.local_algo = 'prob', got: ${local_algo}."
    }
    def sh_bases = ["descoteaux07_legacy", "descoteaux07", "tournier07", "tournier07_legacy"]
    if ( task.ext.basis && !(task.ext.basis in sh_bases) ) {
        error "[TRACKING_LOCALTRACKING] ext.basis must be one of ${sh_bases}, got: ${task.ext.basis}."
    }
    if ( task.ext.local_step != null && task.ext.local_step <= 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_step must be > 0 (mm), got: ${task.ext.local_step}."
    }
    if ( task.ext.local_step_pct != null && task.ext.local_step_pct <= 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_step_pct must be > 0 (% of the smallest voxel dimension), got: ${task.ext.local_step_pct}."
    }
    if ( task.ext.local_min_len != null && task.ext.local_min_len < 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_min_len must be >= 0 (mm), got: ${task.ext.local_min_len}."
    }
    // An unset length uses scilpy's default: 10 mm (min), 300 mm (max).
    def local_min_len_used = task.ext.local_min_len != null ? task.ext.local_min_len : 10.0
    def local_max_len_used = task.ext.local_max_len != null ? task.ext.local_max_len : 300.0
    if ( local_max_len_used < local_min_len_used ) {
        error "[TRACKING_LOCALTRACKING] ext.local_max_len (${local_max_len_used}) must be >= ext.local_min_len (${local_min_len_used}). An unset length uses scilpy's default (min 10 mm, max 300 mm)."
    }
    if ( task.ext.local_compress_value != null && task.ext.local_compress_value < 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_compress_value must be >= 0 (mm, 0 disables compression), got: ${task.ext.local_compress_value}."
    }
    if ( task.ext.enable_gpu && task.ext.gpu_batch_size != null && task.ext.gpu_batch_size < 1 ) {
        error "[TRACKING_LOCALTRACKING] ext.gpu_batch_size must be an integer >= 1, got: ${task.ext.gpu_batch_size}."
    }
    // Options that only apply to another mode: warn and drop them.
    if ( task.ext.local_step != null && task.ext.local_step_pct != null ) {
        log.warn "[TRACKING_LOCALTRACKING] ext.local_step and ext.local_step_pct are both set: ext.local_step is used and ext.local_step_pct is ignored."
    }
    if ( !task.ext.enable_gpu && task.ext.gpu_batch_size != null ) {
        log.warn "[TRACKING_LOCALTRACKING] ext.gpu_batch_size is only used with ext.enable_gpu = true: ext.gpu_batch_size is ignored."
    }

    def local_fa_tracking_mask_threshold = task.ext.local_fa_tracking_mask_threshold != null ? task.ext.local_fa_tracking_mask_threshold : 0.1
    def local_fa_seeding_mask_threshold = task.ext.local_fa_seeding_mask_threshold != null ? task.ext.local_fa_seeding_mask_threshold : 0.1
    def local_wm_tracking_mask_threshold = task.ext.local_wm_tracking_mask_threshold != null ? task.ext.local_wm_tracking_mask_threshold : 0.5
    def local_wm_seeding_mask_threshold = task.ext.local_wm_seeding_mask_threshold != null ? task.ext.local_wm_seeding_mask_threshold : 0.5

    def local_step = task.ext.local_step != null ? "--step " + task.ext.local_step : ""
    def local_step_pct = task.ext.local_step != null || task.ext.local_step_pct == null ? "" : task.ext.local_step_pct
    def local_rng_seed = task.ext.local_rng_seed != null ? "--seed " + task.ext.local_rng_seed : ""
    def local_nbr_seeds_used = task.ext.local_nbr_seeds != null ? task.ext.local_nbr_seeds : 1
    def local_nbr_seeds = "--" + local_seeding + " " + local_nbr_seeds_used
    def local_min_len = task.ext.local_min_len != null ? "--min_length " + task.ext.local_min_len : ""
    def local_max_len = task.ext.local_max_len != null ? "--max_length " + task.ext.local_max_len : ""
    def local_theta = task.ext.local_theta != null ? "--theta "  + task.ext.local_theta : ""
    def local_sfthres = task.ext.local_sfthres != null ? "--sfthres "  + task.ext.local_sfthres : ""
    def algo = "--algo " + local_algo
    def compress = task.ext.local_compress_value ? "--compress " + task.ext.local_compress_value : ""
    def basis = task.ext.basis ? "--sh_basis " + task.ext.basis : ""

    def gpu_batch_size = task.ext.gpu_batch_size != null ? "--batch_size " + task.ext.gpu_batch_size : ""
    def enable_gpu = task.ext.enable_gpu ? "--use_gpu $gpu_batch_size" : ""
    def run_qc = task.ext.run_qc ? true : false

    """
    # Set home directory. This is problematic if the container is run
    # with non-root user which does not create a home directory. When
    # running the local tracking using GPU, its trying to write to
    # ~/.cache/ directory, causing the job to fail.
    mkdir -p /tmp
    export HOME=/tmp

    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    local_step_size="$local_step"
    if [[ -z "$local_step" ]] && [[ -n "$local_step_pct" ]]; then
        pixdim=\$(scil_header_print_info $wm --keys pixdim | tr -d '[]' | awk '{for(i=2;i<=4;i++) if(\$i>0 && (\$i<min || min=="")) min=\$i} END {print min}')
        local_step_size=\$(awk -v pixdim="\$pixdim" -v pct="$local_step_pct" 'BEGIN {printf "--step %.6f", pixdim * pct / 100}')
    fi
    local_step_json=\${local_step_size#--step }

    if [ "${local_tracking_mask}" == "wm" ]; then
        scil_volume_math lower_threshold $wm \
            $local_wm_tracking_mask_threshold \
            ${prefix}__local_tracking_mask.nii.gz \
            --data_type uint8 -f
        cp $wm tmp_anat_qc.nii.gz

    elif [ "${local_tracking_mask}" == "fa" ]; then
        scil_volume_math lower_threshold $fa \
            $local_fa_tracking_mask_threshold \
            ${prefix}__local_tracking_mask.nii.gz \
            --data_type uint8 -f
        cp $fa tmp_anat_qc.nii.gz
    fi

    if [ "${local_seeding_mask}" == "wm" ]; then
        scil_volume_math lower_threshold $wm \
            $local_wm_seeding_mask_threshold \
            ${prefix}__local_seeding_mask.nii.gz \
            --data_type uint8 -f

    elif [ "${local_seeding_mask}" == "fa" ]; then
        scil_volume_math lower_threshold $fa \
            $local_fa_seeding_mask_threshold \
            ${prefix}__local_seeding_mask.nii.gz \
            --data_type uint8 -f
    fi

    scil_tracking_local $fodf ${prefix}__local_seeding_mask.nii.gz \
            ${prefix}__local_tracking_mask.nii.gz tmp.trk $enable_gpu\
            $algo $local_nbr_seeds\
            $local_rng_seed \$local_step_size $local_theta\
            $local_sfthres $local_min_len\
            $local_max_len $compress $basis -f

    scil_tractogram_remove_invalid tmp.trk\
            ${prefix}__local_tracking.trk\
            --remove_single_point -f

    cat <<-TRACKING_INFO > ${prefix}__local_tracking_config.json
    {"algorithm": "${local_algo}",
    "fa_tracking_threshold": $local_fa_tracking_mask_threshold,
    "fa_seeding_threshlod": $local_fa_seeding_mask_threshold,
    "seeding_type": "${local_seeding}",
    "tracking_mask": "${local_tracking_mask}",
    "nb_seed": $local_nbr_seeds_used,
    "seeding_mask": "${local_seeding_mask}",
    "random_seed": $task.ext.local_rng_seed,
    "is_compress": "${compress ? true : false}",
    "compress_value": $task.ext.local_compress_value,
    "step": \${local_step_json:-null},
    "theta": $task.ext.local_theta,
    "sfthres": $task.ext.local_sfthres,
    "min_len": $task.ext.local_min_len,
    "max_len": $task.ext.local_max_len,
    "sh_basis": ${task.ext.basis ? '"' + task.ext.basis + '"' : 'null'}}
    TRACKING_INFO

    if $run_qc;
    then
        scil_viz_bundle_screenshot_mosaic tmp_anat_qc.nii.gz ${prefix}__local_tracking.trk\
            ${prefix}__local_tracking_mqc.png --opacity_background 1 --light_screenshot
        scil_tractogram_print_info ${prefix}__local_tracking.trk >> ${prefix}__local_tracking_stats.json
    fi
    rm -f tmp_anat_qc.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"

    def mask_types = ["wm", "fa"]
    def local_tracking_mask = task.ext.local_tracking_mask_type ?: "wm"
    def local_seeding_mask = task.ext.local_seeding_mask_type ?: "wm"
    if ( !(local_tracking_mask in mask_types) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_tracking_mask_type must be one of ${mask_types}, got: ${local_tracking_mask}."
    }
    if ( !(local_seeding_mask in mask_types) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_seeding_mask_type must be one of ${mask_types}, got: ${local_seeding_mask}."
    }
    if ( !fa && "fa" in [local_tracking_mask, local_seeding_mask] ) {
        error "[TRACKING_LOCALTRACKING] ext.local_tracking_mask_type or ext.local_seeding_mask_type is 'fa': this needs the fa input."
    }
    def seeding_types = ["npv", "nt"]
    def local_seeding = task.ext.local_seeding ?: "npv"
    if ( !(local_seeding in seeding_types) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_seeding must be one of ${seeding_types}, got: ${local_seeding}."
    }
    if ( task.ext.local_nbr_seeds == null && local_seeding == "nt" ) {
        error "[TRACKING_LOCALTRACKING] ext.local_seeding = 'nt' needs ext.local_nbr_seeds (total number of seeds, e.g. 100000)."
    }
    if ( task.ext.local_nbr_seeds != null && task.ext.local_nbr_seeds < 1 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_nbr_seeds must be an integer >= 1, got: ${task.ext.local_nbr_seeds}."
    }
    def algos = ["det", "prob", "ptt", "eudx"]
    def local_algo = task.ext.local_algo ?: "prob"
    if ( !(local_algo in algos) ) {
        error "[TRACKING_LOCALTRACKING] ext.local_algo must be one of ${algos}, got: ${local_algo}."
    }
    if ( task.ext.enable_gpu && local_algo != "prob" ) {
        error "[TRACKING_LOCALTRACKING] ext.enable_gpu = true only supports ext.local_algo = 'prob', got: ${local_algo}."
    }
    def sh_bases = ["descoteaux07_legacy", "descoteaux07", "tournier07", "tournier07_legacy"]
    if ( task.ext.basis && !(task.ext.basis in sh_bases) ) {
        error "[TRACKING_LOCALTRACKING] ext.basis must be one of ${sh_bases}, got: ${task.ext.basis}."
    }
    if ( task.ext.local_step != null && task.ext.local_step <= 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_step must be > 0 (mm), got: ${task.ext.local_step}."
    }
    if ( task.ext.local_step_pct != null && task.ext.local_step_pct <= 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_step_pct must be > 0 (% of the smallest voxel dimension), got: ${task.ext.local_step_pct}."
    }
    if ( task.ext.local_min_len != null && task.ext.local_min_len < 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_min_len must be >= 0 (mm), got: ${task.ext.local_min_len}."
    }
    // An unset length uses scilpy's default: 10 mm (min), 300 mm (max).
    def local_min_len_used = task.ext.local_min_len != null ? task.ext.local_min_len : 10.0
    def local_max_len_used = task.ext.local_max_len != null ? task.ext.local_max_len : 300.0
    if ( local_max_len_used < local_min_len_used ) {
        error "[TRACKING_LOCALTRACKING] ext.local_max_len (${local_max_len_used}) must be >= ext.local_min_len (${local_min_len_used}). An unset length uses scilpy's default (min 10 mm, max 300 mm)."
    }
    if ( task.ext.local_compress_value != null && task.ext.local_compress_value < 0 ) {
        error "[TRACKING_LOCALTRACKING] ext.local_compress_value must be >= 0 (mm, 0 disables compression), got: ${task.ext.local_compress_value}."
    }
    if ( task.ext.enable_gpu && task.ext.gpu_batch_size != null && task.ext.gpu_batch_size < 1 ) {
        error "[TRACKING_LOCALTRACKING] ext.gpu_batch_size must be an integer >= 1, got: ${task.ext.gpu_batch_size}."
    }
    """
    scil_tracking_local -h
    scil_tractogram_remove_invalid -h
    scil_volume_math -h
    scil_viz_bundle_screenshot_mosaic -h
    scil_tractogram_print_info -h

    touch ${prefix}__local_tracking.trk
    touch ${prefix}__local_tracking_config.json
    touch ${prefix}__local_seeding_mask.nii.gz
    touch ${prefix}__local_tracking_mask.nii.gz
    touch ${prefix}__local_tracking_mqc.png
    touch ${prefix}__local_tracking_stats.json

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
