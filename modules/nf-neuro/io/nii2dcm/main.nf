process IO_NII2DCM {
    tag "$meta.id"
    label 'process_single'

    container "onsetlab/nii2dcm:0.2.2"

    input:
    tuple val(meta), path(niftis), path(dicom)

    output:
    tuple val(meta), path("DICOM/"), emit: dicom_directory
    path "versions.yml"            , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def nthreads_mrtrix = task.ext.single_thread ? "-nthreads 0" : "-nthreads ${task.cpus}"
    def mrtrix_rng_seed = task.ext.mrtrix_rng_seed != null ? task.ext.mrtrix_rng_seed : 1234
    String nifti_list = niftis.join(" ")

    def study_description = task.ext.study_description ? "--study_description \"${task.ext.study_description}\"" : ""
    def protocol_name = task.ext.protocol_name ? "--protocol_name \"${task.ext.protocol_name}\"" : ""
    def reference_dicom = dicom ? "-r ${dicom}" : ""

    """
    export MRTRIX_RNG_SEED=${mrtrix_rng_seed}

    for n in ${nifti_list};
    do
        mrconvert \${n} \${n} -stride -2,-1,3 -force ${nthreads_mrtrix}
    done
    convert_nii2dcm.py ${nifti_list} DICOM/ -d MR \
        --series_description ${nifti_list} \
        $study_description $protocol_name $reference_dicom

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        mrtrix: \$(mrcalc -version | grep mrcalc | cut -d" " -f3)
        nii2dcm: \$(convert_nii2dcm.py -v)
    END_VERSIONS
    """

    stub:
    """
    convert_nii2dcm.py -h
    mkdir DICOM

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        mrtrix: \$(mrcalc -version | grep mrcalc | cut -d" " -f3)
        nii2dcm: \$(convert_nii2dcm.py -v)
    END_VERSIONS
    """
}
