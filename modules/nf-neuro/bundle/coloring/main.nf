process BUNDLE_COLORING {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(bundles)

    output:
        tuple val(meta), path("*_colored.trk")      , emit: bundles
        path "versions.yml"                         , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    if (!(task.ext.colors instanceof Map) || !task.ext.colors) {
        error("[BUNDLE_COLORING] ext.colors must be a map of bundle names to colors, e.g. ext.colors = [\"bundle_0\":\"0xd9bd09\"] (got: '${task.ext.colors}').")
    }
    def json_str = groovy.json.JsonOutput.toJson(task.ext.colors)
    String bundles_list = bundles.join(", ").replace(',', '')

    """
    echo '$json_str' >> colors.json
    scil_tractogram_assign_uniform_color --dict_colors colors.json \
        --out_suffix "_colored" $bundles_list

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    String bundles_list = bundles.join(", ").replace(',', '')
    """
    for bundle in $bundles_list; do
        ext=\${bundle##*.}
        bname=\$(basename \$bundle .\${ext})
        touch \${bname}_colored.\${ext}
    done

    scil_tractogram_assign_uniform_color -h

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
