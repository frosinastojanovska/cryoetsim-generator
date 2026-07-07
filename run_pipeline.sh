#!/bin/bash
# run_pipeline.sh -- Run the CryoETSim generation pipeline (simulation +
# CTF/noise, then dataset organization), driven by a single JSON config
# file. Run this from anywhere; it locates matlab/ and python/ relative
# to its own location, so the repo is self-contained.
#
# By default this just runs the two steps directly in your current shell
# session (works on a workstation, an interactive cluster node, whatever).
# If you're on a SLURM cluster and want to submit it as a batch job
# instead, pass --slurm (with optional resource flags).
#
# Usage:
#   ./run_pipeline.sh -c config.json
#   ./run_pipeline.sh -c config.json --slurm -A myaccount -p mypartition --mem 200G --time 7-00:00:00
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MATLAB_DIR="$SCRIPT_DIR/matlab"
PYTHON_DIR="$SCRIPT_DIR/python"

usage() {
    cat <<EOF
Usage: $0 -c <config.json> [--slurm [-A account] [-p partition] [--mem MEM] [--time TIME] [--ntasks N]]

  -c FILE       Path to the pipeline config JSON file (required)
  --slurm       Submit steps as SLURM jobs (via sbatch --wait) instead of
                running them directly in this shell. Optional -- only use
                this if you're actually on a SLURM cluster.
  -A ACCOUNT    SLURM account (only used with --slurm)
  -p PARTITION  SLURM partition (only used with --slurm)
  --mem MEM     Memory request, e.g. 200G (only used with --slurm)
  --time TIME   Time limit, e.g. 1-00:00:00 (only used with --slurm)
  --ntasks N    Number of tasks (only used with --slurm)
EOF
    exit 1
}

CONFIG=""
USE_SLURM=0
SLURM_ACCOUNT=""
SLURM_PARTITION=""
SLURM_MEM="64G"
SLURM_TIME="1-00:00:00"
SLURM_NTASKS=8

while [ $# -gt 0 ]; do
    case "$1" in
        -c) CONFIG="$2"; shift 2 ;;
        --slurm) USE_SLURM=1; shift ;;
        -A) SLURM_ACCOUNT="$2"; shift 2 ;;
        -p) SLURM_PARTITION="$2"; shift 2 ;;
        --mem) SLURM_MEM="$2"; shift 2 ;;
        --time) SLURM_TIME="$2"; shift 2 ;;
        --ntasks) SLURM_NTASKS="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) echo "Unknown argument: $1"; usage ;;
    esac
done

if [ -z "$CONFIG" ]; then usage; fi
if [ ! -f "$CONFIG" ]; then
    echo "Config file not found: $CONFIG"
    exit 1
fi
CONFIG="$(realpath "$CONFIG")"

get_cfg() { python3 "$SCRIPT_DIR/get_config.py" "$CONFIG" "$@"; }
RESULTS_DIR="$(get_cfg paths.results_dir)"
mkdir -p "$RESULTS_DIR"

echo "Using config: $CONFIG"

# Load cluster modules if the `module` command exists, but don't fail if
# it doesn't -- this script also has to work on a plain workstation.
load_modules() {
    if command -v module >/dev/null 2>&1; then
        module load IMOD || true
        module load MATLAB/2019b || true
    fi
}

run_local() {
    load_modules
    echo "==> Running simulation + CTF/noise generation (MATLAB)"
    matlab -batch "addpath('$MATLAB_DIR'); simulate_dataset('$CONFIG')"

    echo "==> Organizing simulated datasets (Python)"
    python3 "$PYTHON_DIR/organize_simulated_dataset.py" --config "$CONFIG"

    echo "Pipeline finished."
}

run_slurm() {
    if [ -z "$SLURM_ACCOUNT" ] || [ -z "$SLURM_PARTITION" ]; then
        echo "When using --slurm, both -A <account> and -p <partition> are required."
        exit 1
    fi

    echo "==> Submitting simulation + CTF/noise generation (MATLAB) via sbatch --wait"
    sbatch --wait -A "$SLURM_ACCOUNT" -p "$SLURM_PARTITION" \
        --nodes 1 --ntasks "$SLURM_NTASKS" --mem "$SLURM_MEM" --time "$SLURM_TIME" \
        --wrap "module load IMOD; module load MATLAB/2019b; matlab -batch \"addpath('$MATLAB_DIR'); simulate_dataset('$CONFIG')\""

    echo "==> Submitting dataset organization (Python) via sbatch --wait"
    sbatch --wait -A "$SLURM_ACCOUNT" -p "$SLURM_PARTITION" \
        --nodes 1 --ntasks 4 --mem "$SLURM_MEM" --time "$SLURM_TIME" \
        --wrap "module load IMOD; python3 '$PYTHON_DIR/organize_simulated_dataset.py' --config '$CONFIG'"

    echo "Pipeline finished."
}

if [ "$USE_SLURM" -eq 1 ]; then
    run_slurm
else
    run_local
fi