process TRACTOGRAM_MATH {
    tag "$meta.id"
    label 'process_single'

    conda "${moduleDir}/environment.yml"
    container "scilus/scilpy:2.2.2_cpu"

    input:
        tuple val(meta), path(trks), path(reference)

    output:
        // includeInputs: the output can have the name of an input (removed below).
        tuple val(meta), path("*.trk", includeInputs: true)   , emit: trk
        tuple val(meta), path("*_indices.json"), optional: true, emit: indices
        path "versions.yml"                                     , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def operations = ['difference', 'intersection', 'union', 'concatenate', 'lazy_concatenate']
    if ( !task.ext.operation ) error "[TRACTOGRAM_MATH] Set ext.operation (one of ${operations}): it has no default."
    if ( !(task.ext.operation in operations) ) error "[TRACTOGRAM_MATH] ext.operation must be one of ${operations}, got: ${task.ext.operation}."

    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.suffix ?: task.ext.operation
    def precision = !(task.ext.precision in [null, ""]) ? "--precision ${task.ext.precision}" : ""
    def robust = task.ext.robust ? "--robust" : ""
    def no_metadata = task.ext.no_metadata ? "--no_metadata" : ""
    def fake_metadata = task.ext.fake_metadata ? "--fake_metadata" : ""
    def save_indices = task.ext.save_indices ? "--save_indices ${prefix}__${suffix}_indices.json" : ""
    if ( save_indices && task.ext.operation == 'lazy_concatenate' ) {
        log.warn "[TRACTOGRAM_MATH] ext.save_indices is ignored with lazy_concatenate (scilpy does not save indices for it)."
        save_indices = ""
    }
    def save_empty = task.ext.save_empty ? "--save_empty" : ""
    def no_bbox_check = task.ext.no_bbox_check ? "--no_bbox_check" : ""
    reference = reference ? "--reference ${reference}" : ""

    """
    # The output name can be an input's name (e.g. ${prefix}__${suffix}.trk):
    # write to a temporary file, then remove the staged input links (never
    # their targets, the upstream tasks' files) before renaming.
    scil_tractogram_math $task.ext.operation $trks \
        .tmp_math.trk \
        $precision \
        $robust \
        $no_metadata \
        $fake_metadata \
        $save_indices \
        $save_empty \
        $no_bbox_check \
        $reference \
        -v -f

    rm -f $trks
    if [[ ! -f .tmp_math.trk ]]; then
        echo "ERROR: the result of ${task.ext.operation} is empty and was not saved; set ext.save_empty = true to keep an empty ${prefix}__${suffix}.trk." >&2
        exit 1
    fi
    mv .tmp_math.trk ${prefix}__${suffix}.trk

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """

    stub:
    def operations = ['difference', 'intersection', 'union', 'concatenate', 'lazy_concatenate']
    if ( !task.ext.operation ) error "[TRACTOGRAM_MATH] Set ext.operation (one of ${operations}): it has no default."
    if ( !(task.ext.operation in operations) ) error "[TRACTOGRAM_MATH] ext.operation must be one of ${operations}, got: ${task.ext.operation}."

    def prefix = task.ext.prefix ?: "${meta.id}"
    def suffix = task.ext.suffix ?: task.ext.operation
    if ( task.ext.save_indices && task.ext.operation == 'lazy_concatenate' ) {
        log.warn "[TRACTOGRAM_MATH] ext.save_indices is ignored with lazy_concatenate (scilpy does not save indices for it)."
    }
    def save_indices = task.ext.save_indices && task.ext.operation != 'lazy_concatenate' ? "touch ${prefix}__${suffix}_indices.json" : ""
    """
    rm -f $trks
    touch ${prefix}__${suffix}.trk
    $save_indices

    scil_tractogram_math -h

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
    END_VERSIONS
    """
}
