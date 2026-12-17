process TRACTOGRAM_REMOVEINVALID {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(tractogram)

    output:
        // includeInputs: an output can have the name of an input (removed below).
        tuple val(meta), path("*.{trk,tck}", includeInputs: true), emit: tractograms
        path "versions.yml"                 , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.suffix ? "_${task.ext.suffix}" : ""

    def cut_invalid = task.ext.cut_invalid ? "--cut_invalid" : ""
    def remove_single_point = task.ext.remove_single_point ? "--remove_single_point" : ""
    def remove_overlapping_points = task.ext.remove_overlapping_points ? "--remove_overlapping_points" : ""
    def threshold = !(task.ext.threshold in [null, ""]) ? "--threshold ${task.ext.threshold}" : ""
    def no_empty = task.ext.no_empty ? "--no_empty" : ""
    def min_streamline_count = !(task.ext.min_streamline_count in [null, ""]) ? task.ext.min_streamline_count : 3

    """
    for tractogram in ${tractogram};
        do \
        ext=\${tractogram#*.}
        if [[ \$tractogram == *"__"* ]]; then
            pos=\$((\$(echo \$tractogram | grep -b -o __ | cut -d: -f1)+2))
            bname=\${tractogram:\$pos}
            bname=\$(basename \${bname} .\${ext})
        else
            bname=\$(basename \${tractogram} .\${ext} | sed 's/${prefix}_\\+//')
        fi

        # The output name can be the input's name (e.g. ${prefix}__AF_L.trk):
        # write to a temporary file, then remove the staged input link (never
        # its target, the upstream task's file) before renaming.
        tmp_out=.tmp_removeinvalid.\${ext}
        scil_tractogram_remove_invalid \$tractogram \$tmp_out\
                        $cut_invalid\
                        $remove_single_point\
                        $remove_overlapping_points\
                        $threshold\
                        $no_empty -f
        rm -f \$tractogram

        if [[ ! -f \$tmp_out ]]; then
            echo "Warning: ${prefix}__\${bname}${suffix}.\${ext} is empty and was not saved (ext.no_empty)."
            continue
        fi
        mv \$tmp_out ${prefix}__\${bname}${suffix}.\${ext}

        nb_streamlines=\$(scil_tractogram_count_streamlines ${prefix}__\${bname}${suffix}.\${ext} --print_count_alone)

        if [[ \$nb_streamlines -lt $min_streamline_count ]]; then
            echo "Warning: ${prefix}__\${bname}${suffix}.\${ext} contains only \$nb_streamlines streamlines, which is less than the minimum required ($min_streamline_count). Deleting the file."
            rm ${prefix}__\${bname}${suffix}.\${ext}
        fi
    done

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.suffix ? "_${task.ext.suffix}" : ""

    """
    scil_tractogram_remove_invalid -h

    for tractogram in ${tractogram};
        do \
        ext=\${tractogram#*.}
        if [[ \$tractogram == *"__"* ]]; then
            pos=\$((\$(echo \$tractogram | grep -b -o __ | cut -d: -f1)+2))
            bname=\${tractogram:\$pos}
            bname=\$(basename \${bname} .\${ext})
        else
            bname=\$(basename \${tractogram} .\${ext} | sed 's/${prefix}_\\+//')
        fi

        rm -f \$tractogram
        touch ${prefix}__\${bname}${suffix}.\${ext}
    done

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
