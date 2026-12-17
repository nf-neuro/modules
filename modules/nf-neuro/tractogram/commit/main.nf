process TRACTOGRAM_COMMIT {
    tag "$meta.id"
    label 'process_medium'

    conda "${moduleDir}/environment.yml"
    container "scilus/scilpy:2.2.2_cpu"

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

    def peaks_arg = peaks ? "--in_peaks $peaks" : ""
    def reference_arg = reference ? "--reference $reference" : ""

    def replace_bad_voxels = task.ext.replace_bad_voxels != null ? "--replace_bad_voxels ${task.ext.replace_bad_voxels}" : ""
    def ball_stick = task.ext.ball_stick ? "--ball_stick" : ""
    def commit2 = task.ext.commit2 ? "--commit2" : ""
    def commit2_lambda = task.ext.commit2_lambda ? "--lambda_commit_2 ${task.ext.commit2_lambda}" : ""
    def nbr_dir = task.ext.nbr_dir ? "--nbr_dir ${task.ext.nbr_dir}" : ""
    def nbr_iter = task.ext.nbr_iter ? "--nbr_iter ${task.ext.nbr_iter}" : ""
    def tolerance = task.ext.tolerance ? "--tolerance ${task.ext.tolerance}" : ""
    def processes = task.ext.single_thread ? "--processes 1" : "--processes ${task.cpus}"

    def para = para_diff ? "--para_diff $para_diff" : task.ext.para_diff ? "--para_diff ${task.ext.para_diff}" : ""
    def perp = perp_diff ? "--perp_diff $perp_diff" : task.ext.perp_diff ? "--perp_diff ${task.ext.perp_diff}" : ""
    def iso = iso_diff ? "--iso_diff $iso_diff" : task.ext.iso_diff ? "--iso_diff ${task.ext.iso_diff}" : ""
    def args_priors = task.ext.ball_stick || task.ext.commit2 ? "$para $iso" : "$para $iso $perp"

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
    ext=\$(basename ${tractogram} | cut -d'.' -f2)
    if [ "\$ext" == "h5" ]; then
        if [ ${commit2} ]; then
            subfolder="commit_2"
        else
            subfolder="commit_1"
        fi
        if [ -f ${prefix}__outputs/\${subfolder}/decompose_commit.h5 ]; then
            mv ${prefix}__outputs/\${subfolder}/decompose_commit.h5 ./${prefix}_tract-wholebrain_desc-filtered_tractogram.h5
        fi
        mv ${prefix}__outputs/\${subfolder}/essential_tractogram.trk ./${prefix}_tract-wholebrain_desc-filtered_tractogram.trk
        mv ${prefix}__outputs/\${subfolder}/compartment_EC.nii.gz ./${prefix}_model-COMMIT_param-ecvf_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/compartment_IC.nii.gz ./${prefix}_model-COMMIT_param-icvf_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/compartment_ISO.nii.gz ./${prefix}_model-COMMIT_param-isovf_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/fit_NRMSE.nii.gz ./${prefix}_model-COMMIT_param-nrmse_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/fit_RMSE.nii.gz ./${prefix}_model-COMMIT_param-rmse_map.nii.gz
    else
        if [ ${commit2} ]; then
            subfolder="commit_2"
        else
            subfolder="commit_1"
        fi
        mv ${prefix}__outputs/\${subfolder}/essential_tractogram.trk ./${prefix}_tract-wholebrain_desc-filtered_tractogram.trk
        mv ${prefix}__outputs/\${subfolder}/compartment_EC.nii.gz ./${prefix}_model-COMMIT_param-ecvf_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/compartment_IC.nii.gz ./${prefix}_model-COMMIT_param-icvf_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/compartment_ISO.nii.gz ./${prefix}_model-COMMIT_param-isovf_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/fit_NRMSE.nii.gz ./${prefix}_model-COMMIT_param-nrmse_map.nii.gz
        mv ${prefix}__outputs/\${subfolder}/fit_RMSE.nii.gz ./${prefix}_model-COMMIT_param-rmse_map.nii.gz
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    """
    export DIPY_HOME="./"
    export MPLCONFIGDIR="./"

    scil_tractogram_commit --help

    ext=\$(basename ${tractogram} | cut -d'.' -f2)
    if [ "\$ext" == "h5" ]; then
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
