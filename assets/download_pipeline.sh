#!/usr/bin/env bash

# Script to pre-download Nextflow pipeline and Apptainer/Singularity containers
# for offline execution

set -euo pipefail

# Cleanup function
cleanup() {
    rm -f "${INSPECT_JSON:-}" "${CONTAINER_LIST:-}" 2>/dev/null || true
    # Only remove the temporary folder where nextflow was run (never the user's current folder)
    if [ -n "${NXF_RUN_DIR:-}" ] && [ -d "$NXF_RUN_DIR" ]; then
        rm -rf "$NXF_RUN_DIR" 2>/dev/null || true
    fi
}

# Set trap to cleanup on exit
trap cleanup EXIT

# Default values
REVISION="main"
PARALLEL_DOWNLOADS=4
CONTAINER_DIR="./containers"
CACHE_DIR="./singularity_cache"
TEMPLATEFLOW_DIR="./templateflow"
TEMPLATEFLOW_TEMPLATES=""
FORCE=0
PIPELINE=""

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Help message
usage() {
    cat << EOF
Usage: $(basename "$0") -p PIPELINE [OPTIONS]

Pre-download Nextflow pipeline and Apptainer/Singularity containers for offline use.

In order to download the containers, this script requires:
    - nextflow
    - apptainer or singularity
    - jq

Required arguments:
    -p PIPELINE         Pipeline name (e.g., scilus/sf-pediatric or nf-core/rnaseq)

Optional arguments:
    -r REVISION         Pipeline revision/version (default: main)
    -d DOWNLOADS        Number of parallel container downloads (default: 4)
    -o OUTPUT_DIR       Container output directory (default: ./containers)
    -c CACHE_DIR        Singularity/Apptainer cache directory (default: ./singularity_cache)
    -t TEMPLATEFLOW_DIR TemplateFlow home directory where all templates are downloaded
                        if the pipeline uses the templateflow container (default: ./templateflow)
    -T TEMPLATES        Comma-separated list of TemplateFlow templates to download
                        (e.g., MNI152NLin2009cAsym,MNI152NLin6Asym). Default: all templates
                        Note: TemplateFlow also creates a tpl-<name> folder holding only empty
                        placeholder files for every other template. Run the pipeline only with
                        the templates downloaded here.
    -f                  Force a fresh download of the pipeline (its local copy is deleted
                        with 'nextflow drop -f', including local changes), and re-download
                        containers already present in OUTPUT_DIR and TemplateFlow templates
                        already present in TEMPLATEFLOW_DIR
                        (default: update the pipeline, skip existing containers, ask for
                        each existing template)
    -h                  Show this help message

Example:
    $(basename "$0") -p scilus/sf-pediatric -r 0.2.1 -d 4 -o /path/to/containers -c /path/to/cache

EOF
    exit "${1:-1}"
}

# Parse command line arguments
while getopts "p:r:d:o:c:t:T:fh" opt; do
    case $opt in
        p) PIPELINE="$OPTARG" ;;
        r) REVISION="$OPTARG" ;;
        d) PARALLEL_DOWNLOADS="$OPTARG" ;;
        o) CONTAINER_DIR="$OPTARG" ;;
        c) CACHE_DIR="$OPTARG" ;;
        t) TEMPLATEFLOW_DIR="$OPTARG" ;;
        T) TEMPLATEFLOW_TEMPLATES="$OPTARG" ;;
        f) FORCE=1 ;;
        h) usage 0 ;;
        *) usage 1 ;;
    esac
done

# Check required arguments
if [ -z "$PIPELINE" ]; then
    echo -e "${RED}Error: Pipeline name is required${NC}"
    usage 1
fi

# Validate parallel downloads is a number
if ! [[ "$PARALLEL_DOWNLOADS" =~ ^[1-9][0-9]*$ ]]; then
    echo -e "${RED}Error: Number of parallel downloads must be a positive integer${NC}"
    exit 1
fi

# Validate required tools
echo -e "${YELLOW}Validating required tools...${NC}"

if ! command -v nextflow &> /dev/null; then
    echo -e "${RED}Error: nextflow is not installed or not in PATH${NC}"
    echo "Please install Nextflow: https://www.nextflow.io/docs/latest/getstarted.html"
    exit 1
fi

if ! command -v apptainer &> /dev/null && ! command -v singularity &> /dev/null; then
    echo -e "${RED}Error: Neither apptainer nor singularity is installed or in PATH${NC}"
    echo "Please install Apptainer: https://apptainer.org/docs/user/main/quick_start.html"
    exit 1
fi

if ! command -v jq &> /dev/null; then
    echo -e "${RED}Error: jq is not installed or not in PATH${NC}"
    echo "Please install jq: https://stedolan.github.io/jq/download/"
    exit 1
fi

echo -e "${GREEN}✓ All required tools are available${NC}"
echo ""

echo -e "${GREEN}=== Nextflow Pipeline Offline Downloader ===${NC}"
echo "Pipeline: $PIPELINE"
echo "Revision: $REVISION"
echo "Parallel downloads: $PARALLEL_DOWNLOADS"
echo "Container directory: $CONTAINER_DIR"
echo "Cache directory: $CACHE_DIR"
echo "TemplateFlow directory: $TEMPLATEFLOW_DIR"
if [ -n "$TEMPLATEFLOW_TEMPLATES" ]; then
    echo "TemplateFlow templates to download: $TEMPLATEFLOW_TEMPLATES"
else
    echo "TemplateFlow templates to download: all"
fi
if [ "$FORCE" -eq 1 ]; then
    echo "Force re-download: Yes"
else
    echo "Force re-download: No"
fi
echo ""

# Create container and cache directories
mkdir -p "$CONTAINER_DIR"
mkdir -p "$CACHE_DIR"
CONTAINER_DIR=$(realpath "$CONTAINER_DIR")
CACHE_DIR=$(realpath "$CACHE_DIR")

# Set Apptainer/Singularity cache directory
export APPTAINER_CACHEDIR="$CACHE_DIR"
export SINGULARITY_CACHEDIR="$CACHE_DIR"

# Run nextflow commands in a temporary folder, so their files (.nextflow/, .nextflow.log,
# work/, ...) do not end up in, or get cleaned from, the current folder
NXF_RUN_DIR=$(mktemp -d)

# Step 1: Pull the Nextflow pipeline
echo -e "${YELLOW}Step 1: Pulling Nextflow pipeline...${NC}"
if [ "$FORCE" -eq 1 ]; then
    # nextflow pull has no force option: delete the local copy to get a fresh clone
    # (also fixes moved tags, local changes and old-layout copies)
    echo "Deleting the local copy of $PIPELINE (forced)..."
    (cd "$NXF_RUN_DIR" && nextflow drop -f "$PIPELINE") > /dev/null 2>&1 || true
fi
if (cd "$NXF_RUN_DIR" && nextflow pull "$PIPELINE" -r "$REVISION"); then
    echo -e "${GREEN}✓ Pipeline pulled successfully${NC}"
else
    echo -e "${RED}✗ Failed to pull pipeline${NC}"
    exit 1
fi
echo ""

# Step 2: Inspect pipeline and extract container information
echo -e "${YELLOW}Step 2: Inspecting pipeline for container requirements...${NC}"
INSPECT_JSON=$(mktemp)
if (cd "$NXF_RUN_DIR" && nextflow inspect "$PIPELINE" -r "$REVISION" -format json) > "$INSPECT_JSON"; then
    echo -e "${GREEN}✓ Pipeline inspection complete${NC}"
else
    echo -e "${RED}✗ Failed to inspect pipeline${NC}"
    rm -f "$INSPECT_JSON"
    exit 1
fi

# Extract unique container URLs
CONTAINERS=$(jq -r '.processes[].container' "$INSPECT_JSON" 2>/dev/null | sort -u | grep -v "^null$" || true)
CONTAINER_COUNT=$(echo "$CONTAINERS" | grep -v "^$" | wc -l)

if [ "$CONTAINER_COUNT" -eq 0 ]; then
    echo -e "${YELLOW}⚠ No containers found in pipeline${NC}"
    rm -f "$INSPECT_JSON"
    exit 0
fi

echo -e "${GREEN}✓ Found $CONTAINER_COUNT unique container(s)${NC}"
echo ""

# Step 3: Download containers
echo -e "${YELLOW}Step 3: Downloading Apptainer/Singularity containers...${NC}"
echo "This may take a while depending on container sizes..."
echo ""

# Function to compute the local image path of a container URL
container_image_path() {
    local container_url="$1"
    local container_dir="$2"

    # Extract a safe filename from the container URL with docker.io- prefix
    # Remove docker:// prefix if present
    local clean_url=$(echo "$container_url" | sed 's|^docker://||g')

    # Add docker.io/ prefix if not already present (for docker hub images)
    if [[ ! "$clean_url" =~ ^[^/]+\.[^/]+/ ]]; then
        # No domain in URL, assume docker.io
        clean_url="docker.io/$clean_url"
    fi

    # Convert to filename: replace / with - and : with -
    local container_name=$(echo "$clean_url" | sed 's|/|-|g' | sed 's|:|-|g')
    echo "$container_dir/${container_name}.img"
}

# Function to download a single container
download_container() {
    local container_url="$1"
    local container_dir="$2"
    local index="$3"
    local total="$4"

    # Convert Docker URL to appropriate format for Apptainer
    local apptainer_url="$container_url"

    local output_file=$(container_image_path "$container_url" "$container_dir")
    local container_name=$(basename "$output_file" .img)

    # Check if container already exists (re-download it if forced with -f)
    local pull_args=(--disable-cache)
    if [ -f "$output_file" ]; then
        if [ "${FORCE:-0}" -eq 1 ]; then
            echo "[$index/$total] Re-downloading (forced): $container_url"
            pull_args+=(--force)
        else
            echo "[$index/$total] ✓ Already exists: $container_name"
            return 0
        fi
    else
        echo "[$index/$total] Downloading: $container_url"
    fi

    # Download with apptainer/singularity
    local cmd="apptainer"
    if ! command -v apptainer &> /dev/null; then
        if command -v singularity &> /dev/null; then
            cmd="singularity"
        else
            echo "[$index/$total] ✗ Error: Neither apptainer nor singularity found"
            return 1
        fi
    fi

    # Use docker:// prefix if not already present
    if [[ ! "$apptainer_url" =~ ^docker:// ]] && [[ ! "$apptainer_url" =~ ^oras:// ]] && [[ ! "$apptainer_url" =~ ^shub:// ]]; then
        apptainer_url="docker://$apptainer_url"
    fi

    # Capture output for error reporting only
    local error_log=$(mktemp)
    if $cmd pull "${pull_args[@]}" "$output_file" "$apptainer_url" > "$error_log" 2>&1; then
        echo "[$index/$total] ✓ Downloaded: $container_name"
        rm -f "$error_log"
        return 0
    else
        echo "[$index/$total] ✗ Failed: $container_name"
        # Show error details only on failure
        cat "$error_log" >&2
        rm -f "$error_log"
        return 1
    fi
}

# Create a temporary file with container list
CONTAINER_LIST=$(mktemp)
echo "$CONTAINERS" > "$CONTAINER_LIST"

# Download containers in parallel if -d > 1
TOTAL_CONTAINERS=$(cat "$CONTAINER_LIST" | grep -v "^$" | wc -l)
CONTAINER_FAILED=0
TEMPLATEFLOW_FAILED=0

echo "Processing $TOTAL_CONTAINERS container(s) with $PARALLEL_DOWNLOADS parallel download(s)..."
echo ""

# Export function and variables for xargs
export -f container_image_path
export -f download_container
export CONTAINER_DIR
export TOTAL_CONTAINERS
export FORCE

# Number the containers and download in parallel using xargs
cat "$CONTAINER_LIST" | grep -v "^$" | nl -w1 -s' ' | \
    xargs -P "$PARALLEL_DOWNLOADS" -L 1 bash -c 'download_container "$2" "$CONTAINER_DIR" "$1" "$TOTAL_CONTAINERS"' _ || CONTAINER_FAILED=1

# Step 4: If the templateflow container was downloaded, use it to fetch templates
# (all of them, or only those given with -T)
TEMPLATEFLOW_CONTAINER=$(echo "$CONTAINERS" | grep -i "templateflow" | head -n 1 || true)
TEMPLATEFLOW_IMAGE=""
if [ -n "$TEMPLATEFLOW_CONTAINER" ]; then
    TEMPLATEFLOW_IMAGE=$(container_image_path "$TEMPLATEFLOW_CONTAINER" "$CONTAINER_DIR")
fi

if [ -n "$TEMPLATEFLOW_IMAGE" ] && [ -f "$TEMPLATEFLOW_IMAGE" ]; then
    echo ""
    if [ -n "$TEMPLATEFLOW_TEMPLATES" ]; then
        echo -e "${YELLOW}Step 4: Downloading TemplateFlow templates: $TEMPLATEFLOW_TEMPLATES${NC}"
    else
        echo -e "${YELLOW}Step 4: Downloading all TemplateFlow templates...${NC}"
        echo "This may take a long time and requires a lot of disk space (use -T to select templates)..."
    fi
    mkdir -p "$TEMPLATEFLOW_DIR"
    TEMPLATEFLOW_DIR=$(realpath "$TEMPLATEFLOW_DIR")
    echo "TemplateFlow home: $TEMPLATEFLOW_DIR"
    echo ""

    # Remove partial downloads (*.part) left by an interrupted run (killed, timeout,
    # out of memory): templateflow lists them as template files, so a template would
    # look incomplete and the script would request the .part file itself from S3 (404).
    find "$TEMPLATEFLOW_DIR" -type f -name '*.part' -delete

    CMD="apptainer"
    command -v apptainer &> /dev/null || CMD="singularity"

    # Run a python script (read from stdin) inside the templateflow container.
    # $1: comma-separated list of templates (TEMPLATEFLOW_TEMPLATES)
    # $2: comma-separated list of templates to re-download (TEMPLATEFLOW_REDOWNLOAD)
    # TEMPLATEFLOW_HOME must be set before templateflow is imported.
    # TLS certificates: the host environment is passed to the container, and on some
    # systems (e.g. HPC clusters) variables like REQUESTS_CA_BUNDLE point to a host
    # file missing from the container, which makes every HTTPS download fail. Mount
    # such files/folders at the same path in the container (keeping the host's
    # certificates, e.g. for a proxy), or clear the variable if the host path is missing.
    TF_BIND_ARGS=(--bind "$TEMPLATEFLOW_DIR")
    TF_CERT_BOUND=" "
    for cert_var in REQUESTS_CA_BUNDLE CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR; do
        cert_path="${!cert_var:-}"
        [ -n "$cert_path" ] || continue
        if [ -e "$cert_path" ]; then
            case "$TF_CERT_BOUND" in
                *" $cert_path "*) ;;
                *)
                    TF_BIND_ARGS+=(--bind "$cert_path:$cert_path:ro")
                    TF_CERT_BOUND="$TF_CERT_BOUND$cert_path "
                    ;;
            esac
        else
            echo -e "${YELLOW}⚠ $cert_var points to a missing path ($cert_path): ignored in the container${NC}"
            unset "$cert_var" "APPTAINERENV_$cert_var" "SINGULARITYENV_$cert_var"
        fi
    done

    templateflow_python() {
        APPTAINERENV_TEMPLATEFLOW_HOME="$TEMPLATEFLOW_DIR" \
        SINGULARITYENV_TEMPLATEFLOW_HOME="$TEMPLATEFLOW_DIR" \
        APPTAINERENV_TEMPLATEFLOW_TEMPLATES="$1" \
        SINGULARITYENV_TEMPLATEFLOW_TEMPLATES="$1" \
        APPTAINERENV_TEMPLATEFLOW_REDOWNLOAD="${2:-}" \
        SINGULARITYENV_TEMPLATEFLOW_REDOWNLOAD="${2:-}" \
        APPTAINERENV_TEMPLATEFLOW_JOBS="$PARALLEL_DOWNLOADS" \
        SINGULARITYENV_TEMPLATEFLOW_JOBS="$PARALLEL_DOWNLOADS" \
        $CMD exec "${TF_BIND_ARGS[@]}" "$TEMPLATEFLOW_IMAGE" python -
    }

    # Status of each template (those given with -T, or all available templates).
    # On first use, templateflow creates a skeleton in TEMPLATEFLOW_HOME: a tpl-<name>
    # folder per template with empty (0-byte) placeholder files, which api.get()
    # replaces by the real files. A template is therefore "complete" only when none
    # of its files is still an empty placeholder, not when its folder exists.
    STATUS=""
    if STATUS=$(templateflow_python "$TEMPLATEFLOW_TEMPLATES" <<'PYTHON'
import os
from templateflow import api

available = api.templates()
# dict.fromkeys: drop duplicate names in -T, keeping their order
requested = list(dict.fromkeys(t.strip() for t in os.environ.get("TEMPLATEFLOW_TEMPLATES", "").split(",") if t.strip()))
for template in requested or available:
    if template not in available:
        state = "unknown"
    else:
        files = api.ls(template)
        complete = bool(files) and all(f.is_file() and f.stat().st_size > 0 for f in files)
        state = "complete" if complete else "incomplete"
    print(f"STATUS:{template}:{state}")
PYTHON
); then
        STATUS=$(echo "$STATUS" | sed -n 's/^STATUS://p')
    else
        echo -e "${RED}✗ Failed to list TemplateFlow templates${NC}"
        TEMPLATEFLOW_FAILED=1
        STATUS=""
    fi

    # Templates not (fully) downloaded are downloaded (api.get only fetches the missing
    # files). For complete ones, ask before re-downloading (or force with -f).
    SELECTED_TEMPLATES=""
    REDOWNLOAD_TEMPLATES=""
    REDOWNLOAD_ALL=$FORCE
    while IFS=: read -r template state; do
        [ -z "$template" ] && continue
        if [ "$state" = "complete" ]; then
            if [ "$REDOWNLOAD_ALL" -eq 0 ]; then
                answer="n"
                if ! { true < /dev/tty; } 2>/dev/null || \
                    ! read -r -p "Template '$template' is already downloaded in $TEMPLATEFLOW_DIR. Re-download it? [y/N/a(ll)] " answer < /dev/tty; then
                    echo "Template '$template' is already downloaded, skipping (no terminal to ask; use -f to force re-download)"
                    answer="n"
                fi
                case "$answer" in
                    [yY]|[yY][eE][sS]) ;;
                    [aA]|[aA][lL][lL]) REDOWNLOAD_ALL=1 ;;
                    *) echo "Skipping: $template"; continue ;;
                esac
            fi
            REDOWNLOAD_TEMPLATES="${REDOWNLOAD_TEMPLATES:+$REDOWNLOAD_TEMPLATES,}$template"
        fi
        SELECTED_TEMPLATES="${SELECTED_TEMPLATES:+$SELECTED_TEMPLATES,}$template"
    done <<< "$STATUS"
    echo ""

    if [ -z "$SELECTED_TEMPLATES" ]; then
        if [ "$TEMPLATEFLOW_FAILED" -eq 0 ]; then
            echo -e "${GREEN}✓ No TemplateFlow template to download${NC}"
            echo "TemplateFlow templates are in: $TEMPLATEFLOW_DIR"
            echo "Provide this location to the pipeline using: --templateflow_home $TEMPLATEFLOW_DIR"
        fi
    elif templateflow_python "$SELECTED_TEMPLATES" "$REDOWNLOAD_TEMPLATES" <<'PYTHON'
import os
import shutil
import sys
from pathlib import Path

def env_list(name):
    return list(dict.fromkeys(t.strip() for t in os.environ.get(name, "").split(",") if t.strip()))

requested = env_list("TEMPLATEFLOW_TEMPLATES")
redownload = env_list("TEMPLATEFLOW_REDOWNLOAD")

# Re-download: remove the template folder before templateflow is imported, then
# restore its skeleton (empty placeholders) so that api.get() fetches every file again
home = Path(os.environ["TEMPLATEFLOW_HOME"])
for template in redownload:
    print(f"Removing {template} before re-download", flush=True)
    shutil.rmtree(home / f"tpl-{template}", ignore_errors=True)

from templateflow import api, conf

if redownload:
    conf.update(local=True, overwrite=False, silent=True)

available = api.templates()
failed = []

unknown = [t for t in requested if t not in available]
for t in unknown:
    print(f"Unknown template: {t} (see https://www.templateflow.org/templates/)", file=sys.stderr)
failed.extend(unknown)
templates = [t for t in requested if t in available]

# Download the files ourselves instead of api.get(), which prints a progress bar
# per file and downloads them one at a time. Files still empty (skeleton
# placeholders) are fetched in parallel (-d) from the same S3 location
# api.get() uses, into a ".part" file renamed once complete, so an interrupted
# download never looks like a complete file.
import requests
from concurrent.futures import ThreadPoolExecutor, as_completed
from templateflow.conf import TF_S3_ROOT
from urllib.parse import quote

def download(filepath, retries=3):
    # Percent-encode the path: S3 reads a literal "+" as a space (e.g. "label-AL+RTL")
    url = f"{TF_S3_ROOT}/{quote(filepath.relative_to(home).as_posix(), safe='/')}"
    part = filepath.with_name(filepath.name + ".part")
    for attempt in range(1, retries + 1):
        try:
            # Ask for the file without transfer compression ("identity"). If a proxy
            # compresses it anyway (Content-Encoding), iter_content() decompresses it back
            # to the file, but Content-Length is then the compressed size: only compare
            # sizes for an uncompressed response.
            with requests.get(
                url, stream=True, timeout=60, headers={"Accept-Encoding": "identity"}
            ) as r:
                r.raise_for_status()
                encoded = r.headers.get("content-encoding", "identity").lower() != "identity"
                expected = 0 if encoded else int(r.headers.get("content-length", 0))
                written = 0
                with part.open("wb") as f:
                    for chunk in r.iter_content(1 << 20):
                        f.write(chunk)
                        written += len(chunk)
            if expected and written != expected:
                raise RuntimeError(f"incomplete download ({written}/{expected} bytes)")
            os.replace(part, filepath)
            return written
        except Exception:
            part.unlink(missing_ok=True)
            if attempt == retries:
                raise

todo = {t: [f for f in api.ls(t) if f.is_file() and f.stat().st_size == 0] for t in templates}
index = {t: i for i, t in enumerate(templates, start=1)}
total = len(templates)
jobs = max(1, int(os.environ.get("TEMPLATEFLOW_JOBS", "4")))
n_files = sum(len(files) for files in todo.values())
if templates:  # e.g. -T with only unknown names: nothing to download
    print(
        f"Downloading {n_files} file(s) from {total} template(s) "
        f"with {jobs} parallel download(s)...",
        flush=True,
    )

def report(template, size, errors):
    done = len(todo[template])
    if errors:
        print(
            f"[{index[template]}/{total}] ✗ Failed: {template} "
            f"({len(errors)}/{done} file(s) failed: {errors[0]})",
            file=sys.stderr,
            flush=True,
        )
        failed.append(template)
    else:
        print(
            f"[{index[template]}/{total}] ✓ Downloaded: {template} "
            f"({done} file(s), {size / 1e6:.1f} MB)",
            flush=True,
        )

remaining = {t: len(files) for t, files in todo.items()}
size = {t: 0 for t in templates}
errors = {t: [] for t in templates}
for t in templates:
    if not todo[t]:
        report(t, 0, [])

with ThreadPoolExecutor(max_workers=jobs) as pool:
    futures = {pool.submit(download, f): (t, f) for t, files in todo.items() for f in files}
    for future in as_completed(futures):
        t, f = futures[future]
        try:
            size[t] += future.result()
        except Exception as e:
            errors[t].append(f"{f.name}: {e}")
        remaining[t] -= 1
        if remaining[t] == 0:
            report(t, size[t], errors[t])

if failed:
    print(f"Failed to download {len(failed)} template(s): {', '.join(failed)}", file=sys.stderr)
    sys.exit(1)
PYTHON
    then
        echo -e "${GREEN}✓ TemplateFlow templates downloaded to $TEMPLATEFLOW_DIR${NC}"
        echo "Provide this location to the pipeline using: --templateflow_home $TEMPLATEFLOW_DIR"
    else
        echo -e "${RED}✗ Some TemplateFlow templates failed to download${NC}"
        TEMPLATEFLOW_FAILED=1
    fi
elif [ -n "$TEMPLATEFLOW_CONTAINER" ]; then
    # The pipeline uses the templateflow container, but it failed to download
    # (with or without -T): no template could be downloaded
    echo ""
    echo -e "${YELLOW}⚠ The templateflow container could not be downloaded: TemplateFlow templates were not downloaded${NC}"
    TEMPLATEFLOW_FAILED=1
elif [ -n "$TEMPLATEFLOW_TEMPLATES" ]; then
    echo ""
    echo -e "${YELLOW}⚠ -T was given, but the pipeline does not use the templateflow container: no template downloaded${NC}"
fi

echo ""
if [ "$CONTAINER_FAILED" -eq 0 ] && [ "$TEMPLATEFLOW_FAILED" -eq 0 ]; then
    echo -e "${GREEN}=== Download Complete ===${NC}"
    echo -e "${GREEN}✓ All containers downloaded successfully${NC}"
    if [ -n "$TEMPLATEFLOW_IMAGE" ] && [ -f "$TEMPLATEFLOW_IMAGE" ]; then
        echo -e "${GREEN}✓ TemplateFlow templates are in: $TEMPLATEFLOW_DIR${NC}"
    fi
    echo "Container location: $CONTAINER_DIR"
    echo ""
    echo "To use these containers offline, set the following environment variables in your shell:"
    echo ""
    echo "export NXF_SINGULARITY_CACHEDIR='$CONTAINER_DIR'"
    echo "export NXF_APPTAINER_CACHEDIR='$CONTAINER_DIR'"
    echo "export SINGULARITY_CACHEDIR='$CONTAINER_DIR'"
    echo "export APPTAINER_CACHEDIR='$CONTAINER_DIR'"
    echo ""
    echo "You can then run your nextflow pipeline offline!"
    echo "Refer to the pipeline documentation for usage details."
    exit 0
else
    echo -e "${YELLOW}=== Download Complete with Warnings ===${NC}"
    if [ "$CONTAINER_FAILED" -ne 0 ]; then
        echo -e "${YELLOW}⚠ Some containers failed to download${NC}"
    fi
    if [ "$TEMPLATEFLOW_FAILED" -ne 0 ]; then
        echo -e "${YELLOW}⚠ Some TemplateFlow templates failed to download${NC}"
        echo "TemplateFlow location: $TEMPLATEFLOW_DIR"
    fi
    echo "Container location: $CONTAINER_DIR"
    echo "Cache location: $CACHE_DIR"
    exit 1
fi
