process IO_NII2DCM {
    tag "$meta.id"
    label 'process_single'

    container "onsetlab/nii2dcm:0.2.4"

    input:
    tuple val(meta), path(niftis), path(dicom)

    output:
    tuple val(meta), path("DICOM/"), emit: dicom_directory
    path "versions.yml"            , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def nthreads_mrtrix = task.ext.single_thread ? "-nthreads 0" : "-nthreads ${task.cpus}"
    // Single-quote values for bash: no $, ` or " expansion, spaces kept.
    def shell_quote = { value -> "'" + value.toString().replace("'", "'\\''") + "'" }
    String nifti_list = (niftis instanceof List ? niftis : [niftis]).collect { shell_quote(it) }.join(" ")

    def study_description = task.ext.study_description ? "--study_description ${shell_quote(task.ext.study_description)}" : ""
    def protocol_name = task.ext.protocol_name ? "--protocol_name ${shell_quote(task.ext.protocol_name)}" : ""
    // nii2dcm -r takes a single reference DICOM file.
    def dicom_files = dicom instanceof List ? dicom : (dicom ? [dicom] : [])
    if ( dicom_files.size() > 1 ) {
        error "[IO_NII2DCM] The dicom input takes a single reference DICOM file, got ${dicom_files.size()}: ${dicom_files.collect { it.name }.join(", ")}."
    }
    if ( dicom_files && dicom_files[0].isDirectory() ) {
        error "[IO_NII2DCM] The dicom input takes a single reference DICOM file, got a directory: ${dicom_files[0].name}. Pass one file from it (e.g. ${dicom_files[0].name}/<file>.dcm)."
    }
    def reference_dicom = dicom ? "-r ${shell_quote(dicom)}" : ""

    """
    ${task.ext.mrtrix_rng_seed != null ? "export MRTRIX_RNG_SEED=${task.ext.mrtrix_rng_seed}" : ""}

    for n in ${nifti_list};
    do
        mrconvert "\${n}" "\${n}" -stride -2,-1,3 -force ${nthreads_mrtrix}
    done
    convert_nii2dcm.py ${nifti_list} DICOM/ -d MR \
        --series_description ${nifti_list} \
        $study_description $protocol_name $reference_dicom

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        mrtrix: \$(mrconvert -version | grep mrconvert | cut -d" " -f3)
        nii2dcm: \$(convert_nii2dcm.py -v)
    END_VERSIONS
    """

    stub:
    // nii2dcm -r takes a single reference DICOM file.
    def dicom_files = dicom instanceof List ? dicom : (dicom ? [dicom] : [])
    if ( dicom_files.size() > 1 ) {
        error "[IO_NII2DCM] The dicom input takes a single reference DICOM file, got ${dicom_files.size()}: ${dicom_files.collect { it.name }.join(", ")}."
    }
    if ( dicom_files && dicom_files[0].isDirectory() ) {
        error "[IO_NII2DCM] The dicom input takes a single reference DICOM file, got a directory: ${dicom_files[0].name}. Pass one file from it (e.g. ${dicom_files[0].name}/<file>.dcm)."
    }
    """
    convert_nii2dcm.py -h
    mkdir DICOM

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        mrtrix: \$(mrconvert -version | grep mrconvert | cut -d" " -f3)
        nii2dcm: \$(convert_nii2dcm.py -v)
    END_VERSIONS
    """
}
