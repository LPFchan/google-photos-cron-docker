#!/bin/bash

########################################
# Switch the active gotohp credential for a given source/album pair.
# Per-pair GOTOHP_EMAIL_N takes precedence; falls back to global GOTOHP_EMAIL.
# Arguments:
#     pair index (integer)
# Returns:
#     0 on success or when no switch is needed; 1 on switch failure
########################################
function switch_credential_for_pair() {
    local i="$1"
    local effective_email="${GOTOHP_EMAIL_LIST[${i}]:-${GOTOHP_EMAIL}}"
    GOTOHP_EFFECTIVE_EMAIL="${effective_email}"
    if [[ -n "${effective_email}" ]]; then
        color blue "Setting active credential: ${effective_email}"
        if ! gotohp creds set "${effective_email}"; then
            color red "Failed to set active credential for ${SOURCE_PATHS[${i}]}: ${effective_email}"
            return 1
        fi
    fi
    return 0
}

########################################
# Build an array of gotohp upload flags for a given source/album pair.
# Per-pair override variables (GOTOHP_*_N) take precedence; the global
# GOTOHP_* values are used as defaults when no override is set.
# Arguments:
#     pair index (integer)
# Outputs:
#     GOTOHP_FLAGS array
########################################
function build_gotohp_flags() {
    local i="$1"
    GOTOHP_FLAGS=()

    local THREADS="${GOTOHP_THREADS_LIST[${i}]:-${GOTOHP_THREADS}}"
    local LOG_LEVEL="${GOTOHP_LOG_LEVEL_LIST[${i}]:-${GOTOHP_LOG_LEVEL}}"
    local RECURSIVE
    RECURSIVE=$(echo "${GOTOHP_RECURSIVE_LIST[${i}]:-${GOTOHP_RECURSIVE}}" | tr '[:lower:]' '[:upper:]')
    # Expose for use by the pre-flight file check in the main loop.
    GOTOHP_EFFECTIVE_RECURSIVE="${RECURSIVE}"
    local FORCE
    FORCE=$(echo "${GOTOHP_FORCE_LIST[${i}]:-${GOTOHP_FORCE}}" | tr '[:lower:]' '[:upper:]')
    # Expose for use by skip-unchanged handling in the main loop.
    GOTOHP_EFFECTIVE_FORCE="${FORCE}"
    local DELETE
    DELETE=$(echo "${GOTOHP_DELETE_LIST[${i}]:-${GOTOHP_DELETE}}" | tr '[:lower:]' '[:upper:]')
    # Expose for use by skip-unchanged state keys.
    GOTOHP_EFFECTIVE_DELETE="${DELETE}"
    local DISABLE_FILTER
    DISABLE_FILTER=$(echo "${GOTOHP_DISABLE_FILTER_LIST[${i}]:-${GOTOHP_DISABLE_FILTER}}" | tr '[:lower:]' '[:upper:]')
    # Expose for use by the pre-flight file check in the main loop.
    GOTOHP_EFFECTIVE_DISABLE_FILTER="${DISABLE_FILTER}"
    local DATE_FROM_FILENAME
    DATE_FROM_FILENAME=$(echo "${GOTOHP_DATE_FROM_FILENAME_LIST[${i}]:-${GOTOHP_DATE_FROM_FILENAME}}" | tr '[:lower:]' '[:upper:]')
    # Expose for use by skip-unchanged state keys.
    GOTOHP_EFFECTIVE_DATE_FROM_FILENAME="${DATE_FROM_FILENAME}"
    local EXCLUDE="${GOTOHP_EXCLUDE_LIST[${i}]:-${GOTOHP_EXCLUDE}}"
    # Expose for use by pre-flight scans and skip-unchanged fingerprints.
    GOTOHP_EFFECTIVE_EXCLUDE="${EXCLUDE}"
    local INCLUDE="${GOTOHP_INCLUDE_LIST[${i}]:-${GOTOHP_INCLUDE}}"
    # Expose for use by pre-flight scans and skip-unchanged fingerprints.
    GOTOHP_EFFECTIVE_INCLUDE="${INCLUDE}"

    GOTOHP_FLAGS+=("--threads" "${THREADS}")
    GOTOHP_FLAGS+=("--log-level" "${LOG_LEVEL}")

    if [[ "${RECURSIVE}" == "TRUE" ]]; then
        GOTOHP_FLAGS+=("--recursive")
    fi
    if [[ "${FORCE}" == "TRUE" ]]; then
        GOTOHP_FLAGS+=("--force")
    fi
    if [[ "${DELETE}" == "TRUE" ]]; then
        GOTOHP_FLAGS+=("--delete")
    fi
    if [[ "${DISABLE_FILTER}" == "TRUE" ]]; then
        GOTOHP_FLAGS+=("--disable-filter")
    fi
    if [[ "${DATE_FROM_FILENAME}" == "TRUE" ]]; then
        GOTOHP_FLAGS+=("--date-from-filename")
    fi
    if [[ -n "${EXCLUDE}" ]]; then
        GOTOHP_FLAGS+=("--exclude" "${EXCLUDE}")
    fi
    if [[ -n "${INCLUDE}" ]]; then
        GOTOHP_FLAGS+=("--include" "${INCLUDE}")
    fi
}

########################################
# Split a comma-separated directory pattern list into a named array.
# Whitespace around entries is ignored; empty entries are dropped.
# Arguments:
#     list value
#     output array variable name
########################################
function split_pattern_list() {
    local list="$1"
    local output_name="$2"
    local -n output_ref="${output_name}"
    local item

    output_ref=()
    IFS=',' read -ra _PATTERN_ITEMS <<< "${list}"
    for item in "${_PATTERN_ITEMS[@]}"; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [[ -z "${item}" ]] && continue
        item="${item#/}"
        item="${item%/}"
        output_ref+=("${item}")
    done
}

########################################
# Return success when a source-relative path is included by an include pattern.
# Patterns match either an exact source-relative directory path or any directory
# basename in that path.
########################################
function path_matches_include_patterns() {
    local rel_path="$1"
    shift
    local pattern component

    [[ -z "${rel_path}" ]] && return 1
    for pattern in "$@"; do
        [[ "${rel_path}" == "${pattern}" ]] && return 0
        IFS='/' read -ra _PATH_COMPONENTS <<< "${rel_path}"
        for component in "${_PATH_COMPONENTS[@]}"; do
            [[ "${component}" == "${pattern}" ]] && return 0
        done
    done
    return 1
}

########################################
# Build find prune arguments matching gotohp's recursive --exclude behaviour.
# The patched gotohp CLI excludes child directories whose basename matches any
# configured comma-separated pattern.  The source root itself is still scanned.
# Arguments:
#     recursive flag (TRUE/FALSE)
#     exclude pattern
# Outputs:
#     FIND_PRUNE_ARGS array
########################################
function build_find_prune_args() {
    local recursive="$1"
    local exclude="$2"

    FIND_PRUNE_ARGS=()
    if [[ "${recursive}" == "TRUE" && -n "${exclude}" ]]; then
        local -a exclude_patterns=()
        local pattern first_pattern
        split_pattern_list "${exclude}" exclude_patterns
        if [[ "${#exclude_patterns[@]}" -gt 0 ]]; then
            FIND_PRUNE_ARGS=("(" "-mindepth" "1" "-type" "d" "(")
            first_pattern="TRUE"
            for pattern in "${exclude_patterns[@]}"; do
                [[ "${first_pattern}" == "TRUE" ]] || FIND_PRUNE_ARGS+=("-o")
                FIND_PRUNE_ARGS+=("-name" "${pattern}")
                first_pattern="FALSE"
            done
            FIND_PRUNE_ARGS+=(")" "-prune" ")" "-o")
        fi
    fi
}

########################################
# Build find root paths for include allowlists. When includes are configured,
# scans are rooted at matching subdirectories and direct source-root files are
# intentionally ignored, matching gotohp's recursive whitelist behaviour.
# Arguments:
#     source path
#     recursive flag (TRUE/FALSE)
#     include pattern list
# Outputs:
#     FIND_ROOT_ARGS array
########################################
function build_find_root_args() {
    local source="$1"
    local recursive="$2"
    local include="$3"

    FIND_ROOT_ARGS=("${source}")
    if [[ -z "${include}" ]]; then
        return 0
    fi
    if [[ "${recursive}" != "TRUE" ]]; then
        return 1
    fi

    local -a include_patterns=()
    local path rel_path
    split_pattern_list "${include}" include_patterns
    [[ "${#include_patterns[@]}" -gt 0 ]] || return 0

    FIND_ROOT_ARGS=()
    while IFS= read -r -d '' path; do
        rel_path="${path#"${source}"}"
        rel_path="${rel_path#/}"
        if path_matches_include_patterns "${rel_path}" "${include_patterns[@]}"; then
            FIND_ROOT_ARGS+=("${path}")
        fi
    done < <(find -- "${source}" -mindepth 1 -type d -print0)

    if [[ "${#FIND_ROOT_ARGS[@]}" -eq 0 ]]; then
        return 1
    fi
}

########################################
# Hash the effective source tree metadata without reading file contents.
# Includes file paths, entry type, size, mtime, ctime, mode, ownership, inode,
# and symlink target.  Directory timestamps are intentionally omitted so churn
# inside excluded child directories does not dirty the included parent tree.
# Arguments:
#     source path
#     recursive flag (TRUE/FALSE)
#     exclude pattern list
#     include pattern list
# Outputs:
#     TREE_FINGERPRINT global variable
# Returns:
#     0 on success; non-zero on scan/hash failure
########################################
function compute_tree_fingerprint() {
    local source="$1"
    local recursive="$2"
    local exclude="$3"
    local include="$4"

    local -a depth_args=()
    if [[ "${recursive}" != "TRUE" ]]; then
        depth_args=("-maxdepth" "1")
    fi

    local -a prune_args=()
    build_find_prune_args "${recursive}" "${exclude}"
    prune_args=("${FIND_PRUNE_ARGS[@]}")

    local -a root_args=()
    if ! build_find_root_args "${source}" "${recursive}" "${include}"; then
        TREE_FINGERPRINT="NO_INCLUDED_DIRECTORIES"
        return 0
    fi
    root_args=("${FIND_ROOT_ARGS[@]}")

    local manifest_file sorted_file error_file hash_line
    manifest_file="$(mktemp)" || return 1
    sorted_file="$(mktemp)" || {
        rm -f "${manifest_file}"
        return 1
    }
    error_file="$(mktemp)" || {
        rm -f "${manifest_file}" "${sorted_file}"
        return 1
    }

    if ! find -- "${root_args[@]}" "${depth_args[@]}" "${prune_args[@]}" \
        "(" "-type" "d" "-printf" 'd\t%p\t\t\t\t%m\t%U\t%G\t%i\t\0' ")" "-o" \
        "(" "!" "-type" "d" "-printf" '%y\t%p\t%s\t%T@\t%C@\t%m\t%U\t%G\t%i\t%l\0' ")" \
        > "${manifest_file}" 2> "${error_file}"; then
        color red "Error fingerprinting source path (find failed): ${source}"
        color red "find output: $(<"${error_file}")"
        rm -f "${manifest_file}" "${sorted_file}" "${error_file}"
        return 1
    fi

    if ! LC_ALL=C sort -z "${manifest_file}" > "${sorted_file}"; then
        color red "Error fingerprinting source path (sort failed): ${source}"
        rm -f "${manifest_file}" "${sorted_file}" "${error_file}"
        return 1
    fi

    hash_line="$(sha256sum "${sorted_file}")" || {
        color red "Error fingerprinting source path (sha256sum failed): ${source}"
        rm -f "${manifest_file}" "${sorted_file}" "${error_file}"
        return 1
    }
    TREE_FINGERPRINT="${hash_line%% *}"

    rm -f "${manifest_file}" "${sorted_file}" "${error_file}"
    return 0
}

########################################
# Build the persistent state path for a source/album pair and effective upload
# configuration.  Config changes intentionally use a different state file so a
# pair is uploaded once to seed a clean state for the new behaviour.
# Outputs:
#     PAIR_STATE_FILE global variable
########################################
function build_pair_state_file() {
    local source="$1"
    local album="$2"
    local email="$3"
    local recursive="$4"
    local force="$5"
    local delete="$6"
    local disable_filter="$7"
    local date_from_filename="$8"
    local exclude="$9"
    local include="${10}"

    local key_hash_line key_hash
    key_hash_line="$(printf '%q\n' \
        "schema=skip-unchanged-v1" \
        "source=${source}" \
        "album=${album}" \
        "email=${email}" \
        "recursive=${recursive}" \
        "force=${force}" \
        "delete=${delete}" \
        "disable_filter=${disable_filter}" \
        "date_from_filename=${date_from_filename}" \
        "exclude=${exclude}" \
        "include=${include}" \
        | sha256sum)" || return 1
    key_hash="${key_hash_line%% *}"
    PAIR_STATE_FILE="${SKIP_UNCHANGED_STATE_DIR}/${key_hash}.state"
}

########################################
# Atomically persist a successful post-upload fingerprint.
# Arguments:
#     state file path
#     fingerprint hash
########################################
function write_skip_unchanged_state() {
    local state_file="$1"
    local fingerprint="$2"
    local state_dir state_base tmp_state_file

    state_dir="$(dirname "${state_file}")"
    state_base="$(basename "${state_file}")"
    mkdir -p "${state_dir}" || return 1
    tmp_state_file="$(mktemp "${state_dir}/${state_base}.tmp.XXXXXX")" || return 1

    if ! {
        printf '%s\n' "${fingerprint}"
        printf 'RUN_ID=%s\n' "${RUN_ID:-unknown}"
        printf 'UPDATED_AT=%s\n' "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    } > "${tmp_state_file}"; then
        rm -f "${tmp_state_file}"
        return 1
    fi

    if ! mv -f "${tmp_state_file}" "${state_file}"; then
        rm -f "${tmp_state_file}"
        return 1
    fi
}

########################################
# Extract a simple top-level string field from gotohp's compact progress JSON.
# Arguments:
#     JSON content
#     field name
########################################
function progress_json_string() {
    local json="$1"
    local field="$2"
    local regex="\"${field}\":\"([^\"]*)\""
    if [[ "${json}" =~ ${regex} ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    fi
}

########################################
# Extract a simple top-level numeric field from gotohp's compact progress JSON.
# Arguments:
#     JSON content
#     field name
########################################
function progress_json_number() {
    local json="$1"
    local field="$2"
    local regex="\"${field}\":([0-9]+(\.[0-9]+)?)"
    if [[ "${json}" =~ ${regex} ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        printf '0'
    fi
}

########################################
# Build a compact worker summary from gotohp's progress JSON threads array.
# This intentionally avoids raw Bubble Tea output while preserving the useful
# TUI information: worker id, status, and current filename.
# Arguments:
#     JSON content
########################################
function progress_json_threads_summary() {
    local json="$1"
    local threads_json thread worker_id status file_name summary

    threads_json="${json#*\"threads\":[}"
    [[ "${threads_json}" == "${json}" ]] && return 0
    threads_json="${threads_json%%],\"recent_results\"*}"
    [[ -z "${threads_json}" || "${threads_json}" == "]" ]] && return 0

    summary=""
    while [[ "${threads_json}" =~ \{([^{}]*)\} ]]; do
        thread="${BASH_REMATCH[1]}"
        threads_json="${threads_json#*\}}"

        worker_id="$(progress_json_number "{${thread}}" "worker_id")"
        status="$(progress_json_string "{${thread}}" "status")"
        file_name="$(progress_json_string "{${thread}}" "file_name")"
        [[ -z "${status}" && -z "${file_name}" ]] && continue

        if [[ -n "${summary}" ]]; then
            summary="${summary}; "
        fi
        summary="${summary}[${worker_id}] ${status:-unknown}"
        if [[ -n "${file_name}" ]]; then
            summary="${summary}: ${file_name}"
        fi
    done

    printf '%s' "${summary}"
}

########################################
# Emit one Docker-log progress line from gotohp's progress JSON file.
# Arguments:
#     source path
#     progress JSON file path
#     label (optional; e.g. final)
########################################
function log_upload_progress() {
    local source="$1"
    local progress_file="$2"
    local label="${3:-progress}"

    [[ -r "${progress_file}" ]] || return 0

    local progress_json state total completed failed bytes_uploaded total_bytes threads_summary
    progress_json="$(<"${progress_file}")"
    [[ -n "${progress_json}" ]] || return 0

    state="$(progress_json_string "${progress_json}" "state")"
    total="$(progress_json_number "${progress_json}" "total_files")"
    completed="$(progress_json_number "${progress_json}" "completed")"
    failed="$(progress_json_number "${progress_json}" "failed")"
    bytes_uploaded="$(progress_json_number "${progress_json}" "bytes_uploaded")"
    total_bytes="$(progress_json_number "${progress_json}" "total_bytes")"
    threads_summary="$(progress_json_threads_summary "${progress_json}")"

    if [[ "${state:-idle}" == "idle" && "${total}" == "0" && "${completed}" == "0" && "${failed}" == "0" ]]; then
        return 0
    fi

    if [[ -n "${threads_summary}" && "${state:-unknown}" == "running" ]]; then
        color blue "Upload ${label} $(color yellow "[${source}]"): ${completed}/${total} succeeded, ${failed} failed, ${bytes_uploaded}/${total_bytes} bytes uploaded (state: ${state:-unknown}) | workers: ${threads_summary}"
    else
        color blue "Upload ${label} $(color yellow "[${source}]"): ${completed}/${total} succeeded, ${failed} failed, ${bytes_uploaded}/${total_bytes} bytes uploaded (state: ${state:-unknown})"
    fi
}

########################################
# Run gotohp upload and periodically mirror progress JSON into Docker logs.
# Arguments:
#     source path
#     gotohp upload flags...
########################################
function run_gotohp_upload_with_progress() {
    local source="$1"
    shift

    local interval="${GOTOHP_PROGRESS_LOG_INTERVAL:-60}"
    if ! [[ "${interval}" =~ ^[0-9]+$ ]]; then
        interval="60"
    fi

    if [[ "${interval}" == "0" ]]; then
        if [[ "${GOTOHP_UPLOAD_RAW_LOGS:-FALSE}" == "TRUE" ]]; then
            gotohp upload "${source}" "$@"
        else
            gotohp upload "${source}" "$@" >/tmp/gotohp-upload.log 2>&1
        fi
        return $?
    fi

    if [[ -z "${GOTOHP_PROGRESS_FILE:-}" ]]; then
        export GOTOHP_PROGRESS_FILE="/tmp/gotohp-progress-$$.json"
    fi
    local progress_file="${GOTOHP_PROGRESS_FILE}"
    local upload_pid elapsed rc

    if [[ "${GOTOHP_UPLOAD_RAW_LOGS:-FALSE}" == "TRUE" ]]; then
        gotohp upload "${source}" "$@" &
    else
        gotohp upload "${source}" "$@" >"/tmp/gotohp-upload-$$.log" 2>&1 &
    fi
    upload_pid=$!
    elapsed=0

    while kill -0 "${upload_pid}" 2>/dev/null; do
        sleep 1
        elapsed=$((elapsed + 1))
        if (( elapsed >= interval )); then
            log_upload_progress "${source}" "${progress_file}"
            elapsed=0
        fi
    done

    wait "${upload_pid}"
    rc=$?
    log_upload_progress "${source}" "${progress_file}" "final"
    return ${rc}
}

# Establish health-visible per-run state before redirecting or writing anything
# to Docker's log stream. A SIGKILL intentionally leaves the RUNNING record.
RUN_ID="$(date +%s)_$$_${RANDOM}"
RUN_START_EPOCH="$(date +%s)"
STATUS_LAST_START="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
BACKUP_STATUS_FILE="${BACKUP_STATUS_FILE:-/tmp/backup-status.env}"
BACKUP_ACTIVE_STATUS_DIR="${BACKUP_ACTIVE_STATUS_DIR:-/tmp/backup-active.d}"
ACTIVE_STATUS_FILE="${BACKUP_ACTIVE_STATUS_DIR}/${RUN_ID}.env"

function write_status_record() {
    local destination="$1"
    local state="$2"
    local exit_code="$3"
    local last_end=""
    local status_dir status_base tmp_status_dir tmp_status_file

    [[ "${state}" == "RUNNING" ]] || last_end="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    status_dir="$(dirname "${destination}")"
    status_base="$(basename "${destination}")"
    mkdir -p "${status_dir}" || return 1
    tmp_status_dir="${status_dir}"
    if [[ "${destination}" == "${ACTIVE_STATUS_FILE}" ]]; then
        tmp_status_dir="${status_dir}/.tmp"
        mkdir -p "${tmp_status_dir}" || return 1
    fi
    tmp_status_file="$(mktemp "${tmp_status_dir}/${status_base}.tmp.XXXXXX")" || return 1
    if ! {
        printf 'RUN_ID=%s\n' "${RUN_ID}"
        printf 'PID=%s\n' "$$"
        printf 'PAIR_INDICES=%s\n' "${PAIR_INDICES:-ALL}"
        printf 'STATE=%s\n' "${state}"
        printf 'START_EPOCH=%s\n' "${RUN_START_EPOCH}"
        printf 'LAST_START=%s\n' "${STATUS_LAST_START}"
        printf 'LAST_END=%s\n' "${last_end}"
        printf 'EXIT_CODE=%s\n' "${exit_code}"
    } > "${tmp_status_file}"; then
        rm -f "${tmp_status_file}"
        return 1
    fi
    if ! mv -f "${tmp_status_file}" "${destination}"; then
        rm -f "${tmp_status_file}"
        return 1
    fi
}

function finalize_backup_status() {
    local rc="$1"
    local state="FAILED"
    [[ ${rc} -eq 0 ]] && state="SUCCESS"

    # Keep the active record RUNNING unless both terminal writes succeed.
    # Aggregate state is compatibility/UI state only and may be last-writer-wins.
    if write_status_record "${BACKUP_STATUS_FILE}" "${state}" "${rc}" \
        && write_status_record "${ACTIVE_STATUS_FILE}" "${state}" "${rc}"; then
        rm -f "${ACTIVE_STATUS_FILE}"
        return
    fi

    # A status-write failure must not turn a successful invocation into a silent
    # success. Remove the trap before changing the exit status.
    if [[ ${rc} -eq 0 ]]; then
        trap - EXIT
        exit 1
    fi
}

trap 'finalize_backup_status "$?"' EXIT
# Preserve a signal-derived status for the EXIT trap. Without an explicit TERM
# handler, Bash can run the EXIT trap with status 0 when TERM arrives while it
# is waiting for a child, incorrectly recording a timed-out run as successful.
trap 'exit 143' TERM
if ! { mkdir -p "${BACKUP_ACTIVE_STATUS_DIR}" \
    && write_status_record "${ACTIVE_STATUS_FILE}" "RUNNING" "255"; } 2>/dev/null; then
    # Deliberately avoid logging before the active record exists.
    trap - EXIT
    exit 1
fi

exec >"${BACKUP_LOG_TARGET:-/proc/1/fd/1}" 2>&1

. /app/includes.sh

color blue "Running backup at $(date +"%Y-%m-%d %H:%M:%S %Z")"

# Each run leaves its own log and progress file. Keep two weeks of them.
find /tmp -maxdepth 1 -type f -mtime +14 \
    \( -name 'gotohp-upload-*.log' -o -name 'gotohp-progress-*.json*' \) -delete

init_env

# Preserve the aggregate status file for the existing web UI. It is explicitly
# not used by the healthcheck because concurrent runs are last-writer-wins here.
write_status_record "${BACKUP_STATUS_FILE}" "RUNNING" "255" || exit 1

if [[ "${#SOURCE_PATHS[@]}" -eq 0 ]]; then
    color red "No source paths configured."
    color red "Set SOURCE_PATH (single source) or SOURCE_PATH_0, SOURCE_PATH_1, … (multiple sources)."
    exit 1
fi

HAS_ERROR="FALSE"
STATE_UPDATES=()
SKIP_UNCHANGED_STATE_DIR="${GOTOHP_SKIP_UNCHANGED_STATE_DIR:-/config/gotohp-wrapper/skip-unchanged/v1}"

# Determine which pair indices to process.
# If PAIR_INDICES is set (comma-separated), process only those pairs.
# If unset, process all pairs (backwards compatibility).
INDICES_TO_PROCESS=()
if [[ -n "${PAIR_INDICES:-}" ]]; then
    IFS=',' read -ra INDICES_TO_PROCESS <<< "${PAIR_INDICES}"
else
    INDICES_TO_PROCESS=("${!SOURCE_PATHS[@]}")
fi

########################################
# Acquire overlap lock(s) so that manual triggers (docker exec) and
# cron-scheduled runs never race on the same progress file, gotohp
# state, or skip-unchanged state.
#
# When PAIR_INDICES is set (cron): original per-group behaviour —
# different groups can run concurrently, same group queues/skips.
#
# When PAIR_INDICES is unset (manual): lock each individual pair index
# being processed so a cron run targeting any of those pairs blocks
# and vice versa.
########################################
if [[ -n "${PAIR_INDICES:-}" ]]; then
    GROUP_HASH=$(printf '%s' "${PAIR_INDICES}" | md5sum | cut -d' ' -f1)
    LOCK_FILE="/tmp/schedule-group-${GROUP_HASH}.lock"

    case "${CRON_OVERLAP}" in
        SKIP)
            exec 9>"${LOCK_FILE}"
            if ! flock -n 9; then
                color yellow "Skipping — previous run of schedule group '${PAIR_INDICES}' is still active"
                exit 0
            fi
            ;;
        MULTITHREAD)
            color blue "Concurrent run of schedule group '${PAIR_INDICES}' starting (multithread mode)"
            ;;
        QUEUE|*)
            exec 9>"${LOCK_FILE}"
            if ! flock -n 9; then
                color blue "Waiting for previous run of schedule group '${PAIR_INDICES}' to finish…"
                flock 9
            fi
            ;;
    esac
else
    # Manual trigger: lock each pair index individually.
    # Pre-allocate fd 9 (which the cron path also uses) so downstream
    # code that references fd 9 works consistently.
    exec 9>/dev/null
    LOCK_FDS=()
    for idx in "${INDICES_TO_PROCESS[@]}"; do
        PAIR_LOCK="/tmp/schedule-group-$(printf '%s' "${idx}" | md5sum | cut -d' ' -f1).lock"
        case "${CRON_OVERLAP}" in
            SKIP)
                exec {pair_fd}>"${PAIR_LOCK}"
                if ! flock -n "${pair_fd}"; then
                    color yellow "Skipping — pair ${idx} is already being processed"
                    exec {pair_fd}>&-
                    for held_fd in "${LOCK_FDS[@]}"; do
                        exec {held_fd}>&-
                    done
                    exit 0
                fi
                LOCK_FDS+=("${pair_fd}")
                ;;
            MULTITHREAD)
                color blue "Concurrent run for pair ${idx} starting (multithread mode)"
                ;;
            QUEUE|*)
                exec {pair_fd}>"${PAIR_LOCK}"
                if ! flock -n "${pair_fd}"; then
                    color blue "Waiting for pair ${idx} to finish…"
                    flock "${pair_fd}"
                fi
                LOCK_FDS+=("${pair_fd}")
                ;;
        esac
    done
fi

for i in "${INDICES_TO_PROCESS[@]}"; do
    SOURCE="${SOURCE_PATHS[${i}]}"
    ALBUM="${ALBUM_NAMES[${i}]}"

    if [[ ! -e "${SOURCE}" ]]; then
        color yellow "Source path does not exist, skipping: ${SOURCE}"
        continue
    fi

    # Switch to the effective account for this pair (per-pair override > global)
    if ! switch_credential_for_pair "${i}"; then
        HAS_ERROR="TRUE"
        continue
    fi

    build_gotohp_flags "${i}"
    GOTOHP_EFFECTIVE_SKIP_UNCHANGED=$(echo "${GOTOHP_SKIP_UNCHANGED_LIST[${i}]:-${GOTOHP_SKIP_UNCHANGED}}" | tr '[:lower:]' '[:upper:]')

    # When not in recursive mode, gotohp only processes files directly inside
    # SOURCE (not in subdirectories).  Limit the pre-flight search depth to
    # match so we don't call gotohp on a directory that holds only subdirs.
    FIND_DEPTH_ARGS=()
    if [[ "${GOTOHP_EFFECTIVE_RECURSIVE}" != "TRUE" ]]; then
        FIND_DEPTH_ARGS=("-maxdepth" "1")
    fi

    build_find_prune_args "${GOTOHP_EFFECTIVE_RECURSIVE}" "${GOTOHP_EFFECTIVE_EXCLUDE}"
    if ! build_find_root_args "${SOURCE}" "${GOTOHP_EFFECTIVE_RECURSIVE}" "${GOTOHP_EFFECTIVE_INCLUDE}"; then
        color yellow "No included directories found in source path, skipping: ${SOURCE}"
        continue
    fi

    # Build a find name expression that mirrors gotohp's own extension filter.
    # When the filter is disabled, any regular file counts; otherwise only
    # known Google Photos media types are considered.  This prevents directories
    # containing solely non-media files (e.g. .DS_Store, desktop.ini) from
    # reaching gotohp, which would hang indefinitely on an empty upload queue.
    #
    # Extension list sourced from backend/upload.go:supportedFormats in
    # gotohp v0.7.0 (https://github.com/xob0t/gotohp).  Update here if the
    # GOTOHP_VERSION in the Dockerfile changes and gotohp adds new formats.
    FIND_NAME_ARGS=()
    if [[ "${GOTOHP_EFFECTIVE_DISABLE_FILTER}" != "TRUE" ]]; then
        FIND_NAME_ARGS=("(")
        _FIRST_EXT=true
        for _EXT in avif bmp gif heic heif ico jpg jpeg png tif tiff webp \
                    cr2 cr3 nef arw orf raf rw2 pef sr2 dng \
                    3gp 3g2 asf avi divx m2t m2ts m4v mkv mmv mod mov mp4 \
                    mpg mpeg mts tod wmv ts; do
            [[ "${_FIRST_EXT}" == "true" ]] || FIND_NAME_ARGS+=("-o")
            FIND_NAME_ARGS+=("-iname" "*.${_EXT}")
            _FIRST_EXT=false
        done
        FIND_NAME_ARGS+=(")")
    fi

    # Pre-flight check: distinguish "no files" from a real find failure so that
    # permission errors or unreadable mounts are not silently treated as empty.
    FIND_OUTPUT="$(find -- "${FIND_ROOT_ARGS[@]}" "${FIND_DEPTH_ARGS[@]}" "${FIND_PRUNE_ARGS[@]}" -type f "${FIND_NAME_ARGS[@]}" -print -quit 2>&1)"
    FIND_STATUS=$?
    if [[ ${FIND_STATUS} -ne 0 ]]; then
        color red "Error scanning source path (find failed), skipping: ${SOURCE}"
        color red "find output: ${FIND_OUTPUT}"
        HAS_ERROR="TRUE"
        continue
    fi
    if [[ -z "${FIND_OUTPUT}" ]]; then
        color yellow "No files found in source path, skipping: ${SOURCE}"
        continue
    fi

    SHOULD_TRACK_STATE="FALSE"
    CURRENT_FINGERPRINT=""
    CURRENT_STATE_FILE=""
    if [[ "${GOTOHP_EFFECTIVE_SKIP_UNCHANGED}" == "TRUE" ]]; then
        if [[ "${GOTOHP_EFFECTIVE_FORCE}" == "TRUE" ]]; then
            color yellow "Skip-unchanged disabled for this run because GOTOHP_FORCE is TRUE: ${SOURCE}"
        elif compute_tree_fingerprint "${SOURCE}" "${GOTOHP_EFFECTIVE_RECURSIVE}" "${GOTOHP_EFFECTIVE_EXCLUDE}" "${GOTOHP_EFFECTIVE_INCLUDE}"; then
            CURRENT_FINGERPRINT="${TREE_FINGERPRINT}"
            if build_pair_state_file \
                "${SOURCE}" \
                "${ALBUM}" \
                "${GOTOHP_EFFECTIVE_EMAIL:-}" \
                "${GOTOHP_EFFECTIVE_RECURSIVE}" \
                "${GOTOHP_EFFECTIVE_FORCE}" \
                "${GOTOHP_EFFECTIVE_DELETE}" \
                "${GOTOHP_EFFECTIVE_DISABLE_FILTER}" \
                "${GOTOHP_EFFECTIVE_DATE_FROM_FILENAME}" \
                "${GOTOHP_EFFECTIVE_EXCLUDE}" \
                "${GOTOHP_EFFECTIVE_INCLUDE}"; then
                CURRENT_STATE_FILE="${PAIR_STATE_FILE}"
                SHOULD_TRACK_STATE="TRUE"
                if [[ -f "${CURRENT_STATE_FILE}" ]]; then
                    IFS= read -r PREVIOUS_FINGERPRINT < "${CURRENT_STATE_FILE}" || PREVIOUS_FINGERPRINT=""
                    PREVIOUS_RUN_ID="$(sed -n 's/^RUN_ID=//p' "${CURRENT_STATE_FILE}" 2>/dev/null || true)"
                    if [[ "${PREVIOUS_FINGERPRINT}" == "${CURRENT_FINGERPRINT}" ]]; then
                        color green "Source tree unchanged since previous successful run (run ${PREVIOUS_RUN_ID:-unknown}), skipping gotohp: ${SOURCE}"
                        continue
                    fi
                fi
                color blue "Source tree changed or no previous clean state found: ${SOURCE}"
            else
                color red "Error building skip-unchanged state key, skipping: ${SOURCE}"
                HAS_ERROR="TRUE"
                continue
            fi
        else
            HAS_ERROR="TRUE"
            continue
        fi
    fi

    UPLOAD_FLAGS=("${GOTOHP_FLAGS[@]}")
    if [[ -n "${ALBUM}" ]]; then
        UPLOAD_FLAGS+=("--album" "${ALBUM}")
    fi

    color blue "Uploading $(color yellow "[${SOURCE}]") → album $(color yellow "[${ALBUM:-<library root>}]")"

    run_gotohp_upload_with_progress "${SOURCE}" "${UPLOAD_FLAGS[@]}"

    if [[ $? -ne 0 ]]; then
        color red "Upload failed for: ${SOURCE}"
        HAS_ERROR="TRUE"
    else
        color green "Upload complete: ${SOURCE}"
        if [[ "${SHOULD_TRACK_STATE}" == "TRUE" ]]; then
            if compute_tree_fingerprint "${SOURCE}" "${GOTOHP_EFFECTIVE_RECURSIVE}" "${GOTOHP_EFFECTIVE_EXCLUDE}" "${GOTOHP_EFFECTIVE_INCLUDE}"; then
                STATE_UPDATES+=("${CURRENT_STATE_FILE}" "${TREE_FINGERPRINT}")
            else
                HAS_ERROR="TRUE"
            fi
        fi
    fi
done

if [[ "${HAS_ERROR}" == "TRUE" ]]; then
    color red "One or more uploads failed at $(date +"%Y-%m-%d %H:%M:%S %Z")"
    exit 1
fi

for ((state_i = 0; state_i < ${#STATE_UPDATES[@]}; state_i += 2)); do
    if ! write_skip_unchanged_state "${STATE_UPDATES[${state_i}]}" "${STATE_UPDATES[$((state_i + 1))]}"; then
        color red "Failed to persist skip-unchanged state: ${STATE_UPDATES[${state_i}]}"
        exit 1
    fi
done

color green "All uploads completed successfully at $(date +"%Y-%m-%d %H:%M:%S %Z")"
