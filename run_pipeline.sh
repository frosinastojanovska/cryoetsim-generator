#!/bin/bash
# run_pipeline.sh -- Run the CryoETSim generation pipeline, driven by a
# single JSON config file. Run this from anywhere; it locates matlab/ and
# python/ relative to its own location, so the repo is self-contained.
#
# This is split into two steps on purpose:
#
#   simulate  -- builds models + tilt series + CTF/noise (MATLAB/CTS)
#   organize  -- reconstructs tomograms and builds the final dataset,
#                including remapping CTS's raw particle-class IDs to your
#                own label_mapping in config.json (Python/IMOD)
#
# You need to run `simulate` at least once BEFORE you can fill in
# `organize.label_mapping` in config.json -- that mapping depends on
# raw IDs that only exist once CTS has actually generated output (see the
# README's "How do I fill in label_mapping?" section). So the intended
# first-time workflow is:
#
#   1. ./run_pipeline.sh simulate -c config.json   (with tomo_start/tomo_end set small, e.g. 1-2)
#   2. ./run_pipeline.sh organize -c config.json --stage prepare   (reconstructs tomograms without needing label_mapping yet)
#   3. inspect the Atlas*.txt file / raw semantic maps, fill in label_mapping in config.json
#   4. ./run_pipeline.sh organize -c config.json --stage labels   (builds the ground-truth volumes now that label_mapping is known)
#   5. once you're happy, set tomo_start/tomo_end to your real range and re-run
#      `simulate` (or just use `all` from here on, since label_mapping is now known)
#
# By default each step runs directly in your current shell session (works
# on a workstation, an interactive cluster node, whatever). If you're on a
# SLURM cluster and want to submit it as a batch job instead, pass --slurm
# (with optional resource flags) -- this submits via sbatch and returns
# immediately (it does not block waiting for the job to finish); for `all`,
# the organize job is chained after simulate with SLURM's own
# --dependency=afterok rather than by keeping this script running.
#
# Usage:
#   ./run_pipeline.sh simulate -c config.json
#   ./run_pipeline.sh organize -c config.json --stage prepare
#   ./run_pipeline.sh organize -c config.json --stage labels
#   ./run_pipeline.sh organize -c config.json
#   ./run_pipeline.sh all -c config.json
#   ./run_pipeline.sh all -c config.json --slurm -A myaccount -p mypartition --mem 200G --time 7-00:00:00
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MATLAB_DIR="$SCRIPT_DIR/matlab"
PYTHON_DIR="$SCRIPT_DIR/python"

usage() {
    cat <<EOF
Usage: $0 <simulate|organize|all> -c <config.json> [--slurm [-A account] [-p partition] [--mem MEM] [--time TIME] [--ntasks N]]

  simulate      Run only the MATLAB simulation + CTF/noise step.
  organize      Run only the Python dataset organization step.
  all           Run both, one after the other.

  -c FILE       Path to the pipeline config JSON file (required)
  --slurm       Submit steps as SLURM jobs instead of running them
                directly in this shell. Submits via sbatch and exits
                immediately (does not block waiting for the job to
                finish) -- check progress with squeue. For `all`, the
                organize job is chained after simulate via SLURM's own
                --dependency=afterok, so it starts automatically once
                simulate finishes successfully. Optional -- only use
                this if you're actually on a SLURM cluster.
  -A ACCOUNT    SLURM account (only used with --slurm)
  -p PARTITION  SLURM partition (only used with --slurm)
  --mem MEM     Memory request, e.g. 200G (only used with --slurm)
  --time TIME   Time limit, e.g. 1-00:00:00 (only used with --slurm)
  --ntasks N    Number of tasks (only used with --slurm)
  -J NAME       Base job name (only used with --slurm). Jobs are named
                <NAME>_simulate / <NAME>_organize so they're easy to spot
                in squeue. Defaults to the config file's basename (e.g.
                config.json -> config_simulate / config_organize).
  --stage STAGE Only used with the `organize` step: prepare, labels, or
                all (default all). 'prepare' reconstructs tomograms and
                copies everything except ground-truth label volumes --
                use this before you've filled in organize.label_mapping.
                'labels' only builds ground-truth volumes from
                organize.label_mapping -- run this after filling it in.
EOF
    exit 1
}

if [ $# -eq 0 ]; then usage; fi
STEP="$1"; shift
case "$STEP" in
    simulate|organize|all) ;;
    *) echo "Unknown step: $STEP"; usage ;;
esac

CONFIG=""
USE_SLURM=0
SLURM_ACCOUNT=""
SLURM_PARTITION=""
SLURM_MEM="64G"
SLURM_TIME="1-00:00:00"
SLURM_NTASKS=8
JOB_NAME=""
ORGANIZE_STAGE="all"

while [ $# -gt 0 ]; do
    case "$1" in
        -c) CONFIG="$2"; shift 2 ;;
        --slurm) USE_SLURM=1; shift ;;
        -A) SLURM_ACCOUNT="$2"; shift 2 ;;
        -p) SLURM_PARTITION="$2"; shift 2 ;;
        --mem) SLURM_MEM="$2"; shift 2 ;;
        --time) SLURM_TIME="$2"; shift 2 ;;
        --ntasks) SLURM_NTASKS="$2"; shift 2 ;;
        -J) JOB_NAME="$2"; shift 2 ;;
        --stage) ORGANIZE_STAGE="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) echo "Unknown argument: $1"; usage ;;
    esac
done

case "$ORGANIZE_STAGE" in
    prepare|labels|all) ;;
    *) echo "Unknown --stage: $ORGANIZE_STAGE (must be prepare, labels, or all)"; usage ;;
esac

if [ -z "$CONFIG" ]; then usage; fi
if [ ! -f "$CONFIG" ]; then
    echo "Config file not found: $CONFIG"
    exit 1
fi
CONFIG="$(realpath "$CONFIG")"

if [ -z "$JOB_NAME" ]; then
    JOB_NAME="$(basename "$CONFIG" .json)"
fi

get_cfg() { python3 "$SCRIPT_DIR/get_config.py" "$CONFIG" "$@"; }
RESULTS_DIR="$(get_cfg paths.results_dir)"
mkdir -p "$RESULTS_DIR"

LOG_DIR="$RESULTS_DIR/logs"
mkdir -p "$LOG_DIR"

echo "Using config: $CONFIG"
echo "SLURM logs (if --slurm) will be written to: $LOG_DIR"

# Load cluster modules if a module system is available, but don't fail if
# there isn't one -- this script also has to work on a plain workstation.
#
# IMPORTANT: `module` is normally a shell function defined by sourcing the
# module system's init script (e.g. from /etc/profile.d/). An interactive
# login shell sources that automatically; a non-interactive `bash
# run_pipeline.sh` invocation does NOT. So `command -v module` can report
# "not found" here even on a cluster where `module` works fine when you
# type it yourself -- which silently skips loading MATLAB/IMOD entirely,
# leaving whatever `matlab` happens to already be on $PATH to run instead
# (this is exactly what caused a confusing `coder.target` MATLAB error
# that looked unrelated to modules at all). To avoid that, try sourcing
# the common init locations first if `module` isn't already available.
load_modules() {
    if ! command -v module >/dev/null 2>&1; then
        for init_script in /etc/profile.d/lmod.sh /etc/profile.d/modules.sh \
                           "${MODULESHOME:-}/init/bash" /usr/share/lmod/lmod/init/bash; do
            if [ -n "$init_script" ] && [ -f "$init_script" ]; then
                # shellcheck disable=SC1090
                source "$init_script"
                break
            fi
        done
    fi

    if command -v module >/dev/null 2>&1; then
        # No `|| true` here on purpose: if a module genuinely fails to
        # load, we want that to stop the script immediately and loudly,
        # not silently continue with the wrong environment.
        module load IMOD
        module load MATLAB/2019b
    else
        echo "NOTE: no module system found (module command unavailable even after" \
             "trying common init scripts) -- assuming IMOD/MATLAB are already on PATH."
    fi
}

simulate_local() {
    load_modules
    echo "==> Running simulation + CTF/noise generation (MATLAB)"
    (cd "$MATLAB_DIR" && matlab -batch "simulate_dataset('$CONFIG')")
}

organize_local() {
    load_modules
    echo "==> Organizing simulated datasets (Python, stage=$ORGANIZE_STAGE)"
    python3 "$PYTHON_DIR/organize_simulated_dataset.py" --config "$CONFIG" --stage "$ORGANIZE_STAGE"
}

simulate_slurm() {
    echo "==> Submitting simulation + CTF/noise generation (MATLAB) via sbatch" >&2
    local jobid
    jobid=$(sbatch --parsable --job-name "${JOB_NAME}_simulate" \
        --output "$LOG_DIR/${JOB_NAME}_simulate_%j.out" \
        --error "$LOG_DIR/${JOB_NAME}_simulate_%j.err" \
        -A "$SLURM_ACCOUNT" -p "$SLURM_PARTITION" \
        --nodes 1 --ntasks "$SLURM_NTASKS" --mem "$SLURM_MEM" --time "$SLURM_TIME" \
        --wrap "module load IMOD; module load MATLAB/2019b; cd '$MATLAB_DIR'; matlab -batch \"simulate_dataset('$CONFIG')\"")
    echo "Submitted simulate job: $jobid (${JOB_NAME}_simulate)" >&2
    echo "  logs: $LOG_DIR/${JOB_NAME}_simulate_${jobid}.out / .err" >&2
    echo "  check progress with: squeue -u \$USER" >&2
    echo "$jobid"
}

organize_slurm() {
    # Optional first arg: a job ID this submission should wait on
    # (via SLURM's own --dependency, not by blocking this script).
    local dep="${1:-}"
    local dep_args=()
    if [ -n "$dep" ]; then
        dep_args=(--dependency=afterok:"$dep")
    fi
    echo "==> Submitting dataset organization (Python, stage=$ORGANIZE_STAGE) via sbatch" >&2
    local jobid
    jobid=$(sbatch --parsable --job-name "${JOB_NAME}_organize" \
        --output "$LOG_DIR/${JOB_NAME}_organize_%j.out" \
        --error "$LOG_DIR/${JOB_NAME}_organize_%j.err" \
        "${dep_args[@]}" \
        -A "$SLURM_ACCOUNT" -p "$SLURM_PARTITION" \
        --nodes 1 --ntasks 4 --mem "$SLURM_MEM" --time "$SLURM_TIME" \
        --wrap "module load IMOD; python3 '$PYTHON_DIR/organize_simulated_dataset.py' --config '$CONFIG' --stage '$ORGANIZE_STAGE'")
    echo "Submitted organize job: $jobid (${JOB_NAME}_organize)" >&2
    echo "  logs: $LOG_DIR/${JOB_NAME}_organize_${jobid}.out / .err" >&2
    echo "  check progress with: squeue -u \$USER" >&2
    echo "$jobid"
}

if [ "$USE_SLURM" -eq 1 ] && { [ -z "$SLURM_ACCOUNT" ] || [ -z "$SLURM_PARTITION" ]; }; then
    echo "When using --slurm, both -A <account> and -p <partition> are required."
    exit 1
fi

case "$STEP" in
    simulate)
        if [ "$USE_SLURM" -eq 1 ]; then simulate_slurm >/dev/null; else simulate_local; fi
        ;;
    organize)
        if [ "$USE_SLURM" -eq 1 ]; then organize_slurm >/dev/null; else organize_local; fi
        ;;
    all)
        if [ "$USE_SLURM" -eq 1 ]; then
            JOB1=$(simulate_slurm)
            JOB2=$(organize_slurm "$JOB1")
            echo "Submitted pipeline: simulate=$JOB1 -> organize=$JOB2 (organize runs automatically once simulate finishes successfully)"
        else
            simulate_local
            organize_local
        fi
        ;;
esac

if [ "$USE_SLURM" -eq 1 ]; then
    echo "Job(s) submitted -- this script has exited, but the job(s) are still running on the cluster."
    echo "Check progress with: squeue -u \$USER"
    echo "Logs are in: $LOG_DIR"
else
    echo "Done."
fi