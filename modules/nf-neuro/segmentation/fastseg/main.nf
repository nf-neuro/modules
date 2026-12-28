process SEGMENTATION_FASTSEG {
    tag "$meta.id"
    label 'process_single'

    container 'scilus/scilus:2.2.2'

    input:
        tuple val(meta), path(image), path(lesion), val(image_type)

    output:
        tuple val(meta), path("*mask_wm.nii.gz")                , emit: wm_mask
        tuple val(meta), path("*mask_gm.nii.gz")                , emit: gm_mask
        tuple val(meta), path("*mask_csf.nii.gz")               , emit: csf_mask
        tuple val(meta), path("*map_wm.nii.gz")                 , emit: wm_map
        tuple val(meta), path("*map_gm.nii.gz")                 , emit: gm_map
        tuple val(meta), path("*map_csf.nii.gz")                , emit: csf_map
        path "versions.yml"                                     , emit: versions

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def allowed_image_types = ["T1", "T2", "PD"]
    def image_type_str = !(image_type in [null, "", []]) ? image_type.toString() : "T1"
    if ( !(image_type_str in allowed_image_types) ) {
        error "[SEGMENTATION_FASTSEG] Invalid image type '${image_type_str}'. Allowed types are: T1, T2, PD."
    }
    if ( !(task.ext.nb_class in [null, ""]) && !(task.ext.nb_class.toString() in ["2", "3", "4"]) ) {
        error "[SEGMENTATION_FASTSEG] ext.nb_class must be 2, 3 or 4, got: ${task.ext.nb_class}."
    }
    ["nb_iter", "init", "fixed"].each { opt ->
        def v = task.ext."${opt}"
        if ( !(v in [null, ""]) && !(v.toString().isInteger() && (v as int) >= 0) ) {
            error "[SEGMENTATION_FASTSEG] ext.${opt} must be an integer >= 0 (number of iterations), got: ${v}."
        }
    }
    if ( !(task.ext.low_pass in [null, ""]) && !(task.ext.low_pass.toString().isNumber() && (task.ext.low_pass as double) > 0) ) {
        error "[SEGMENTATION_FASTSEG] ext.low_pass must be a number > 0 (FWHM in mm), got: ${task.ext.low_pass}."
    }
    ["fhard", "hyper", "mixel"].each { opt ->
        def v = task.ext."${opt}"
        if ( !(v in [null, ""]) && !(v.toString().isNumber() && (v as double) >= 0) ) {
            error "[SEGMENTATION_FASTSEG] ext.${opt} must be a number >= 0 (smoothness), got: ${v}."
        }
    }
    def image_type_int = allowed_image_types.indexOf(image_type_str) + 1
    def image_type_flag = "-t ${image_type_int}"
    def nb_class_int = !(task.ext.nb_class in [null, ""]) ? task.ext.nb_class.toString().toInteger() : 3
    def nb_class = "-n $nb_class_int"

    // Fast produces segmentation that are indexed from 0 to nb_class - 1.
    // Sorting is by ascending intensity means for T1w and PDw, but descending for T2w.
    // To support all possible configs of nb_class and image type, we need
    // a mapping from the index to GM, WM and CSF.
    def image_type_index = [
        1: [ // For T1 images, depending on the number of classes
            2: [wm: 1, gm: 0, csf: 0], // n=2: WM is 1 and CSF/GM are 0
            3: [wm: 2, gm: 1, csf: 0], // n=3: All separated
            4: [wm: 2, gm: 1, csf: 0], // n=4: Additional class for hyperintense lesions based on FSL docs
        ],
        2: [ // For T2 images
            2: [wm: 1, gm: 1, csf: 0], // n=2: WM and GM are the same class, CSF is 0
            3: [wm: 2, gm: 1, csf: 0], // n=3: All separated
            4: [wm: 2, gm: 1, csf: 0], // n=4: Additional class for dark non-brain matter based on FSL docs
        ],
        3: [ // For PD images
            2: [wm: 0, gm: 1, csf: 1], // n=2: GM and CSF are the same class, WM is 0
            3: [wm: 0, gm: 1, csf: 2], // n=3: All separated
            4: [wm: 1, gm: 2, csf: 3], // n=4: dark non-brain/dura (0), WM (1), GM (2), CSF (3)
        ],
    ]
    def class_idx = image_type_index[image_type_int][nb_class_int]

    def nb_iter = !(task.ext.nb_iter in [null, ""]) ? "-I $task.ext.nb_iter" : ""
    def low_pass = !(task.ext.low_pass in [null, ""]) ? "-l $task.ext.low_pass" : ""
    def fhard = !(task.ext.fhard in [null, ""]) ? "-f $task.ext.fhard" : ""
    def hyper = !(task.ext.hyper in [null, ""]) ? "-H $task.ext.hyper" : ""
    def nobias = task.ext.nobias ? "-N" : ""
    def init = !(task.ext.init in [null, ""]) ? "-W $task.ext.init" : ""
    def mixel = !(task.ext.mixel in [null, ""]) ? "-R $task.ext.mixel" : ""
    def fixed = !(task.ext.fixed in [null, ""]) ? "-O $task.ext.fixed" : ""

    """
    export OMP_NUM_THREADS=${task.ext.single_thread ? 1 : task.cpus}

    fast -g -o ${prefix} \
        $image_type_flag \
        $nb_class \
        $hyper \
        $nb_iter \
        $low_pass \
        $fhard \
        $nobias \
        $init \
        $mixel \
        $fixed \
        $image

    scil_volume_math convert ${prefix}_seg_${class_idx.wm}.nii.gz ${prefix}__mask_wm.nii.gz --data_type uint8
    scil_volume_math convert ${prefix}_seg_${class_idx.gm}.nii.gz ${prefix}__mask_gm.nii.gz --data_type uint8
    scil_volume_math convert ${prefix}_seg_${class_idx.csf}.nii.gz ${prefix}__mask_csf.nii.gz --data_type uint8
    cp ${prefix}_pve_${class_idx.wm}.nii.gz ${prefix}__map_wm.nii.gz
    cp ${prefix}_pve_${class_idx.gm}.nii.gz ${prefix}__map_gm.nii.gz
    cp ${prefix}_pve_${class_idx.csf}.nii.gz ${prefix}__map_csf.nii.gz

    if [[ -f "$lesion" ]];
    then
        scil_volume_math union ${prefix}__mask_wm.nii.gz $lesion ${prefix}__mask_wm.nii.gz --data_type uint8 -f
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
        fsl: \$(flirt -version 2>&1 | sed -E 's/.*version ([0-9.]+).*/\\1/')
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def allowed_image_types = ["T1", "T2", "PD"]
    def image_type_str = !(image_type in [null, "", []]) ? image_type.toString() : "T1"
    if ( !(image_type_str in allowed_image_types) ) {
        error "[SEGMENTATION_FASTSEG] Invalid image type '${image_type_str}'. Allowed types are: T1, T2, PD."
    }
    if ( !(task.ext.nb_class in [null, ""]) && !(task.ext.nb_class.toString() in ["2", "3", "4"]) ) {
        error "[SEGMENTATION_FASTSEG] ext.nb_class must be 2, 3 or 4, got: ${task.ext.nb_class}."
    }
    ["nb_iter", "init", "fixed"].each { opt ->
        def v = task.ext."${opt}"
        if ( !(v in [null, ""]) && !(v.toString().isInteger() && (v as int) >= 0) ) {
            error "[SEGMENTATION_FASTSEG] ext.${opt} must be an integer >= 0 (number of iterations), got: ${v}."
        }
    }
    if ( !(task.ext.low_pass in [null, ""]) && !(task.ext.low_pass.toString().isNumber() && (task.ext.low_pass as double) > 0) ) {
        error "[SEGMENTATION_FASTSEG] ext.low_pass must be a number > 0 (FWHM in mm), got: ${task.ext.low_pass}."
    }
    ["fhard", "hyper", "mixel"].each { opt ->
        def v = task.ext."${opt}"
        if ( !(v in [null, ""]) && !(v.toString().isNumber() && (v as double) >= 0) ) {
            error "[SEGMENTATION_FASTSEG] ext.${opt} must be a number >= 0 (smoothness), got: ${v}."
        }
    }

    """
    set +e
    function handle_code () {
    local code=\$?
    ignore=( 1 )
    [[ " \${ignore[@]} " =~ " \$code " ]] || exit \$code
    }
    trap 'handle_code' ERR

    fast -h
    scil_volume_math -h

    touch ${prefix}__mask_wm.nii.gz
    touch ${prefix}__mask_gm.nii.gz
    touch ${prefix}__mask_csf.nii.gz
    touch ${prefix}__map_wm.nii.gz
    touch ${prefix}__map_gm.nii.gz
    touch ${prefix}__map_csf.nii.gz

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        scilpy: \$(uv pip -q -n list | grep scilpy | tr -s ' ' | cut -d' ' -f2)
        fsl: \$(flirt -version 2>&1 | sed -E 's/.*version ([0-9.]+).*/\\1/')
    END_VERSIONS
    """
}
