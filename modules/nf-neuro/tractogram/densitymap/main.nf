process TRACTOGRAM_DENSITYMAP {
    tag "$meta.id"
    label 'process_single'

    container "scilus/scilpy:2.2.2_cpu"

    input:
    tuple val(meta), path(tractogram)

    output:
    tuple val(meta), path("*__*.nii.gz"), emit: density_map
    path "versions.yml"                 , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def binary = ""
    if ( task.ext.binary ) {
        binary = !(task.ext.binary_fixed_value in [null, ""]) ? "--binary ${task.ext.binary_fixed_value}" : "--binary"
    }
    else if ( !(task.ext.binary_fixed_value in [null, ""]) ) {
        log.warn "[TRACTOGRAM_DENSITYMAP] ext.binary_fixed_value is ignored because ext.binary is not set."
    }
    def endpoints_only = task.ext.endpoints_only ? "--endpoints_only" : ""

    """
    bname=\$(basename ${tractogram} .trk)
    scil_tractogram_compute_density_map $tractogram ${prefix}__\${bname}.nii.gz ${binary} ${endpoints_only}

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"

    """
    scil_tractogram_compute_density_map -h

    touch ${prefix}__AF_L.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
