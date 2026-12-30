process TRACTOGRAM_RESAMPLE {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(tractograms)

    output:
        tuple val(meta), path("*_resampled.trk")       , emit: tractograms
        path "versions.yml"                             , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"

    def nb_points = task.ext.nb_points in [null, ""] ? null : task.ext.nb_points
    if ( nb_points != null && nb_points < 2 ) error "[TRACTOGRAM_RESAMPLE] ext.nb_points must be >= 2 (or null to resample the number of streamlines), got: ${nb_points}."
    def nb_streamlines = !(task.ext.nb_streamlines in [null, ""]) ? task.ext.nb_streamlines : 1000
    def never_upsample = task.ext.never_upsample ? "--never_upsample " : ""
    def seed = task.ext.scilpy_rng_seed != null ? "--seed ${task.ext.scilpy_rng_seed} " : ""
    def point_wise_std = task.ext.point_wise_std ? "--point_wise_std ${task.ext.point_wise_std} " : ""
    def tube_radius = task.ext.tube_radius ? "--tube_radius ${task.ext.tube_radius} " : ""
    def gaussian = task.ext.gaussian ? "--gaussian ${task.ext.gaussian} " : ""
    def compress = task.ext.compress ? "--compress ${task.ext.compress} " : ""
    def keep_invalid = task.ext.keep_invalid ? "--keep_invalid_streamlines " : ""
    def downsample_per_cluster = task.ext.downsample_per_cluster ? "--downsample_per_cluster " : ""
    def qbx_thresholds = [task.ext.qbx_threshold].flatten().findAll { !(it in [null, ""]) }
    def qbx_threshold = qbx_thresholds ? "--qbx_thresholds ${qbx_thresholds.join(' ')} " : ""
    if ( nb_points == null && qbx_threshold && !downsample_per_cluster ) {
        log.warn "[TRACTOGRAM_RESAMPLE] ext.qbx_threshold is ignored because ext.downsample_per_cluster is not set."
        qbx_threshold = ""
    }
    if ( nb_points != null ) {
        def ignored = ['never_upsample', 'point_wise_std', 'tube_radius', 'gaussian', 'compress',
            'keep_invalid', 'downsample_per_cluster', 'qbx_threshold'].findAll{ task.ext[it] }
        if ( ignored ) log.warn "[TRACTOGRAM_RESAMPLE] ext.${ignored.join(', ext.')} ignored because ext.nb_points is set (resampling the number of points per streamline)."
    }

    """
    for tractogram in ${tractograms};
        do
        ext=\${tractogram#*.}

        if ${nb_points != null}; then
            if [[ \$tractogram == *"__"* ]]; then
                pos=\$((\$(echo \$tractogram | grep -b -o __ | cut -d: -f1)+2))
                bname=\${tractogram:\$pos}
                bname=\$(basename \$bname .\${ext})
            else
                bname=\$(basename \$tractogram .\${ext})
            fi

            scil_tractogram_resample_nb_points \$tractogram \
                "${prefix}_\${bname}_resampled.\${ext}" \
                --nb_pts_per_streamline $nb_points -f
        else
            bname=\$(basename \${tractogram} .\${ext})

            scil_tractogram_resample \$tractogram $nb_streamlines \
                "${prefix}_\${bname}_resampled.\${ext}" \
                $never_upsample $seed $point_wise_std $tube_radius \
                $gaussian $compress $keep_invalid \
                $downsample_per_cluster $qbx_threshold
        fi
    done

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def nb_points = task.ext.nb_points in [null, ""] ? null : task.ext.nb_points
    if ( nb_points != null && nb_points < 2 ) error "[TRACTOGRAM_RESAMPLE] ext.nb_points must be >= 2 (or null to resample the number of streamlines), got: ${nb_points}."

    """
    scil_tractogram_resample_nb_points -h
    scil_tractogram_resample -h

    for tractogram in ${tractograms};
        do
        ext=\${tractogram#*.}
        bname=\$(basename \${tractogram} .\${ext})
        if ${nb_points != null} && [[ \$tractogram == *"__"* ]]; then
            pos=\$((\$(echo \$tractogram | grep -b -o __ | cut -d: -f1)+2))
            bname=\${tractogram:\$pos}
            bname=\$(basename \$bname .\${ext})
        fi
        touch "${prefix}_\${bname}_resampled.\${ext}"
    done

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
