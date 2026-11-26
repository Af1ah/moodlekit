#!/usr/bin/env bash
# =============================================================================
# lib/common.sh — MoodleKit shared utilities
# =============================================================================
# Logging, colors, error handling, rollback stack, template renderer,
# password generation, lock file management.
# Source this file; do NOT execute directly.
# =============================================================================

# Guard against double-sourcing
[[ -n "${_MOODLEKIT_COMMON_LOADED:-}" ]] && return 0
_MOODLEKIT_COMMON_LOADED=1

# ERR traps must propagate into command functions. Without errtrace, a failure
# several functions deep can terminate the CLI before the registered rollback
# stack and operation journal are updated.
set -Eeuo pipefail

# ---------------------------------------------------------------------------
# Paths & version
# ---------------------------------------------------------------------------
MOODLEKIT_VERSION="${MOODLEKIT_VERSION:-2.0.0}"
MOODLEKIT_STATE_DIR="${MOODLEKIT_STATE_DIR:-/etc/moodlekit}"
MOODLEKIT_SITES_DIR="${MOODLEKIT_SITES_DIR:-${MOODLEKIT_STATE_DIR}/sites}"
MOODLEKIT_LOG_DIR="${MOODLEKIT_LOG_DIR:-/var/log/moodlekit}"
MOODLEKIT_BACKUP_DIR="${MOODLEKIT_BACKUP_DIR:-/var/backups/moodlekit}"
MOODLEKIT_OPT_DIR="${MOODLEKIT_OPT_DIR:-/opt/moodlekit}"

# Determine script root (where moodlekit binary lives)
MOODLEKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOODLEKIT_LIB="${MOODLEKIT_ROOT}/lib"
MOODLEKIT_CMD="${MOODLEKIT_ROOT}/commands"
MOODLEKIT_TPL="${MOODLEKIT_ROOT}/templates"

# shellcheck source=lib/vault.sh
[[ -f "${MOODLEKIT_LIB}/vault.sh" ]] && source "${MOODLEKIT_LIB}/vault.sh"
[[ -f "${MOODLEKIT_LIB}/state.sh" ]] && source "${MOODLEKIT_LIB}/state.sh"


# ---------------------------------------------------------------------------
# Colors (disabled when NO_COLOR is set or output is not a terminal)
# ---------------------------------------------------------------------------
_setup_colors() {
    if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
        C_RESET='\033[0m'
        C_BOLD='\033[1m'
        C_DIM='\033[2m'
        C_RED='\033[0;31m'
        C_GREEN='\033[0;32m'
        C_YELLOW='\033[0;33m'
        C_BLUE='\033[0;34m'
        C_MAGENTA='\033[0;35m'
        C_CYAN='\033[0;36m'
        C_WHITE='\033[0;37m'
        C_BOLD_GREEN='\033[1;32m'
        C_BOLD_YELLOW='\033[1;33m'
        C_BOLD_RED='\033[1;31m'
        C_BOLD_CYAN='\033[1;36m'
        C_BOLD_WHITE='\033[1;37m'
    else
        C_RESET='' C_BOLD='' C_DIM=''
        C_RED='' C_GREEN='' C_YELLOW='' C_BLUE=''
        C_MAGENTA='' C_CYAN='' C_WHITE=''
        C_BOLD_GREEN='' C_BOLD_YELLOW='' C_BOLD_RED=''
        C_BOLD_CYAN='' C_BOLD_WHITE=''
    fi
}
_setup_colors

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
# Log file — set by init_logging()
_LOG_FILE=""
_VERBOSE="${MOODLEKIT_VERBOSE:-0}"
_DRY_RUN="${MOODLEKIT_DRY_RUN:-0}"

init_logging() {
    local cmd="${1:-moodlekit}"
    mkdir -p "${MOODLEKIT_LOG_DIR}"
    _LOG_FILE="${MOODLEKIT_LOG_DIR}/${cmd}-$(date +%Y%m%d_%H%M%S).log"
    touch "${_LOG_FILE}"
    log_raw "=== MoodleKit v${MOODLEKIT_VERSION} — ${cmd} — $(date) ==="
}

log_raw() {
    [[ -n "${_LOG_FILE}" ]] && echo "$*" >> "${_LOG_FILE}" 2>/dev/null || true
}

log() {
    local msg="$*"
    echo -e "  ${C_DIM}${msg}${C_RESET}" | tee -a "${_LOG_FILE:-/dev/null}" 2>/dev/null || echo -e "  ${C_DIM}${msg}${C_RESET}"
}

info() {
    local msg="$*"
    echo -e "${C_BOLD_CYAN}ℹ${C_RESET}  ${msg}" | tee -a "${_LOG_FILE:-/dev/null}" 2>/dev/null || echo -e "${C_BOLD_CYAN}ℹ${C_RESET}  ${msg}"
}

ok() {
    local msg="$*"
    echo -e "${C_BOLD_GREEN}✓${C_RESET}  ${msg}" | tee -a "${_LOG_FILE:-/dev/null}" 2>/dev/null || echo -e "${C_BOLD_GREEN}✓${C_RESET}  ${msg}"
}

warn() {
    local msg="$*"
    echo -e "${C_BOLD_YELLOW}⚠${C_RESET}  ${msg}" | tee -a "${_LOG_FILE:-/dev/null}" 2>/dev/null || echo -e "${C_BOLD_YELLOW}⚠${C_RESET}  ${msg}"
}

err() {
    local msg="$*"
    echo -e "${C_BOLD_RED}✗${C_RESET}  ${msg}" >&2
    [[ -n "${_LOG_FILE}" ]] && echo "ERROR: ${msg}" >> "${_LOG_FILE}" 2>/dev/null || true
}

section() {
    local title="$*"
    local line
    line="$(printf '─%.0s' {1..60})"
    echo ""
    echo -e "${C_BOLD_WHITE}${line}${C_RESET}"
    echo -e "${C_BOLD_WHITE}  ${title}${C_RESET}"
    echo -e "${C_BOLD_WHITE}${line}${C_RESET}"
    log_raw ""
    log_raw "=== ${title} ==="
}

step() {
    local num="$1"; local total="$2"; local msg="$3"
    _CURRENT_STEP="[${num}/${total}] ${msg}"
    echo -e "\n${C_BOLD_CYAN}[${num}/${total}]${C_RESET} ${C_BOLD}${msg}${C_RESET}"
    log_raw "[${num}/${total}] ${msg}"
    if type state_operation_step &>/dev/null; then
        state_operation_step "${num}/${total} ${msg}" "running"
    fi
}

verbose() {
    [[ "${_VERBOSE}" == "1" ]] && log "$*" || true
}

dry_run_note() {
    [[ "${_DRY_RUN}" == "1" ]] && echo -e "  ${C_DIM}[DRY-RUN] would execute: $*${C_RESET}" || true
}

# ---------------------------------------------------------------------------
# Error handling + rollback stack
# ---------------------------------------------------------------------------
_ROLLBACK_STACK=()

# Register a cleanup command to run on failure (LIFO order)
register_rollback() {
    _ROLLBACK_STACK+=("$*")
}

# Execute all registered rollbacks in reverse order
run_rollbacks() {
    if [[ ${#_ROLLBACK_STACK[@]} -gt 0 ]]; then
        warn "Running cleanup/rollback actions..."
        local i
        for (( i=${#_ROLLBACK_STACK[@]}-1; i>=0; i-- )); do
            local cmd="${_ROLLBACK_STACK[$i]}"
            warn "  Rollback: ${cmd}"
            eval "${cmd}" 2>/dev/null || warn "  Rollback failed (continuing): ${cmd}"
        done
    fi
}

# Clear rollback stack (call on success)
clear_rollbacks() {
    _ROLLBACK_STACK=()
}

# ERR trap — logs line number and runs rollbacks
_err_handler() {
    local exit_code=$?
    local line_no="${1:-unknown}"
    if type spinner_stop &>/dev/null && [[ -n "${_SPINNER_PID:-}" ]]; then
        spinner_stop 1 "Operation stopped"
    fi
    if [[ -n "${_CURRENT_STEP:-}" ]]; then
        err "Failed during ${_CURRENT_STEP} (line ${line_no}, exit code ${exit_code})."
    else
        err "Command failed at line ${line_no} (exit code: ${exit_code})."
    fi
    [[ -n "${_LOG_FILE}" ]] && err "Full log: ${_LOG_FILE}"
    run_rollbacks
    if type state_operation_finish &>/dev/null; then
        state_operation_finish "failed" "Failed at line ${line_no} with exit code ${exit_code}"
    fi
    exit "${exit_code}"
}
trap '_err_handler ${LINENO}' ERR

_interrupt_handler() {
    echo "" >&2
    if type spinner_stop &>/dev/null && [[ -n "${_SPINNER_PID:-}" ]]; then
        spinner_stop 1 "Operation interrupted"
    fi
    warn "Operation interrupted by user. Cleaning up incomplete changes..."
    [[ -n "${_LOG_FILE:-}" ]] && warn "Partial-operation log: ${_LOG_FILE}"
    run_rollbacks
    if type state_operation_finish &>/dev/null; then
        state_operation_finish "cancelled" "Interrupted by user"
    fi
    exit 130
}
trap '_interrupt_handler' INT TERM

# ---------------------------------------------------------------------------
# Root check
# ---------------------------------------------------------------------------
require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        err "This command must be run as root (or with sudo)."
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# Lock file (single-instance enforcement)
# ---------------------------------------------------------------------------
_LOCK_FD=""
_LOCK_FILE=""

acquire_lock() {
    local name="${1:-moodlekit}"
    _LOCK_FILE="/run/lock/moodlekit-${name}.lock"
    mkdir -p /run/lock
    exec {_LOCK_FD}>"${_LOCK_FILE}"
    if ! flock -n "${_LOCK_FD}"; then
        err "Another moodlekit ${name} process is already running (${_LOCK_FILE})."
        err "If this is stale, delete ${_LOCK_FILE} and retry."
        exit 1
    fi
    register_rollback "flock -u ${_LOCK_FD} 2>/dev/null || true"
}

release_lock() {
    [[ -n "${_LOCK_FD}" ]] && flock -u "${_LOCK_FD}" 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Password generation
# ---------------------------------------------------------------------------
gen_password() {
    local length="${1:-24}"
    openssl rand -base64 48 | tr -d '/+=' | head -c "${length}"
}

gen_password_alnum() {
    local length="${1:-24}"
    openssl rand -base64 48 | tr -dc 'a-zA-Z0-9' | head -c "${length}"
}

# Apply production ownership/modes without making a Git checkout dirty.
# Moodle includes a small number of tracked executable files; a blanket 0644
# pass strips those mode bits and causes every later upgrade to be rejected.
normalize_moodle_code_permissions() {
    local moodle_dir="$1"
    chown -R root:www-data "${moodle_dir}"
    find "${moodle_dir}" -type d -exec chmod 755 {} +
    find "${moodle_dir}" -type f -exec chmod 644 {} +

    if [[ -d "${moodle_dir}/.git" ]] && command -v git &>/dev/null; then
        local entry mode path
        while IFS= read -r -d '' entry; do
            mode="${entry%% *}"
            path="${entry#*$'\t'}"
            [[ "${mode}" == "100755" ]] || continue
            [[ -f "${moodle_dir}/${path}" ]] && chmod 755 "${moodle_dir}/${path}"
        done < <(git -C "${moodle_dir}" ls-files --stage -z)
    fi
}

# ---------------------------------------------------------------------------
# Template renderer
# Replaces {{PLACEHOLDER}} tokens in a .tpl file
# Usage: render_template <template_file> [key=value ...]
# Outputs rendered content to stdout
# ---------------------------------------------------------------------------
render_template() {
    local tpl_file="$1"; shift
    local content
    content="$(cat "${tpl_file}")"

    # Apply each key=value substitution
    while [[ $# -gt 0 ]]; do
        local pair="$1"; shift
        local key="${pair%%=*}"
        local val="${pair#*=}"
        # Escape characters for sed
        val="${val//\\/\\\\}"
        val="${val//|/\\|}"
        val="${val//&/\\&}"
        val="${val//$'\n'/\\n}"
        content="$(echo "${content}" | sed "s|{{${key}}}|${val}|g")"
    done

    echo "${content}"
}

# Write rendered template to a file
render_template_to_file() {
    local tpl_file="$1"
    local out_file="$2"
    shift 2
    render_template "${tpl_file}" "$@" > "${out_file}"
}

# ---------------------------------------------------------------------------
# Moodle 4.x & 5.x/5.1+ File Architecture Resolution Helpers
# ---------------------------------------------------------------------------

# Resolves the path to version.php (supports 4.x root and 5.x / 5.1+ public/ layout)
find_moodle_version_file() {
    local moodle_dir="$1"
    if [[ -f "${moodle_dir}/version.php" ]]; then
        echo "${moodle_dir}/version.php"
    elif [[ -f "${moodle_dir}/public/version.php" ]]; then
        echo "${moodle_dir}/public/version.php"
    elif [[ -f "${moodle_dir}/admin/version.php" ]]; then
        echo "${moodle_dir}/admin/version.php"
    elif [[ -f "${moodle_dir}/lib/version.php" ]]; then
        echo "${moodle_dir}/lib/version.php"
    else
        echo ""
    fi
}

# Resolves the path to config.php (checks root and public/)
find_moodle_config_file() {
    local moodle_dir="$1"
    if [[ -f "${moodle_dir}/config.php" ]]; then
        echo "${moodle_dir}/config.php"
    elif [[ -f "${moodle_dir}/public/config.php" ]]; then
        echo "${moodle_dir}/public/config.php"
    else
        echo ""
    fi
}

# Resolves path to admin/cli directory (in both Moodle 4.x and 5.1+, CLI scripts remain in moodle/admin/cli/*.php)
find_moodle_admin_cli() {
    local moodle_dir="$1"
    if [[ -d "${moodle_dir}/admin/cli" ]]; then
        echo "${moodle_dir}/admin/cli"
    elif [[ -d "${moodle_dir}/public/admin/cli" ]]; then
        echo "${moodle_dir}/public/admin/cli"
    else
        echo "${moodle_dir}/admin/cli"
    fi
}

# Returns the document root (web-accessible directory for Nginx)
get_moodle_docroot() {
    local moodle_dir="$1"
    if [[ -d "${moodle_dir}/public" && (-f "${moodle_dir}/public/index.php" || -f "${moodle_dir}/public/version.php") ]]; then
        echo "${moodle_dir}/public"
    elif [[ -d "${moodle_dir}/public" ]]; then
        echo "${moodle_dir}/public"
    else
        echo "${moodle_dir}"
    fi
}

# Checks whether directory is a genuine Moodle root installation (supports 4.x and 5.x)
is_moodle_directory() {
    local moodle_dir="$1"
    [[ ! -d "${moodle_dir}" ]] && return 1
    
    # 1. STRICT EXCLUSION: Never treat plugin/theme/backup/temp subdirectories as Moodle roots
    if [[ "${moodle_dir}" =~ /(blocks|mod|theme|enrol|auth|filter|report|repository|local|dataformat|portfolio|webservice|question|availability|grade|message|media|cache|backup|payment)/ || \
          "${moodle_dir}" =~ (plugins/|aims-plugins|theme_|theme-|/theme$|_backup_|_old_|\.bak|/temp/|/tmp/) ]]; then
        return 1
    fi
    
    # 2. Check for config.php (root or public/) with Moodle config markers
    local cfgfile
    cfgfile="$(find_moodle_config_file "${moodle_dir}")"
    if [[ -n "${cfgfile}" && -f "${cfgfile}" ]]; then
        if grep -qE "(\\\$CFG->|setup\.php)" "${cfgfile}" 2>/dev/null; then
            return 0
        fi
    fi
    
    # 3. Check for core Moodle setup.php
    if [[ -f "${moodle_dir}/lib/setup.php" || -f "${moodle_dir}/public/lib/setup.php" ]]; then
        return 0
    fi
    
    # 4. Check for core Moodle version.php (must have $release = and NOT be a plugin)
    local vfile
    vfile="$(find_moodle_version_file "${moodle_dir}")"
    if [[ -n "${vfile}" && -f "${vfile}" ]]; then
        if grep -qE '^\$release\s*=' "${vfile}" 2>/dev/null && ! grep -qE '^\$plugin->' "${vfile}" 2>/dev/null; then
            return 0
        fi
    fi
    
    return 1
}

# Extracts release version string (e.g. "5.1", "5.2", "4.5")
detect_moodle_version_string() {
    local moodle_dir="$1"
    local vfile
    vfile="$(find_moodle_version_file "${moodle_dir}")"
    local release=""
    if [[ -n "${vfile}" && -f "${vfile}" ]]; then
        release="$(grep -E '^\$release\s*=' "${vfile}" 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1 || true)"
    fi
    if [[ -z "${release}" && -f "${moodle_dir}/composer.json" ]]; then
        release="$(grep -E '"version":' "${moodle_dir}/composer.json" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -1 || true)"
    fi
    if [[ -z "${release}" && -d "${moodle_dir}/public" ]]; then
        release="5.1"
    fi
    echo "${release:-4.5}"
}

# Returns: "4" or "5"
detect_moodle_major() {
    local moodle_dir="$1"
    local ver
    ver="$(detect_moodle_version_string "${moodle_dir}")"
    echo "${ver%%.*}"
}

# Returns 1 if Moodle 5.x / 5.1+, 0 otherwise
detect_is_moodle5() {
    local moodle_dir="$1"
    local ver
    ver="$(detect_moodle_version_string "${moodle_dir}")"
    local major="${ver%%.*}"
    if (( major >= 5 )) || [[ -d "${moodle_dir}/public" ]]; then
        echo "1"
    else
        echo "0"
    fi
}

# Convert a "major.minor" version string to the correct Moodle git branch name
moodle_version_to_branch() {
    local version="$1"
    local major="${version%%.*}"
    local minor="${version##*.}"
    minor="${minor%%.*}"
    local branch_num=$(( major * 100 + minor ))
    echo "MOODLE_${branch_num}_STABLE"
}

# Backward compatibility wrappers
detect_moodle_structure() {
    local moodle_dir="$1"
    if [[ -d "${moodle_dir}/public" ]]; then
        echo "public"
    else
        echo "traditional"
    fi
}

moodle_webroot() {
    get_moodle_docroot "$1"
}

moodle_admin_cli() {
    find_moodle_admin_cli "$1"
}

# Returns active/installed PHP version on the host (e.g. 8.4, 8.3)
get_installed_php_version() {
    if command -v php &>/dev/null; then
        local v
        v="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true)"
        if [[ -n "${v}" ]]; then
            echo "${v}"
            return 0
        fi
    fi
    local latest_dir
    latest_dir="$(find /etc/php -mindepth 1 -maxdepth 1 -type d 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | sort -V | tail -1 || true)"
    if [[ -n "${latest_dir}" ]]; then
        echo "${latest_dir}"
        return 0
    fi
    echo "8.4"
}

php_etc_dir() {
    echo "${MOODLEKIT_PHP_ETC_DIR:-/etc/php}"
}

php_run_dir() {
    echo "${MOODLEKIT_PHP_RUN_DIR:-/run/php}"
}

valid_php_version() {
    [[ "${1:-}" =~ ^[0-9]+\.[0-9]+$ ]]
}

php_cli_path() {
    local php_ver="$1"
    valid_php_version "${php_ver}" || return 1
    if [[ -x "/usr/bin/php${php_ver}" ]]; then
        echo "/usr/bin/php${php_ver}"
        return 0
    fi
    command -v "php${php_ver}" 2>/dev/null
}

php_fpm_bin() {
    local php_ver="$1"
    valid_php_version "${php_ver}" || return 1
    command -v "php-fpm${php_ver}" 2>/dev/null
}

php_fpm_service() {
    local php_ver="$1"
    valid_php_version "${php_ver}" || return 1
    echo "php${php_ver}-fpm"
}

php_fpm_pool_dir() {
    local php_ver="$1"
    valid_php_version "${php_ver}" || return 1
    echo "$(php_etc_dir)/${php_ver}/fpm/pool.d"
}

php_fpm_service_available() {
    local php_ver="$1"
    valid_php_version "${php_ver}" || return 1
    if command -v systemctl &>/dev/null && \
       systemctl list-unit-files "php${php_ver}-fpm.service" --no-legend 2>/dev/null | grep -q .; then
        return 0
    fi
    php_fpm_bin "${php_ver}" >/dev/null 2>&1
}

php_fpm_available() {
    local php_ver="$1"
    local pool_dir
    pool_dir="$(php_fpm_pool_dir "${php_ver}")" || return 1
    [[ -d "${pool_dir}" ]] || return 1
    php_fpm_service_available "${php_ver}"
}

_php_version_from_path() {
    echo "${1:-}" | grep -oE '/[0-9]+\.[0-9]+/fpm/|/php/[0-9]+\.[0-9]+/|php[0-9]+\.[0-9]+-fpm' | head -1 | grep -oE '[0-9]+\.[0-9]+' || true
}

detect_fpm_pool_conf() {
    local slug="$1"
    local php_ver="${2:-}"
    local php_root
    php_root="$(php_etc_dir)"
    local -a patterns=()
    if [[ -n "${php_ver}" ]]; then
        patterns+=(
            "${php_root}/${php_ver}/fpm/pool.d/${slug}.conf"
            "${php_root}/${php_ver}/fpm/pool.d/moodle_${slug}.conf"
        )
    fi
    patterns+=(
        "${php_root}"/*/fpm/pool.d/"${slug}.conf"
        "${php_root}"/*/fpm/pool.d/"moodle_${slug}.conf"
        "${php_root}"/*/fpm/pool.d/*"${slug}"*.conf
    )

    local pattern pool_conf
    for pattern in "${patterns[@]}"; do
        for pool_conf in ${pattern}; do
            [[ -f "${pool_conf}" ]] || continue
            echo "${pool_conf}"
            return 0
        done
    done
    return 1
}

detect_site_php_version() {
    local slug="$1"
    local moodle_dir="${2:-}"
    local preferred="${3:-${PHP_VERSION:-}}"
    local php_root run_root cfg_file version path
    php_root="$(php_etc_dir)"
    run_root="$(php_run_dir)"

    if [[ -n "${FPM_POOL_CONF:-}" && -f "${FPM_POOL_CONF}" ]]; then
        version="$(_php_version_from_path "${FPM_POOL_CONF}")"
        [[ -n "${version}" ]] && echo "${version}" && return 0
    fi

    path="$(detect_fpm_pool_conf "${slug}" "${preferred}" 2>/dev/null || true)"
    version="$(_php_version_from_path "${path}")"
    [[ -n "${version}" ]] && echo "${version}" && return 0

    for path in \
        "${run_root}"/php*-fpm-"${slug}.sock" \
        "${run_root}"/php*-fpm-moodle_"${slug}.sock"; do
        [[ -e "${path}" ]] || continue
        version="$(_php_version_from_path "${path}")"
        [[ -n "${version}" ]] && echo "${version}" && return 0
    done

    cfg_file="$(find_moodle_config_file "${moodle_dir:-${MOODLE_DIR:-}}" 2>/dev/null || true)"
    if [[ -n "${cfg_file}" && -f "${cfg_file}" ]]; then
        version="$(grep -E '\$CFG->pathtophp' "${cfg_file}" 2>/dev/null | grep -oE 'php[0-9]+\.[0-9]+' | head -1 | grep -oE '[0-9]+\.[0-9]+' || true)"
        [[ -n "${version}" ]] && echo "${version}" && return 0
    fi

    if valid_php_version "${preferred}" && { php_cli_path "${preferred}" >/dev/null 2>&1 || [[ -d "${php_root}/${preferred}" ]]; }; then
        echo "${preferred}"
        return 0
    fi

    version="$(get_installed_php_version)"
    [[ -n "${version}" ]] && echo "${version}" && return 0
    return 1
}

resolve_site_php_runtime() {
    local slug="$1"
    local moodle_dir="${2:-${MOODLE_DIR:-}}"
    local moodle_version="${3:-${MOODLE_VERSION:-}}"
    local preferred="${4:-${PHP_VERSION:-}}"
    local php_ver cli pool_dir pool_conf fpm_sock

    php_ver="$(detect_site_php_version "${slug}" "${moodle_dir}" "${preferred}" 2>/dev/null || true)"
    if ! valid_php_version "${php_ver}"; then
        err "Could not detect a PHP version for site '${slug}'."
        return 1
    fi
    if type validate_php_moodle_compat &>/dev/null && [[ -n "${moodle_version}" ]]; then
        validate_php_moodle_compat "${php_ver}" "${moodle_version}" || return 1
    fi

    cli="$(php_cli_path "${php_ver}" 2>/dev/null || true)"
    [[ -n "${cli}" && -x "${cli}" ]] || {
        err "PHP CLI for ${php_ver} is not installed."
        err "Expected /usr/bin/php${php_ver} or php${php_ver} in PATH."
        return 1
    }

    pool_dir="$(php_fpm_pool_dir "${php_ver}")"
    if [[ ! -d "${pool_dir}" ]]; then
        err "PHP-FPM ${php_ver} is not installed or its pool directory is missing."
        err "Expected: ${pool_dir}"
        return 1
    fi
    if ! php_fpm_service_available "${php_ver}"; then
        err "PHP-FPM service php${php_ver}-fpm.service was not found."
        err "Install php${php_ver}-fpm or re-run 'moodlekit bootstrap'."
        return 1
    fi

    pool_conf="$(detect_fpm_pool_conf "${slug}" "${php_ver}" 2>/dev/null || true)"
    [[ -n "${pool_conf}" ]] || pool_conf="${pool_dir}/${slug}.conf"
    fpm_sock="$(detect_fpm_socket "${slug}" "${php_ver}")"

    export PHP_VERSION="${php_ver}"
    export SITE_PHP_VERSION="${php_ver}"
    export SITE_PHP_CLI="${cli}"
    export SITE_FPM_SERVICE="php${php_ver}-fpm"
    export SITE_FPM_POOL_DIR="${pool_dir}"
    export SITE_FPM_POOL_CONF="${pool_conf}"
    export SITE_FPM_SOCK="${fpm_sock}"
    export FPM_POOL_CONF="${pool_conf}"
    export FPM_SOCK="${fpm_sock}"
}

# Dynamically detects the exact PHP-FPM socket path for a site on the filesystem
detect_fpm_socket() {
    local slug="$1"
    local php_ver="${2:-}"
    [[ -z "${php_ver}" ]] && php_ver="$(get_installed_php_version)"
    local run_root php_root
    run_root="$(php_run_dir)"
    php_root="$(php_etc_dir)"

    # 1. Check for active socket in /run/php matching this site
    local candidate_sock
    for candidate_sock in \
        "${run_root}/php${php_ver}-fpm-${slug}.sock" \
        "${run_root}/php${php_ver}-fpm-moodle_${slug}.sock" \
        "${run_root}/php*-fpm-${slug}.sock" \
        "${run_root}/php*-fpm-moodle_${slug}.sock"; do
        for s in ${candidate_sock}; do
            if [[ -S "${s}" || -e "${s}" ]]; then
                echo "${s}"
                return 0
            fi
        done
    done

    # 2. Check pool configuration files in /etc/php/*/fpm/pool.d/
    local pool_conf
    for pool_conf in \
        "${php_root}/${php_ver}/fpm/pool.d/${slug}.conf" \
        "${php_root}/${php_ver}/fpm/pool.d/moodle_${slug}.conf" \
        "${php_root}"/*/fpm/pool.d/*"${slug}"*.conf; do
        if [[ -f "${pool_conf}" ]]; then
            local listen_val
            listen_val="$(grep -E '^\s*listen\s*=' "${pool_conf}" 2>/dev/null | head -1 | cut -d'=' -f2 | tr -d ' ' || true)"
            if [[ -n "${listen_val}" ]]; then
                echo "${listen_val}"
                return 0
            fi
        fi
    done

    # Never reuse the general www pool socket here. Each Moodle tenant gets a
    # dedicated pool, and two FPM pools cannot listen on the same Unix socket.
    # Existing tenant sockets/configs were resolved above; a new tenant uses
    # the canonical slug-specific address below.
    echo "${run_root}/php${php_ver}-fpm-${slug}.sock"
}

# Dynamically detects whether a cron job is configured for a Moodle site
detect_moodle_cron() {
    local slug="$1"
    local moodle_dir="${2:-}"
    [[ -z "${moodle_dir}" ]] && moodle_dir="/var/www/moodle/${slug}"

    # 1. Check direct cron files in /etc/cron.d/
    local candidate
    for candidate in \
        "/etc/cron.d/moodle-${slug}" \
        "/etc/cron.d/moodlekit-${slug}" \
        "/etc/cron.d/moodle_${slug}" \
        "/etc/cron.d/${slug}"; do
        if [[ -f "${candidate}" ]]; then
            echo "${candidate}"
            return 0
        fi
    done

    # 2. Check all files in /etc/cron.d/ for reference to this site's cron.php or slug
    if [[ -d "/etc/cron.d" ]]; then
        local matched_file
        matched_file="$(grep -rnE "(${slug}/admin/cli/cron\.php|moodle-${slug})" /etc/cron.d/ 2>/dev/null | head -1 | cut -d: -f1 || true)"
        if [[ -n "${matched_file}" && -f "${matched_file}" ]]; then
            echo "${matched_file}"
            return 0
        fi
    fi

    # 3. Check user crontabs (www-data or root)
    if crontab -u www-data -l 2>/dev/null | grep -qE "(${slug}/admin/cli/cron\.php|moodle-${slug}|moodlekit-${slug})"; then
        echo "crontab:www-data"
        return 0
    fi
    if crontab -u root -l 2>/dev/null | grep -qE "(${slug}/admin/cli/cron\.php|moodle-${slug}|moodlekit-${slug})"; then
        echo "crontab:root"
        return 0
    fi

    # 4. Check systemd timers
    if command -v systemctl &>/dev/null; then
        if systemctl is-active --quiet "moodle-${slug}.timer" 2>/dev/null || systemctl is-active --quiet "moodlekit-${slug}.timer" 2>/dev/null; then
            echo "systemd:timer"
            return 0
        fi
    fi

    return 1
}

# ---------------------------------------------------------------------------
# Global & Site config helpers (Backed by Encrypted Binary Vault)
# ---------------------------------------------------------------------------
load_global_conf() {
    # Optional second argument selects the Redis fallback for callers that
    # discover existing services, without overriding saved configuration.
    local required="${1:-0}"
    if type vault_load_global &>/dev/null && vault_load_global; then
        return 0
    fi
    local conf="${MOODLEKIT_STATE_DIR}/global.conf"
    if [[ -f "${conf}" ]]; then
        # shellcheck source=/dev/null
        source "${conf}"
        return 0
    fi

    if [[ "${required}" == "1" ]]; then
        err "Global configuration not found in encrypted vault or ${conf}"
        err "Run 'moodlekit bootstrap' first."
        exit 1
    fi
    # Provide safe fallback defaults so status and diagnostic tools never crash
    BASE_DOMAIN="${BASE_DOMAIN:-}"
    PHP_VERSION="${PHP_VERSION:-8.4}"
    DB_TYPE="${DB_TYPE:-mariadb}"
    USE_REDIS="${USE_REDIS:-${2:-0}}"
    USE_MEMCACHED="${USE_MEMCACHED:-0}"
    return 0
}

load_site_conf() {
    local slug="$1"
    local required="${2:-1}"
    if type vault_load_site &>/dev/null && vault_load_site "${slug}"; then
        cache_current_site_state "${slug}"
        return 0
    fi
    local conf="${MOODLEKIT_SITES_DIR}/${slug}.conf"
    if [[ -f "${conf}" ]]; then
        # shellcheck source=/dev/null
        source "${conf}"
        cache_current_site_state "${slug}"
        return 0
    fi

    # Auto-resolve unmanaged/standalone on-disk installations
    local mdir=""
    if [[ -d "/var/www/moodle/${slug}" ]] && is_moodle_directory "/var/www/moodle/${slug}"; then
        mdir="/var/www/moodle/${slug}"
    elif [[ -d "/var/www/${slug}" ]] && is_moodle_directory "/var/www/${slug}"; then
        mdir="/var/www/${slug}"
    elif [[ -d "${slug}" ]] && is_moodle_directory "${slug}"; then
        mdir="${slug}"
    fi

    if [[ -n "${mdir}" ]]; then
        local cfg_file
        cfg_file="$(find_moodle_config_file "${mdir}")"
        if [[ -n "${cfg_file}" && -f "${cfg_file}" ]]; then
            local cfg_wwwroot cfg_dataroot cfg_dbtype cfg_dbname cfg_dbuser cfg_dbpass cfg_prefix
            cfg_wwwroot="$(grep -E "^\s*\\\$CFG->wwwroot\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || true)"
            [[ -z "${cfg_wwwroot}" ]] && cfg_wwwroot="$(grep -E '^\s*\$CFG->wwwroot\s*=' "${cfg_file}" 2>/dev/null | head -1 | cut -d'"' -f2 || true)"

            cfg_dataroot="$(grep -E "^\s*\\\$CFG->dataroot\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || true)"
            [[ -z "${cfg_dataroot}" ]] && cfg_dataroot="$(grep -E '^\s*\$CFG->dataroot\s*=' "${cfg_file}" 2>/dev/null | head -1 | cut -d'"' -f2 || true)"

            cfg_dbtype="$(grep -E "^\s*\\\$CFG->dbtype\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || true)"
            [[ -z "${cfg_dbtype}" ]] && cfg_dbtype="$(grep -E '^\s*\$CFG->dbtype\s*=' "${cfg_file}" 2>/dev/null | head -1 | cut -d'"' -f2 || echo "mariadb")"

            cfg_dbname="$(grep -E "^\s*\\\$CFG->dbname\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || true)"
            [[ -z "${cfg_dbname}" ]] && cfg_dbname="$(grep -E '^\s*\$CFG->dbname\s*=' "${cfg_file}" 2>/dev/null | head -1 | cut -d'"' -f2 || true)"

            cfg_dbuser="$(grep -E "^\s*\\\$CFG->dbuser\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || true)"
            [[ -z "${cfg_dbuser}" ]] && cfg_dbuser="$(grep -E '^\s*\$CFG->dbuser\s*=' "${cfg_file}" 2>/dev/null | head -1 | cut -d'"' -f2 || true)"

            cfg_dbpass="$(grep -E "^\s*\\\$CFG->dbpass\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || true)"
            [[ -z "${cfg_dbpass}" ]] && cfg_dbpass="$(grep -E '^\s*\$CFG->dbpass\s*=' "${cfg_file}" 2>/dev/null | head -1 | cut -d'"' -f2 || true)"

            cfg_prefix="$(grep -E "^\s*\\\$CFG->prefix\s*=" "${cfg_file}" 2>/dev/null | head -1 | cut -d"'" -f2 || echo "mdl_")"

            export SLUG="${slug}"
            export DOMAIN="$(echo "${cfg_wwwroot}" | sed -E 's|https?://||; s|/.*||')"
            [[ -z "${DOMAIN}" ]] && export DOMAIN="${slug}"
            export MOODLE_DIR="${mdir}"
            export MOODLEDATA_DIR="${cfg_dataroot:-/var/moodledata/${slug}}"
            export DB_TYPE="${cfg_dbtype:-mariadb}"
            export DB_NAME="${cfg_dbname}"
            export DB_USER="${cfg_dbuser}"
            export DB_PASS="${cfg_dbpass}"
            export DB_PREFIX="${cfg_prefix:-mdl_}"
            export MOODLE_VERSION="$(detect_moodle_version_string "${mdir}")"
            export IS_MOODLE5="$(detect_is_moodle5 "${mdir}")"
            export SITE_TYPE="standalone"
            export PHP_VERSION="$(detect_site_php_version "${slug}" "${mdir}" "${PHP_VERSION:-}" 2>/dev/null || true)"
            [[ -n "${PHP_VERSION}" ]] || export PHP_VERSION="$(get_installed_php_version)"
            export NGINX_CONF="/etc/nginx/sites-available/moodle-${slug}"
            export FPM_POOL_CONF="$(php_fpm_pool_dir "${PHP_VERSION}")/moodle_${slug}.conf"
            cache_current_site_state "${slug}"
            return 0
        fi
    fi

    if [[ "${required}" == "1" ]]; then
        err "Site config not found for '${slug}' in encrypted vault or ${conf}"
        local avail
        avail="$(list_site_slugs | tr '\n' ' ')"
        [[ -n "${avail}" ]] && err "Available sites: ${avail}"
        exit 1
    fi
    export SLUG="${slug}"
    export DOMAIN="${slug}"
    export MOODLE_DIR="/var/www/moodle/${slug}"
    export MOODLEDATA_DIR="/var/moodledata/${slug}"
    export DB_TYPE="mariadb"
    export DB_NAME="moodle_${slug}"
    export DB_USER="moodle_${slug}"
    export DB_PASS=""
    export DB_PREFIX="mdl_"
    export PHP_VERSION="$(detect_site_php_version "${slug}" "${MOODLE_DIR}" "${PHP_VERSION:-}" 2>/dev/null || true)"
    [[ -n "${PHP_VERSION}" ]] || export PHP_VERSION="$(get_installed_php_version)"
    export MOODLE_VERSION="4.5"
    export IS_MOODLE5="0"
    export SITE_TYPE="standalone"
    export NGINX_CONF="/etc/nginx/sites-available/moodle-${slug}"
    export FPM_POOL_CONF="$(php_fpm_pool_dir "${PHP_VERSION}")/moodle_${slug}.conf"
    return 0
}

cache_current_site_state() {
    local slug="$1"
    type state_site_upsert &>/dev/null || return 0
    local cache_json
    cache_json="$(jq -nc \
        --arg slug "${slug}" \
        --arg domain "${DOMAIN:-}" \
        --arg moodle_dir "${MOODLE_DIR:-}" \
        --arg moodledata_dir "${MOODLEDATA_DIR:-}" \
        --arg db_type "${DB_TYPE:-}" \
        --arg db_name "${DB_NAME:-}" \
        --arg php_version "${PHP_VERSION:-}" \
        --arg moodle_version "${MOODLE_VERSION:-}" \
        --argjson is_moodle5 "${IS_MOODLE5:-0}" \
        '{slug:$slug,domain:$domain,moodle_dir:$moodle_dir,moodledata_dir:$moodledata_dir,db_type:$db_type,db_name:$db_name,php_version:$php_version,moodle_version:$moodle_version,is_moodle5:$is_moodle5}')"
    state_site_upsert "${cache_json}"
}

list_site_slugs() {
    local -a slugs=()
    if type vault_slist &>/dev/null; then
        mapfile -t slugs < <(vault_slist 2>/dev/null)
    fi
    if [[ -d "${MOODLEKIT_SITES_DIR}" ]]; then
        while IFS= read -r f; do
            [[ -n "${f}" ]] && slugs+=("$(basename "${f}" .conf)")
        done < <(find "${MOODLEKIT_SITES_DIR}" -maxdepth 1 -name '*.conf' -type f 2>/dev/null)
    fi
    while IFS= read -r udir; do
        [[ -n "${udir}" ]] && slugs+=("$(basename "${udir}")")
    done < <(find_moodle_installations 2>/dev/null)

    if [[ ${#slugs[@]} -gt 0 ]]; then
        printf '%s\n' "${slugs[@]}" | sort -u
    fi
}

list_removable_slugs() {
    list_site_slugs
}

site_exists() {
    local slug="$1"
    if type vault_site_exists &>/dev/null && vault_site_exists "${slug}"; then
        return 0
    fi
    if [[ -f "${MOODLEKIT_SITES_DIR}/${slug}.conf" ]]; then
        return 0
    fi
    if [[ -d "/var/www/moodle/${slug}" ]] && is_moodle_directory "/var/www/moodle/${slug}"; then
        return 0
    fi
    if [[ -d "/var/www/${slug}" ]] && is_moodle_directory "/var/www/${slug}"; then
        return 0
    fi
    if [[ -d "${slug}" ]] && is_moodle_directory "${slug}"; then
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# Moodle Site Discovery (Auto-detect standalone & unmanaged Moodle sites)
# ---------------------------------------------------------------------------
find_moodle_installations() {
    local search_dirs=("/var/www" "/home" "/opt/moodle" "/opt/www" "/var/www/vhosts")
    local found_dirs=()

    for base in "${search_dirs[@]}"; do
        [[ -d "${base}" ]] || continue

        # 1. Discover sites by config.php
        while IFS= read -r cfile; do
            local cdir
            cdir="$(dirname "${cfile}")"
            if [[ "$(basename "${cdir}")" == "public" && -d "$(dirname "${cdir}")" ]]; then
                cdir="$(dirname "${cdir}")"
            fi
            if is_moodle_directory "${cdir}"; then
                found_dirs+=("${cdir}")
            fi
        done < <(find "${base}" -maxdepth 4 -name "config.php" \
            -not -path "*/node_modules/*" \
            -not -path "*/vendor/*" \
            -not -path "*/cache/*" \
            -not -path "*/localcache/*" \
            -not -path "*/sessions/*" \
            -not -path "*/temp/*" \
            -not -path "*plugins*" \
            -not -path "*_backup_*" \
            -not -path "*_old_*" 2>/dev/null)

        # 2. Discover sites by core lib/setup.php
        while IFS= read -r sfile; do
            local libdir="$(dirname "${sfile}")"
            local sdir="$(dirname "${libdir}")"
            if [[ "$(basename "${sdir}")" == "public" && -d "$(dirname "${sdir}")" ]]; then
                sdir="$(dirname "${sdir}")"
            fi
            if is_moodle_directory "${sdir}"; then
                found_dirs+=("${sdir}")
            fi
        done < <(find "${base}" -maxdepth 4 -path "*/lib/setup.php" \
            -not -path "*/node_modules/*" \
            -not -path "*/vendor/*" \
            -not -path "*plugins*" \
            -not -path "*_backup_*" \
            -not -path "*_old_*" 2>/dev/null)
    done

    # Print unique directories
    if [[ ${#found_dirs[@]} -gt 0 ]]; then
        printf '%s\n' "${found_dirs[@]}" | sort -u
    fi
}


# ---------------------------------------------------------------------------
# Slug validation
# ---------------------------------------------------------------------------
validate_slug() {
    local slug="$1"
    if [[ ! "${slug}" =~ ^[a-z][a-z0-9-]{2,19}$ ]]; then
        err "Invalid slug '${slug}'."
        err "Slugs must: start with a letter, be 3–20 chars, only contain [a-z0-9-]"
        return 1
    fi
}

validate_domain() {
    local domain="$1"
    if (( ${#domain} > 253 )) || \
       [[ ! "${domain}" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)*[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]; then
        err "Invalid domain '${domain}'."
        err "Use a hostname only (for example lms.example.com or lms.local); URLs, ports, spaces, and malformed labels are not allowed."
        return 1
    fi
}

site_slug_for_domain() {
    local wanted="$1" slug site_json stored_domain
    while IFS= read -r slug; do
        [[ -n "${slug}" ]] || continue
        site_json="$(vault_sget "${slug}" 2>/dev/null || true)"
        [[ -n "${site_json}" ]] || continue
        stored_domain="$(jq -r '.domain // empty' <<< "${site_json}" 2>/dev/null || true)"
        if [[ "${stored_domain,,}" == "${wanted,,}" ]]; then
            echo "${slug}"
            return 0
        fi
    done < <(list_site_slugs 2>/dev/null)
    return 1
}

# ---------------------------------------------------------------------------
# Service management helpers
# ---------------------------------------------------------------------------
reload_nginx() {
    if [[ "${_DRY_RUN}" == "1" ]]; then
        dry_run_note "nginx -t && systemctl reload nginx"
        return 0
    fi
    nginx -t 2>&1 | tee -a "${_LOG_FILE:-/dev/null}"
    systemctl reload nginx
    ok "Nginx reloaded"
}

reload_fpm() {
    local php_ver="${1:-}"
    if [[ -n "${php_ver}" ]]; then
        local svc="php${php_ver}-fpm"
    else
        # Find installed php-fpm service
        local svc
        svc="$(systemctl list-units --type=service --state=running | grep -oE 'php[0-9.]+\-fpm' | head -1)"
    fi
    if [[ "${_DRY_RUN}" == "1" ]]; then
        dry_run_note "systemctl reload ${svc}"
        return 0
    fi

    local fpm_bin="php-fpm${php_ver}"
    if [[ -n "${php_ver}" ]] && command -v "${fpm_bin}" &>/dev/null; then
        local config_test_output
        if ! config_test_output="$("${fpm_bin}" -t 2>&1)"; then
            err "PHP-FPM ${php_ver} configuration test failed; service was not reloaded."
            echo "${config_test_output}" | tee -a "${_LOG_FILE:-/dev/null}" >&2
            err "Inspect pool files in /etc/php/${php_ver}/fpm/pool.d/"
            return 1
        fi
    fi

    if systemctl is-active --quiet "${svc}"; then
        systemctl reload "${svc}"
    else
        warn "${svc} is not active; starting it after configuration validation."
        systemctl reset-failed "${svc}" 2>/dev/null || true
        systemctl start "${svc}"
    fi
    ok "PHP-FPM reloaded (${svc})"
}

wait_for_fpm_socket() {
    local socket="$1"
    local timeout="${2:-30}"
    local elapsed=0
    while [[ ! -S "${socket}" ]]; do
        sleep 1
        elapsed=$(( elapsed + 1 ))
        if (( elapsed >= timeout )); then
            err "PHP-FPM socket did not appear within ${timeout}s: ${socket}"
            return 1
        fi
    done
    ok "FPM socket ready: ${socket}"
}

# ---------------------------------------------------------------------------
# Disk space check
# ---------------------------------------------------------------------------
check_disk_space() {
    local path="$1"
    local required_gb="${2:-5}"
    local avail_kb
    avail_kb="$(df -k --output=avail "${path}" 2>/dev/null | tail -1)"
    local avail_gb=$(( avail_kb / 1024 / 1024 ))
    if (( avail_gb < required_gb )); then
        err "Insufficient disk space at ${path}: ${avail_gb}GB available, ${required_gb}GB required."
        return 1
    fi
    verbose "Disk space OK at ${path}: ${avail_gb}GB available"
}

# ---------------------------------------------------------------------------
# Site-operation safety helpers
# ---------------------------------------------------------------------------
validate_site_runtime() {
    local slug="$1"
    local missing=()
    [[ -n "${MOODLE_DIR:-}" ]] || missing+=("Moodle directory")
    [[ -n "${MOODLEDATA_DIR:-}" ]] || missing+=("moodledata directory")
    [[ -n "${DB_TYPE:-}" ]] || missing+=("database type")
    [[ -n "${DB_NAME:-}" ]] || missing+=("database name")
    [[ -n "${DB_USER:-}" ]] || missing+=("database user")
    [[ -n "${PHP_VERSION:-}" ]] || missing+=("PHP version")
    if [[ ${#missing[@]} -gt 0 ]]; then
        err "Cannot safely operate on '${slug}': required site state is incomplete."
        err "Missing: ${missing[*]}"
        return 1
    fi
    case "${DB_TYPE}" in
        postgres|mariadb|mysql) ;;
        *) err "Unsupported database type '${DB_TYPE}' for '${slug}'."; return 1 ;;
    esac
    [[ "${DB_NAME}" =~ ^[a-zA-Z0-9_]+$ ]] || { err "Unsafe database name in site state: ${DB_NAME}"; return 1; }
    [[ "${DB_USER}" =~ ^[a-zA-Z0-9_]+$ ]] || { err "Unsafe database user in site state: ${DB_USER}"; return 1; }
    [[ -d "${MOODLE_DIR}" ]] || { err "Moodle directory does not exist: ${MOODLE_DIR}"; return 1; }
    php_cli_path "${PHP_VERSION}" >/dev/null 2>&1 || { err "PHP CLI not found for PHP ${PHP_VERSION}."; return 1; }
}

validate_backup_bundle() {
    local backup_path="$1"
    local output
    if ! output="$(python3 "${MOODLEKIT_LIB}/safety.py" validate-backup "${backup_path}" 2>&1)"; then
        err "${output}"
        err "Restore stopped before changing the database or filesystem."
        return 1
    fi
    info "Backup integrity and archive paths verified."
    verbose "Backup validation: ${output}"
}

dump_site_database() {
    local output_file="$1"
    case "${DB_TYPE}" in
        postgres) db_pg_dump "${DB_NAME}" "${DB_USER}" "${DB_PASS}" "${output_file}" ;;
        mariadb)  db_maria_dump "${DB_NAME}" "${DB_USER}" "${DB_PASS}" "${output_file}" ;;
        mysql)    db_mysql_dump "${DB_NAME}" "${DB_USER}" "${DB_PASS}" "${output_file}" ;;
        *) err "Unsupported database type '${DB_TYPE}'."; return 1 ;;
    esac
    [[ -s "${output_file}" ]] || { err "Database safety dump is empty: ${output_file}"; return 1; }
    gzip -t "${output_file}"
}

enable_moodle_maintenance() {
    local admin_cli="$1" php_version="$2"
    local maintenance_php="${admin_cli}/maintenance.php"
    [[ -f "${maintenance_php}" ]] || { err "Maintenance CLI not found: ${maintenance_php}"; return 1; }
    sudo -u www-data "/usr/bin/php${php_version}" "${maintenance_php}" --enable >> "${_LOG_FILE}" 2>&1
    register_rollback "rollback_moodle_maintenance '${admin_cli}' '${php_version}'"
    ok "Maintenance mode enabled and verified by CLI"
}

rollback_moodle_maintenance() {
    local admin_cli="$1" php_version="$2"
    if [[ "${MOODLEKIT_KEEP_MAINTENANCE_ON_FAILURE:-0}" == "1" ]]; then
        warn "Maintenance mode remains enabled because the database upgrade did not complete safely."
        return 0
    fi
    disable_moodle_maintenance "${admin_cli}" "${php_version}"
}

disable_moodle_maintenance() {
    local admin_cli="$1" php_version="$2"
    local maintenance_php="${admin_cli}/maintenance.php"
    [[ -f "${maintenance_php}" ]] || return 0
    sudo -u www-data "/usr/bin/php${php_version}" "${maintenance_php}" --disable >> "${_LOG_FILE}" 2>&1 || true
}

# ---------------------------------------------------------------------------
# Miscellaneous
# ---------------------------------------------------------------------------
confirm_destructive() {
    local prompt="$1"
    local confirm_word="${2:-yes}"
    if [[ "${_DRY_RUN}" == "1" ]]; then
        dry_run_note "Would prompt: ${prompt}"
        return 0
    fi
    echo -e "${C_BOLD_RED}${prompt}${C_RESET}"
    info "Press Ctrl+C to cancel."
    while true; do
        echo -n "Type '${confirm_word}' to confirm: "
        local input
        read -r input
        if [[ "${input}" == "${confirm_word}" ]]; then
            return 0
        fi
        warn "Confirmation did not match. Expected '${confirm_word}', but received '${input:-<empty>}'."
        info "Nothing has been deleted. Please try again."
    done
}

# Print a nice summary box
print_box() {
    local title="$1"; shift
    local width=60
    local line
    line="$(printf '═%.0s' $(seq 1 $width))"
    echo ""
    echo -e "${C_BOLD_CYAN}╔${line}╗${C_RESET}"
    echo -e "${C_BOLD_CYAN}║${C_RESET}  ${C_BOLD}${title}$(printf ' %.0s' $(seq 1 $(( width - ${#title} - 2 ))))${C_RESET}${C_BOLD_CYAN}║${C_RESET}"
    echo -e "${C_BOLD_CYAN}╠${line}╣${C_RESET}"
    while [[ $# -gt 0 ]]; do
        local line_content="$1"; shift
        local pad=$(( width - ${#line_content} - 2 ))
        echo -e "${C_BOLD_CYAN}║${C_RESET}  ${line_content}$(printf ' %.0s' $(seq 1 $pad))${C_BOLD_CYAN}║${C_RESET}"
    done
    echo -e "${C_BOLD_CYAN}╚${line}╝${C_RESET}"
}

# Human-readable byte size
human_size() {
    local bytes="$1"
    if (( bytes >= 1073741824 )); then
        echo "$(( bytes / 1073741824 ))GB"
    elif (( bytes >= 1048576 )); then
        echo "$(( bytes / 1048576 ))MB"
    elif (( bytes >= 1024 )); then
        echo "$(( bytes / 1024 ))KB"
    else
        echo "${bytes}B"
    fi
}

# ---------------------------------------------------------------------------
# Timezone Management & Interactive Configuration
# ---------------------------------------------------------------------------
get_system_timezone() {
    local tz=""
    if command -v timedatectl &>/dev/null; then
        tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    fi
    if [[ -z "${tz}" && -f "/etc/timezone" ]]; then
        tz="$(cat /etc/timezone 2>/dev/null | tr -d ' \n\r' || true)"
    fi
    if [[ -z "${tz}" && -L "/etc/localtime" ]]; then
        tz="$(readlink /etc/localtime 2>/dev/null | sed -E 's|.*/zoneinfo/||' || true)"
    fi
    echo "${tz:-UTC}"
}

configure_system_timezone() {
    local force_prompt="${1:-0}"
    local current_tz
    current_tz="$(get_system_timezone)"
    
    local target_tz="${current_tz}"
    
    if is_interactive && { [[ "${force_prompt}" == "1" ]] || [[ "${current_tz}" == "Etc/UTC" || "${current_tz}" == "UTC" || -z "${current_tz}" ]]; }; then
        info "System Timezone Configuration (Current: ${current_tz})"
        local tz_choice=""
        select_one tz_choice "Select system timezone:" \
            "Asia/Kolkata (IST, UTC+05:30) [Recommended]" \
            "UTC (Coordinated Universal Time)" \
            "Asia/Dubai (GST, UTC+04:00)" \
            "Asia/Singapore (SGT, UTC+08:00)" \
            "Asia/Riyadh (AST, UTC+03:00)" \
            "Europe/London (GMT/BST, UTC+00:00)" \
            "America/New_York (EST/EDT, UTC-05:00)" \
            "Keep Current (${current_tz})" \
            "Enter custom timezone string"
            
        case "${tz_choice}" in
            *"Asia/Kolkata"*) target_tz="Asia/Kolkata" ;;
            *"UTC ("*) target_tz="UTC" ;;
            *"Asia/Dubai"*) target_tz="Asia/Dubai" ;;
            *"Asia/Singapore"*) target_tz="Asia/Singapore" ;;
            *"Asia/Riyadh"*) target_tz="Asia/Riyadh" ;;
            *"Europe/London"*) target_tz="Europe/London" ;;
            *"America/New_York"*) target_tz="America/New_York" ;;
            *"Keep Current"*) target_tz="${current_tz}" ;;
            *"Enter custom"*)
                input_text target_tz "Enter IANA timezone (e.g. Europe/Berlin, Asia/Kolkata)" "${current_tz}" '^[A-Za-z0-9_\+\/-]+$' "Valid timezone format required"
                ;;
        esac
    fi
    
    # Apply timezone if changed or requested
    if [[ -n "${target_tz}" ]]; then
        if command -v timedatectl &>/dev/null; then
            timedatectl set-timezone "${target_tz}" 2>/dev/null || true
        elif [[ -f "/usr/share/zoneinfo/${target_tz}" ]]; then
            ln -sf "/usr/share/zoneinfo/${target_tz}" /etc/localtime
            echo "${target_tz}" > /etc/timezone 2>/dev/null || true
        fi
        
        # Update PHP INI date.timezone across all PHP versions
        for php_ini in /etc/php/*/cli/php.ini /etc/php/*/fpm/php.ini; do
            if [[ -f "${php_ini}" ]]; then
                sed -i "s|^;\?date\.timezone\s*=.*|date.timezone = ${target_tz}|" "${php_ini}" 2>/dev/null || true
            fi
        done
        
        vault_gset "timezone" "${target_tz}" 2>/dev/null || true
        ok "System & PHP timezone configured: ${target_tz}"
    fi
    
    export SYSTEM_TIMEZONE="${target_tz}"
    return 0
}

# ---------------------------------------------------------------------------
# TLS / SSL Self-Signed Fallback
# ---------------------------------------------------------------------------
generate_self_signed_fallback() {
    local domain="$1"
    local nginx_conf="$2"
    
    local ssl_dir="/etc/ssl/moodlekit/${domain}"
    mkdir -p "${ssl_dir}"
    
    if [[ ! -f "${ssl_dir}/fullchain.pem" ]]; then
        info "Generating self-signed certificate for ${domain}..."
        openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
            -keyout "${ssl_dir}/privkey.pem" \
            -out "${ssl_dir}/fullchain.pem" \
            -subj "/CN=${domain}" >/dev/null 2>&1
    fi
    
    # Patch Nginx config to point to self-signed certs instead of Let's Encrypt
    sed -i "s|/etc/letsencrypt/live/${domain}/fullchain.pem|${ssl_dir}/fullchain.pem|g" "${nginx_conf}"
    sed -i "s|/etc/letsencrypt/live/${domain}/privkey.pem|${ssl_dir}/privkey.pem|g" "${nginx_conf}"
    sed -i "s|ssl_trusted_certificate.*||g" "${nginx_conf}"
    # OCSP stapling requires an issuer chain and is not applicable to a
    # self-signed origin certificate (including Cloudflare Full mode).
    sed -i '/^[[:space:]]*ssl_stapling\(_verify\)\?[[:space:]]/d' "${nginx_conf}"
    
    warn "Self-signed fallback applied. Nginx is using port 443 with self-signed cert."
    warn "If using Cloudflare, ensure SSL/TLS encryption mode is set to 'Full' (not 'Strict')."
}
