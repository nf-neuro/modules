process IMAGE_RESAMPLE {
    tag "$meta.id"
    label 'process_single'
    label 'process_high_memory'

    container "scilus/scilpy:2.2.2_cpu"

    input:
    tuple val(meta), path(image), path(ref) /* optional, input = [] */

    output:
    tuple val(meta), path("*_resampled.nii.gz") , emit: image
    path "versions.yml"                         , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.first_suffix ? "${task.ext.first_suffix}_resampled" : "resampled"
    // scil_volume_resample: --ref, --voxel_size, --volume_size and --iso_min are
    // mutually exclusive and one is required. Pass only one, by precedence.
    def resolution = ""
    if ( ref ) resolution = "--ref $ref"
    else if ( task.ext.voxel_size ) resolution = "--voxel_size " + [task.ext.voxel_size].flatten().join(" ")
    else if ( task.ext.volume_size ) resolution = "--volume_size " + [task.ext.volume_size].flatten().join(" ")
    else if ( task.ext.iso_min ) resolution = "--iso_min"
    else error "[IMAGE_RESAMPLE] Set a target resolution: a reference image input, ext.voxel_size, ext.volume_size or ext.iso_min."
    def interp = task.ext.interp ? "--interp " + task.ext.interp : ""
    def f = task.ext.f ? "-f" : ""
    def enforce_dimensions = task.ext.enforce_dimensions ? "--enforce_dimensions" : ""

    """
    scil_volume_resample $image ${prefix}_${suffix}.nii.gz \
        $resolution \
        $f $enforce_dimensions $interp

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.first_suffix ? "${task.ext.first_suffix}_resampled" : "resampled"
    """
    scil_volume_resample -h

    touch ${prefix}_${suffix}.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
