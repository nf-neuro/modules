process TRACTOGRAM_COMMIT {
    tag "$meta.id"
    label 'process_medium'

    conda "${moduleDir}/environment.yml"
    container "scilus/scilpy:2.3.0_cpu"

    input:
    tuple val(meta), path(tractogram), path(dwi), path(bval), path(bvec), path(peaks), path(reference), val(para_diff), val(perp_diff), val(iso_diff)

    output:
    tuple val(meta), path("*.h5"),                emit: h5, optional: true
    tuple val(meta), path("*.trk"),               emit: trk
    tuple val(meta), path("*ecvf_map.nii.gz"),    emit: ecvf_map
    tuple val(meta), path("*icvf_map.nii.gz"),    emit: icvf_map
    tuple val(meta), path("*isovf_map.nii.gz"),   emit: isovf_map
    tuple val(meta), path("*-nrmse_map.nii.gz"),  emit: nrmse_map
    tuple val(meta), path("*-rmse_map.nii.gz"),   emit: rmse_map
    path "versions.yml",                          emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def ext = tractogram.extension

    // COMMIT2 requires HDF5 input and forces ball-and-stick
    def use_commit2 = task.ext.commit2 ? true : false
    def use_ball_stick = task.ext.ball_stick || use_commit2 ? true : false
    if ( use_commit2 && ext != "h5" ) {
        error("[TRACTOGRAM_COMMIT] ext.commit2 requires an HDF5 (.h5) tractogram from scil_tractogram_segment_connections_from_labels (got: '${ext}').")
    }
    if ( use_commit2 && !task.ext.ball_stick ) {
        log.warn("[TRACTOGRAM_COMMIT] ext.commit2 forces the ball-and-stick model; enabling --ball_stick.")
    }
    if ( !(task.ext.commit2_lambda in [null, ""]) && !use_commit2 ) {
        log.warn("[TRACTOGRAM_COMMIT] ext.commit2_lambda is only used with ext.commit2=true; ignoring.")
    }

    def has_peaks = peaks && peaks.toString() != '[]'
    def has_reference = reference && reference.toString() != '[]'
    if ( !use_ball_stick && !has_peaks ) {
        error("[TRACTOGRAM_COMMIT] stick-zeppelin-ball requires peaks; provide peaks or set ext.ball_stick / ext.commit2.")
    }
    if ( ext == "tck" && !has_reference ) {
        error("[TRACTOGRAM_COMMIT] .tck tractograms require a reference image.")
    }

    ["nbr_dir", "nbr_iter"].findAll { !(task.ext[it] in [null, ""]) && task.ext[it] < 1 }.each {
        error("[TRACTOGRAM_COMMIT] ext.${it} must be an integer >= 1, got: ${task.ext[it]}.")
    }
    if ( !(task.ext.tolerance in [null, ""]) && task.ext.tolerance < 0 ) {
        error("[TRACTOGRAM_COMMIT] ext.tolerance must be >= 0, got: ${task.ext.tolerance}.")
    }
    if ( !(task.ext.commit2_lambda in [null, ""]) && task.ext.commit2_lambda < 0 ) {
        error("[TRACTOGRAM_COMMIT] ext.commit2_lambda must be >= 0, got: ${task.ext.commit2_lambda}.")
    }

    def peaks_arg = has_peaks ? "--in_peaks $peaks" : ""
    def reference_arg = has_reference ? "--reference $reference" : ""

    def replace_bad_voxels = !(task.ext.replace_bad_voxels in [null, ""]) ? "--replace_bad_voxels ${task.ext.replace_bad_voxels}" : ""
    def ball_stick = use_ball_stick ? "--ball_stick" : ""
    def commit2 = use_commit2 ? "--commit2" : ""
    def commit2_lambda = use_commit2 && !(task.ext.commit2_lambda in [null, ""]) ? "--lambda_commit_2 ${task.ext.commit2_lambda}" : ""
    def nbr_dir = !(task.ext.nbr_dir in [null, ""]) ? "--nbr_dir ${task.ext.nbr_dir}" : ""
    def nbr_iter = !(task.ext.nbr_iter in [null, ""]) ? "--nbr_iter ${task.ext.nbr_iter}" : ""
    def tolerance = !(task.ext.tolerance in [null, ""]) ? "--tolerance ${task.ext.tolerance}" : ""
    def processes = task.ext.single_thread ? "--processes 1" : "--processes ${task.cpus}"

    def para_val = !(para_diff in [null, [], ""]) ? para_diff : (!(task.ext.para_diff in [null, ""]) ? task.ext.para_diff : null)
    def perp_vals = [perp_diff].flatten().findAll { !(it in [null, ""]) }
    if ( !perp_vals ) perp_vals = [task.ext.perp_diff].flatten().findAll { !(it in [null, ""]) }
    def iso_vals = [iso_diff].flatten().findAll { !(it in [null, ""]) }
    if ( !iso_vals ) iso_vals = [task.ext.iso_diff].flatten().findAll { !(it in [null, ""]) }

    if ( para_val != null && para_val <= 0 ) {
        error("[TRACTOGRAM_COMMIT] para_diff must be > 0, got: ${para_val}.")
    }
    perp_vals.findAll { it <= 0 }.each {
        error("[TRACTOGRAM_COMMIT] perp_diff values must be > 0, got: ${perp_vals}.")
    }
    iso_vals.findAll { it <= 0 }.each {
        error("[TRACTOGRAM_COMMIT] iso_diff values must be > 0, got: ${iso_vals}.")
    }

    // perp_diff is unused with ball-and-stick (including COMMIT2)
    if ( use_ball_stick && perp_vals ) {
        log.warn("[TRACTOGRAM_COMMIT] --perp_diff is unused with ball-and-stick; ignoring provided values.")
        perp_vals = []
    }
    // iso_diff lists are only valid for stick-zeppelin-ball
    if ( use_ball_stick && iso_vals.size() > 1 ) {
        error("[TRACTOGRAM_COMMIT] ball-and-stick accepts a single --iso_diff value, but got ${iso_vals}. Use one value or disable ext.ball_stick / ext.commit2.")
    }

    def para = para_val != null ? "--para_diff ${para_val}" : ""
    def perp = perp_vals ? "--perp_diff ${perp_vals.join(' ')}" : ""
    def iso = iso_vals ? "--iso_diff ${iso_vals.join(' ')}" : ""
    def args_priors = use_ball_stick ? "$para $iso" : "$para $iso $perp"
    def subfolder = use_commit2 ? "commit_2" : "commit_1"

    """
    export DIPY_HOME="./"
    export MPLCONFIGDIR="./"

    scil_tractogram_commit \
        $tractogram \
        $dwi \
        $bval \
        $bvec \
        ${prefix}__outputs/ \
        $reference_arg \
        $peaks_arg \
        $args_priors \
        $replace_bad_voxels \
        $ball_stick \
        $commit2 \
        $commit2_lambda \
        $nbr_dir \
        $nbr_iter \
        $tolerance \
        $processes

    # Get input extension and move/rename output files
    if [ "${ext}" == "h5" ]; then
        mv ${prefix}__outputs/${subfolder}/decompose_commit.h5 ./${prefix}_tract-wholebrain_desc-filtered_tractogram.h5
    fi
    mv ${prefix}__outputs/${subfolder}/essential_tractogram.trk ./${prefix}_tract-wholebrain_desc-filtered_tractogram.trk
    mv ${prefix}__outputs/${subfolder}/compartment_EC.nii.gz ./${prefix}_model-COMMIT_param-ecvf_map.nii.gz
    mv ${prefix}__outputs/${subfolder}/compartment_IC.nii.gz ./${prefix}_model-COMMIT_param-icvf_map.nii.gz
    mv ${prefix}__outputs/${subfolder}/compartment_ISO.nii.gz ./${prefix}_model-COMMIT_param-isovf_map.nii.gz
    mv ${prefix}__outputs/${subfolder}/fit_NRMSE.nii.gz ./${prefix}_model-COMMIT_param-nrmse_map.nii.gz
    mv ${prefix}__outputs/${subfolder}/fit_RMSE.nii.gz ./${prefix}_model-COMMIT_param-rmse_map.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def ext = tractogram.extension

    def use_commit2 = task.ext.commit2 ? true : false
    def use_ball_stick = task.ext.ball_stick || use_commit2 ? true : false
    if ( use_commit2 && ext != "h5" ) {
        error("[TRACTOGRAM_COMMIT] ext.commit2 requires an HDF5 (.h5) tractogram from scil_tractogram_segment_connections_from_labels (got: '${ext}').")
    }
    if ( use_commit2 && !task.ext.ball_stick ) {
        log.warn("[TRACTOGRAM_COMMIT] ext.commit2 forces the ball-and-stick model; enabling --ball_stick.")
    }
    if ( !(task.ext.commit2_lambda in [null, ""]) && !use_commit2 ) {
        log.warn("[TRACTOGRAM_COMMIT] ext.commit2_lambda is only used with ext.commit2=true; ignoring.")
    }

    def has_peaks = peaks && peaks.toString() != '[]'
    def has_reference = reference && reference.toString() != '[]'
    if ( !use_ball_stick && !has_peaks ) {
        error("[TRACTOGRAM_COMMIT] stick-zeppelin-ball requires peaks; provide peaks or set ext.ball_stick / ext.commit2.")
    }
    if ( ext == "tck" && !has_reference ) {
        error("[TRACTOGRAM_COMMIT] .tck tractograms require a reference image.")
    }

    ["nbr_dir", "nbr_iter"].findAll { !(task.ext[it] in [null, ""]) && task.ext[it] < 1 }.each {
        error("[TRACTOGRAM_COMMIT] ext.${it} must be an integer >= 1, got: ${task.ext[it]}.")
    }
    if ( !(task.ext.tolerance in [null, ""]) && task.ext.tolerance < 0 ) {
        error("[TRACTOGRAM_COMMIT] ext.tolerance must be >= 0, got: ${task.ext.tolerance}.")
    }
    if ( !(task.ext.commit2_lambda in [null, ""]) && task.ext.commit2_lambda < 0 ) {
        error("[TRACTOGRAM_COMMIT] ext.commit2_lambda must be >= 0, got: ${task.ext.commit2_lambda}.")
    }

    def para_val = !(para_diff in [null, [], ""]) ? para_diff : (!(task.ext.para_diff in [null, ""]) ? task.ext.para_diff : null)
    def perp_vals = [perp_diff].flatten().findAll { !(it in [null, ""]) }
    if ( !perp_vals ) perp_vals = [task.ext.perp_diff].flatten().findAll { !(it in [null, ""]) }
    def iso_vals = [iso_diff].flatten().findAll { !(it in [null, ""]) }
    if ( !iso_vals ) iso_vals = [task.ext.iso_diff].flatten().findAll { !(it in [null, ""]) }

    if ( para_val != null && para_val <= 0 ) {
        error("[TRACTOGRAM_COMMIT] para_diff must be > 0, got: ${para_val}.")
    }
    perp_vals.findAll { it <= 0 }.each {
        error("[TRACTOGRAM_COMMIT] perp_diff values must be > 0, got: ${perp_vals}.")
    }
    iso_vals.findAll { it <= 0 }.each {
        error("[TRACTOGRAM_COMMIT] iso_diff values must be > 0, got: ${iso_vals}.")
    }

    if ( use_ball_stick && iso_vals.size() > 1 ) {
        error("[TRACTOGRAM_COMMIT] ball-and-stick accepts a single --iso_diff value, but got ${iso_vals}. Use one value or disable ext.ball_stick / ext.commit2.")
    }

    """
    export DIPY_HOME="./"
    export MPLCONFIGDIR="./"

    scil_tractogram_commit --help

    if [ "${ext}" == "h5" ]; then
        touch ${prefix}_tract-wholebrain_desc-filtered_tractogram.h5
    fi
    touch ${prefix}_tract-wholebrain_desc-filtered_tractogram.trk
    touch ${prefix}_model-COMMIT_param-ecvf_map.nii.gz
    touch ${prefix}_model-COMMIT_param-icvf_map.nii.gz
    touch ${prefix}_model-COMMIT_param-isovf_map.nii.gz
    touch ${prefix}_model-COMMIT_param-nrmse_map.nii.gz
    touch ${prefix}_model-COMMIT_param-rmse_map.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
