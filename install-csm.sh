#!/usr/bin/env bash
# =============================================================================
# install-csm.sh - Container Stack Manager Installer
# =============================================================================

set -euo pipefail

# =============================================================================
# INSTALL SCRIPT OPERATIONS
# =============================================================================

# This script installs CSM by:
# - Validating access and detecting package manager
# - Installing container runtime if needed
# - Setting up directories, files, and symlinks

# =============================================================================
# ENSURE SCRIPT NOT SOURCED
# =============================================================================

# Enforce Bash; define script path/file on first run
if [[ -n "${BASH_VERSION:-}" ]]; then
    script_path="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" || echo "${BASH_SOURCE[0]}")")" && pwd)"
    script_file="$(basename "${BASH_SOURCE[0]}")"
    readonly script_path script_file
else
    echo "ERROR: This installer must be executed with Bash." >&2
    echo "Run: bash ${0}  (or ./${0})" >&2
    exit 1
fi

# =============================================================================
# GLOBAL INSTALLATION VARIABLES, SET TO "1" VIA COMMAND OPTIONS
# =============================================================================

# If install-csm.sh was downloaded standalone, bootstrap it from the core repo instead — GitLab then GitHub.
if [[ -f "${script_path}/VERSION" ]]; then
    csm_version="$(<"${script_path}/VERSION")"
else
    csm_version="$(
        curl -fsSL --max-time 15 \
            "https://gitlab.com/techtinker/container-stack-manager/-/raw/main/VERSION" 2>/dev/null \
        || curl -fsSL --max-time 15 \
            "https://raw.githubusercontent.com/techtinker-homelab/container-stack-manager/main/VERSION" 2>/dev/null \
        || true
    )"
    csm_version="${csm_version:-unknown}"
fi

# Install operation flags
dry_run="${DRY_RUN:-0}"
csm_debug="${CSM_DEBUG:-0}"
forced_mode=0
group_membership_added=0   # set to 1 when this run adds the user to the runtime group
core_file_stale=0          # set to 1 when csm.sh could not be refreshed and the cached copy is all there is
system_mode=0
remove_mode=0
update_mode=0
migrate_mode=0
# Set by --system ("1") or --user ("0"); empty means config/auto-detect decides.
system_mode_forced=""

# Resolve target user's home; getent is Linux-only, fall back to ~user then $HOME.
target_user="${SUDO_USER:-$(id -un)}"
if command -v getent >/dev/null 2>&1; then
    user_home="$(getent passwd "$target_user" | cut -d: -f6)"
elif [[ "$target_user" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]]; then
    # Username validated above, so tilde expansion via eval is safe here.
    user_home="$(eval echo "~$target_user" 2>/dev/null)"
fi
user_home="${user_home:-$HOME}"

# =============================================================================
# REQUIRED SETUP VARIABLE VALUES
# =============================================================================

# Echoes the CSM_DIR of an existing install, found through the csm command link; nothing when
# none is linked. --user/--system limit the search to that tier's link.
_discover_csm_dir() {
    local link target
    local -a links=("${user_home}/.local/bin/csm" "/usr/local/bin/csm")
    case "${system_mode_forced:-}" in
        0) links=("${user_home}/.local/bin/csm") ;;
        1) links=("/usr/local/bin/csm") ;;
    esac
    for link in "${links[@]}"; do
        [[ -L "$link" ]] || continue
        target="$(readlink -f "$link" 2>/dev/null)" || continue
        if [[ "$target" == */.configs/csm.sh && -f "$target" ]]; then
            printf '%s\n' "${target%/.configs/csm.sh}"
            return 0
        fi
    done
    return 0
}

# NOTE: Change these to work on your intended container host.
# Every key keeps a value already set in the environment.
var_defaults() {
    CSM_VERSION="${CSM_VERSION:-undefined}"
    CSM_SYSTEM_INSTALL="${CSM_SYSTEM_INSTALL:-${system_mode:-0}}"

    # Container runtime (docker or podman; blank means detect, or choose during installation)
    CSM_RUNTIME="${CSM_RUNTIME:-}"

    # Stacks group and user (blank so current user id is used)
    CSM_GID="${CSM_GID:-2000}"
    CSM_UID="${CSM_UID:-${SUDO_UID:-$(id -u)}}"

    # Root directory for all stack files: an existing install's, else the tier default
    if [[ -z "${CSM_DIR:-}" ]]; then
        CSM_DIR="$(_discover_csm_dir)"
    fi
    if [[ -z "${CSM_DIR:-}" ]]; then
        if [[ "${system_mode:-0}" == 0 ]]; then
            CSM_DIR="${user_home}/stacks"
        else
            CSM_DIR="/srv/stacks"
        fi
    fi
    CSM_BACKUPS="${CSM_BACKUPS:-${CSM_DIR}/.backups}"
    CSM_CONFIGS="${CSM_CONFIGS:-${CSM_DIR}/.configs}"
    CSM_SECRETS="${CSM_SECRETS:-${CSM_DIR}/.secrets}"
    CSM_TEMPLATES="${CSM_TEMPLATES:-${CSM_DIR}/.templates}"

    # CSM_REPO_PATH: a checkout beside this installer, else the source cache (see _apply_vars).
    CSM_REPO_PATH="${CSM_REPO_PATH:-${CSM_CONFIGS}/.source}"

    # File templates
    CSM_CORE_FILE="csm.sh"
    CSM_ENV_LOCAL="${CSM_ENV_LOCAL:-local.env}"
    CSM_ENV_SWARM="${CSM_ENV_SWARM:-swarm.env}"
    CSM_YML_LOCAL="${CSM_YML_LOCAL:-local.yml}"
    CSM_YML_SWARM="${CSM_YML_SWARM:-swarm.yml}"
    CSM_CONF_FILE="${CSM_CONF_FILE:-user.conf}"
    CSM_CORE_SOURCE="${CSM_CORE_SOURCE:-gitlab}"
    CSM_CORE_REPO_NAME="${CSM_CORE_REPO_NAME:-container-stack-manager}"
    CSM_CORE_BRANCH="${CSM_CORE_BRANCH:-main}"
    CSM_CORE_GITLAB_OWNER="${CSM_CORE_GITLAB_OWNER:-techtinker}"
    CSM_CORE_GITHUB_OWNER="${CSM_CORE_GITHUB_OWNER:-techtinker-homelab}"
    CSM_CORE_CODEBERG_OWNER="${CSM_CORE_CODEBERG_OWNER:-techtinker}"

    # Container orchestration settings
    CSM_BACKUP_MAX_AGE="${CSM_BACKUP_MAX_AGE:-30}"
    CSM_BACKUP_COMPRESSION="${CSM_BACKUP_COMPRESSION:-zip}"
    CSM_NET_EXTERNAL="${CSM_NET_EXTERNAL:-external_edge}"
    CSM_NET_INTERNAL="${CSM_NET_INTERNAL:-internal_only}"
    CSM_NET_CIDR="${CSM_NET_CIDR:-172.20.0.0/16}"
    CSM_VOLUME_LABEL="${CSM_VOLUME_LABEL:-csm_volume}"

    # Stack template settings
    CSM_TEMPLATE_SOURCE="${CSM_TEMPLATE_SOURCE:-gitlab}"
    CSM_TEMPLATE_BRANCH="${CSM_TEMPLATE_BRANCH:-main}"
    CSM_TEMPLATE_REPO_NAME="${CSM_TEMPLATE_REPO_NAME:-csm_templates}"
    CSM_TEMPLATE_UPDATE_INTERVAL="${CSM_TEMPLATE_UPDATE_INTERVAL:-7}"
    CSM_TEMPLATE_CODEBERG_OWNER="${CSM_TEMPLATE_CODEBERG_OWNER:-techtinker}"
    CSM_TEMPLATE_GITHUB_OWNER="${CSM_TEMPLATE_GITHUB_OWNER:-techtinker-homelab}"
    CSM_TEMPLATE_GITLAB_OWNER="${CSM_TEMPLATE_GITLAB_OWNER:-techtinker}"

    # Files copied from the core repo into .configs. The names are fixed: they
    # are what the repo ships.
    declare -ga file_list=(
        "local.env"
        "swarm.env"
        "local.yml"
        "swarm.yml"
        "${CSM_CORE_FILE}"
    )
}

# =============================================================================
# PRIVILEGE CHECK
# =============================================================================

_check_cmd() {
    command -v "$1" >/dev/null 2>&1
}

# Echoes NUL-delimited paths of top-level stack directories under $1 (excludes dotdirs).
# -L counts a symlink to a directory as one, for $1 itself and for each stack.
_list_stack_dirs() {
    find -L "$1" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print0 2>/dev/null
}

# Prints the SHA-256 of a file using whichever tool is present; empty if none.
_sha256() {
    local file="${1:-}"
    [[ -f "$file" ]] || return 1
    if _check_cmd sha256sum; then
        sha256sum "$file" | awk '{print $1}'
    elif _check_cmd shasum; then
        shasum -a 256 "$file" | awk '{print $1}'
    elif _check_cmd openssl; then
        openssl dgst -sha256 "$file" | awk '{print $NF}'
    else
        return 1
    fi
}

if [[ "$(id -u)" -eq 0 ]]; then
    var_sudo=""
    running_as_root=true
elif _check_cmd sudo; then
    var_sudo="sudo"
    running_as_root=false
else
    var_sudo=""
    running_as_root=false
fi

# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

_tput_safe() { _check_cmd tput && tput "$@" 2>/dev/null || true; }

_color_setup() {
    if [[ -n ${CSM_NO_COLOR:-} || ! -t 1 ]]; then
        red="" grn="" ylw="" blu="" mgn="" cyn=""
        wht="" blk="" bld="" uln="" rst=""
    else
        red=$(_tput_safe setaf 1)
        grn=$(_tput_safe setaf 2)
        ylw=$(_tput_safe setaf 3)
        blu=$(_tput_safe setaf 4)
        mgn=$(_tput_safe setaf 5)
        cyn=$(_tput_safe setaf 6)
        wht=$(_tput_safe setaf 7)
        blk=$(_tput_safe setaf 0)
        bld=$(_tput_safe bold)
        uln=$(_tput_safe smul)
        rst=$(_tput_safe sgr0)
    fi
}

# Lets _log EXIT terminate the whole script even from inside a command
# substitution subshell (a plain `exit` there only kills the subshell, and
# `set -e` does not reliably propagate through nested $(...) calls).
trap 'exit 1' TERM

_log() {
    local level message original_level color prefix ts
    level="${1:-INFO}"
    shift || true
    original_level="$level"
    level="${level^^}"
    message="${*:-}"
    color=""
    prefix=""
    ts=""

    if [[ "${dry_run:-0}" == "1" ]]; then prefix="[DRY-RUN] "; fi

    if [[ "${csm_debug:-0}" == "1" ]]; then printf -v ts '[%(%Y-%m-%d %H:%M:%S)T] ' -1; fi

    case "$level" in
        EXIT|FAIL)  color="${red}" ;;
        INFO)       color="${cyn}" ;;
        PASS)       color="${grn}" ;;
        STEP)       color="${mgn}"; [[ "${csm_debug:-0}" == "0" ]] && return 0 ;;
        WARN)       color="${ylw}" ;;
        *)          color="${ylw}"
                    message="[Unknown log type: '${original_level}'] ${message}"
                    level="WARN"
                    ;;
    esac

    printf " %s%s%s%-4s >> %s%s%s %s%s<<%s\n" \
        "${color}" "${bld}" "${prefix}" "${level}" "${rst}" "${ts}" "${message}" "${color}" "${bld}" "${rst}" >&2

    if [[ "$level" == "EXIT" ]]; then
        kill -TERM "$$" 2>/dev/null
        exit 1
    fi
    return 0
}

_die() { _log FAIL "$1"; exit 1; }

_detect_os() {
    os_type=$(uname -s)
    if [[ -z "$os_type" ]]; then
        _log WARN "Unable to detect OS type"
        os_type="unknown"
    fi
}

_confirm() {
    local prompt="${1:-Are you sure?}"
    local default="${2:-yes}"
    local reply=""
    local suffix=""
    local forced="${forced_mode:-${FORCE:-0}}"

    case "${default,,}" in
        y|yes)  suffix="[Y/n]"; [[ "$forced" == "1" ]] && { _log INFO "${prompt} ${suffix} [auto-yes]"; return 0; } ;;
        n|no)   suffix="[y/N]"; [[ "$forced" == "1" ]] && { _log INFO "${prompt} ${suffix} [auto-no]"; return 1; } ;;
        *)      _die "_confirm: default must be 'yes' or 'no' (got: ${default})" ;;
    esac

    while true; do
        read -r -p "$(printf " %s%s???? >>%s %s %s: " "${ylw}" "${bld}" "${rst}" "${prompt}" "${suffix}")" reply
        case "${reply,,}" in
            y|yes)  return 0 ;;
            n|no)   return 1 ;;
            "")     [[ "${default,,}" =~ ^(y|yes)$ ]] && return 0 || return 1 ;;
            *)      _log WARN "Please answer yes/y or no/n." ;;
        esac
    done
}

_confirm_yes() {
    _confirm "${1:-Are you sure? \[Y/n\]}" yes
}

_confirm_no() {
    _confirm "${1:-Are you sure? \[y/N\]}" no
}

_sanitize_input() {
    local input="$1"
    # Remove dangerous characters that could enable code execution or break sed
    input="${input//\$/}"    # Remove dollar signs
    input="${input//\(/}"    # Remove parentheses
    input="${input//\)/}"
    input="${input//\`/}"    # Remove backticks
    input="${input//|/}"     # Remove pipes (sed delimiter)
    input="${input//\\/}"    # Remove backslashes
    input="${input//\"/}"    # Remove double quotes (user.conf quote breakout)
    input="${input//;/}"     # Remove semicolons (command chaining)
    printf '%s\n' "$input"
}

_parse_value() {
    local val="$1"
    val="${val%%#*}"  # Strip comments
    val="${val#"${val%%[![:space:]]*}"}"  # Trim leading spaces
    val="${val%"${val##*[![:space:]]}"}"  # Trim trailing spaces
    # Strip surrounding double quotes if present
    if [[ $val =~ ^\".*\"$ ]]; then val="${val:1:-1}"; fi
    printf '%s\n' "$val"
}

# Parses KEY=VALUE from user.conf without sourcing it; only allowlisted CSM_* keys are honored.
_load_conf() {
    local conf_file="$1" line key value a ok _dq _sq
    [[ -f "$conf_file" ]] || return 0
    # Match a KEY="value" written by _write_conf, allowing backslash-escaped
    # chars inside; the single-quoted form is a legacy/hand-written fallback.
    _dq='^[[:space:]]*"((\\.|[^"\\])*)"[[:space:]]*(#.*)?$'
    _sq="^[[:space:]]*'([^']*)'[[:space:]]*(#.*)?\$"
    local allowed=(
        CSM_VERSION CSM_REPO_PATH CSM_SYSTEM_INSTALL CSM_RUNTIME
        CSM_GID CSM_UID CSM_DIR CSM_BACKUPS CSM_CONFIGS CSM_SECRETS CSM_TEMPLATES
        CSM_NET_EXTERNAL CSM_NET_INTERNAL CSM_NET_CIDR CSM_VOLUME_LABEL
        CSM_BACKUP_MAX_AGE CSM_BACKUP_COMPRESSION
        CSM_ENV_LOCAL CSM_ENV_SWARM CSM_YML_LOCAL CSM_YML_SWARM CSM_CONF_FILE
        CSM_TEMPLATE_SOURCE CSM_TEMPLATE_BRANCH CSM_TEMPLATE_REPO_NAME
        CSM_TEMPLATE_UPDATE_INTERVAL
        CSM_TEMPLATE_GITLAB_OWNER CSM_TEMPLATE_CODEBERG_OWNER CSM_TEMPLATE_GITHUB_OWNER
        CSM_CORE_SOURCE CSM_CORE_BRANCH CSM_CORE_REPO_NAME
        CSM_CORE_GITLAB_OWNER CSM_CORE_CODEBERG_OWNER CSM_CORE_GITHUB_OWNER
    )
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        line="${line#export }"
        [[ "$line" == *=* ]] || continue
        key="${line%%=*}"
        key="${key//[[:space:]]/}"
        value="${line#*=}"
        ok=0
        for a in "${allowed[@]}"; do [[ "$key" == "$a" ]] && { ok=1; break; }; done
        if [[ "$ok" != 1 ]]; then
            _log STEP "_load_conf: ignoring unknown config key in ${conf_file}: ${key}"
            continue
        fi
        # An already-exported env var wins over the conf file value (Defaults < user.conf < env).
        if declare -p "$key" 2>/dev/null | grep -q '^declare -x '; then
            _log STEP "_load_conf: ${key} is set in the environment; keeping env value over ${conf_file}"
            continue
        fi
        if [[ "$value" =~ $_dq ]]; then
            value="${BASH_REMATCH[1]}"
            value="${value//\\\"/\"}"                          # \" -> "
            value="${value//\\\$/\$}"                          # \$ -> $
            value="${value//\\\`/\`}"                          # \` -> `
            value="${value//\\\\/\\}"                          # \\ -> \  (must be last)
        elif [[ "$value" =~ $_sq ]]; then
            value="${BASH_REMATCH[1]}"
        else
            value="${value#"${value%%[![:space:]]*}"}"
            value="${value%%[[:space:]]#*}"
            value="${value%"${value##*[![:space:]]}"}"
        fi
        printf -v "$key" '%s' "$value"
    done < "$conf_file"
}

_write_conf() {
    local file_path="$1"

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would write ${#csm_var_order[@]} variables to ${file_path}"
        return 0
    fi

    # Writes into a system install's config directory go through sudo.
    local priv=""
    [[ "${system_mode:-0}" == 1 ]] && priv="$var_sudo"

    $priv mkdir -p "$(dirname "$file_path")"
    local temp_file
    temp_file=$(mktemp)
    local var val
    for var in "${csm_var_order[@]}"; do
        # Escape for KEY="value" form, read back by _load_conf (never sourced).
        val="${!var}"
        val="${val//\\/\\\\}"
        val="${val//\"/\\\"}"
        val="${val//\$/\\\$}"
        val="${val//\`/\\\`}"
        printf '%s="%s"\n' "$var" "$val" >> "$temp_file"
    done
    # mv replaces the target inode (or a planted symlink) instead of writing through it.
    $priv mv -f "$temp_file" "$file_path"
    if [[ "${system_mode:-0}" == 1 && "$file_path" != "${user_home}/"* ]]; then
        # Root-owned system install: lock user.conf to root:root 644 ('csm --config edit' then needs sudo).
        $priv chown root:root "$file_path"
        $priv chmod 644 "$file_path"
    elif [[ "${system_mode:-0}" == 1 ]]; then
        # System mode, config under the user's home: keep it user-owned.
        $priv chown "${csm_uid}:${csm_gid}" "$file_path"
        $priv chmod "$mode_conf" "$file_path"
    else
        chmod "$mode_conf" "$file_path"
    fi
    _log STEP "_write_conf: wrote ${#csm_var_order[@]} values to ${file_path}"
}

# Compares on-disk user.conf keys against csm_var_order and offers to rewrite on drift. Run after _vars_setup.
_check_user_conf() {
    local conf_file="$1"
    [[ -f "$conf_file" ]] || return 0

    local -a present_keys=()
    local line key
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        line="${line#export }"
        [[ "$line" == *=* ]] || continue
        key="${line%%=*}"
        key="${key//[[:space:]]/}"
        present_keys+=("$key")
    done < "$conf_file"

    local -a deprecated=() missing=()
    local k v found
    for k in "${present_keys[@]}"; do
        found=0
        for v in "${csm_var_order[@]}"; do [[ "$k" == "$v" ]] && { found=1; break; }; done
        [[ "$found" == 0 ]] && deprecated+=("$k")
    done
    for v in "${csm_var_order[@]}"; do
        found=0
        for k in "${present_keys[@]}"; do [[ "$k" == "$v" ]] && { found=1; break; }; done
        [[ "$found" == 0 ]] && missing+=("$v")
    done

    if [[ "${#deprecated[@]}" -eq 0 && "${#missing[@]}" -eq 0 ]]; then
        return 0
    fi

    _log WARN "${conf_file} does not match the current expected configuration:"
    [[ "${#deprecated[@]}" -gt 0 ]] && _log WARN "  Deprecated keys (will be removed): ${deprecated[*]}"
    [[ "${#missing[@]}" -gt 0 ]] && _log WARN "  Missing keys (will be added with defaults): ${missing[*]}"

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would rewrite ${conf_file} to match the current expected configuration"
        return 0
    fi

    if [[ "$forced_mode" == 1 ]] || _confirm_yes "Rewrite ${conf_file} to match the current expected configuration (a backup will be kept)?"; then
        local backup_dir="${CSM_BACKUPS:-$(dirname "$conf_file")}"
        mkdir -p "$backup_dir" 2>/dev/null || true
        local backup_file="${backup_dir}/user.conf-$(date +%Y%m%d_%H%M%S).bak"
        if cp -f "$conf_file" "$backup_file" 2>/dev/null; then
            _log STEP "Backed up old ${CSM_CONF_FILE} to ${backup_file}"
        fi
        _write_conf "$conf_file"
        _log PASS "${conf_file} rewritten to match the current expected configuration."
    else
        _log INFO "Skipped rewriting ${conf_file}; deprecated keys will continue to be ignored."
    fi
}

# =============================================================================
# VARIABLES SETUP
# =============================================================================
# NOTE: override via env vars before calling the script

# Recomputes CSM_BACKUPS/CONFIGS/SECRETS/TEMPLATES from CSM_DIR; preserves explicit custom paths.
#   Usage: _derive_csm_paths <previous_base_dir>
_derive_csm_paths() {
    local _prev_dir="${1:-}"
    local _pair _var _suffix _val
    for _pair in BACKUPS:.backups CONFIGS:.configs SECRETS:.secrets TEMPLATES:.templates; do
        _var="CSM_${_pair%%:*}"
        _suffix="${_pair#*:}"
        _val="${!_var:-}"
        if [[ -z "$_val" || ( -n "$_prev_dir" && "$_val" == "${_prev_dir}/${_suffix}" ) ]]; then
            declare -g "$_var"="${CSM_DIR}/${_suffix}"
        fi
    done
}

# True when $1 is the installer-managed source cache, <CSM_CONFIGS>/.source.
_is_source_cache() {
    local dir cache
    dir="$(readlink -f "$1" 2>/dev/null)" || return 1
    cache="$(readlink -f "${CSM_CONFIGS}/.source" 2>/dev/null)" || return 1
    [[ -n "$dir" && "$dir" == "$cache" ]]
}

# Derives the internal csm_* values, the directory list and the command link
# path from the current CSM_* settings.
_apply_vars() {
    # Core files come from a checkout beside this installer; otherwise from the source cache.
    if [[ -f "${script_path}/${CSM_CORE_FILE}" ]] && ! _is_source_cache "$script_path"; then
        CSM_REPO_PATH="$script_path"
    else
        CSM_REPO_PATH="${CSM_CONFIGS}/.source"
    fi

    csm_gid="${CSM_GID:-2000}"
    csm_uid="${CSM_UID:-${SUDO_UID:-$(id -u)}}"
    csm_dir="${CSM_DIR}"
    csm_backups="${CSM_BACKUPS}"
    csm_configs="${CSM_CONFIGS}"
    csm_secrets="${CSM_SECRETS}"
    csm_templates="${CSM_TEMPLATES}"
    csm_net_external="${CSM_NET_EXTERNAL:-external_edge}"
    csm_net_internal="${CSM_NET_INTERNAL:-internal_only}"

    # Owner/group follow the invoking user and the selected runtime unless overridden
    csm_owner="${SUDO_USER:-$(id -un)}"
    csm_group="${CSM_GROUP:-${csm_runtime:-docker}}"

    # Folders list to be created
    declare -ga dirs_list=(
        "${CSM_DIR}"        # "/srv/stacks"
        "${CSM_BACKUPS}"    # "/srv/stacks/.backups"
        "${CSM_CONFIGS}"    # "/srv/stacks/.configs"
        "${CSM_SECRETS}"    # "/srv/stacks/.secrets"
        "${CSM_TEMPLATES}"  # "/srv/stacks/.templates"
    )

    # bin_link depends on install mode
    if [[ "${system_mode:-0}" == 0 ]]; then
        bin_link="${user_home}/.local/bin/csm"
    else
        bin_link="/usr/local/bin/csm"
    fi
}

_vars_setup() {
    var_defaults

    # Variable order for iteration
    declare -ga csm_var_order
    csm_var_order=(
        CSM_VERSION
        CSM_REPO_PATH
        CSM_SYSTEM_INSTALL
        CSM_RUNTIME
        CSM_GID
        CSM_UID
        CSM_DIR
        CSM_BACKUPS
        CSM_CONFIGS
        CSM_SECRETS
        CSM_TEMPLATES
        CSM_NET_EXTERNAL
        CSM_NET_INTERNAL
        CSM_NET_CIDR
        CSM_VOLUME_LABEL
        CSM_BACKUP_MAX_AGE
        CSM_BACKUP_COMPRESSION
        CSM_ENV_LOCAL
        CSM_ENV_SWARM
        CSM_YML_LOCAL
        CSM_YML_SWARM
        CSM_CONF_FILE
        CSM_TEMPLATE_SOURCE
        CSM_TEMPLATE_BRANCH
        CSM_TEMPLATE_REPO_NAME
        CSM_TEMPLATE_UPDATE_INTERVAL
        CSM_TEMPLATE_GITLAB_OWNER
        CSM_TEMPLATE_CODEBERG_OWNER
        CSM_TEMPLATE_GITHUB_OWNER
        CSM_CORE_SOURCE
        CSM_CORE_BRANCH
        CSM_CORE_REPO_NAME
        CSM_CORE_GITLAB_OWNER
        CSM_CORE_CODEBERG_OWNER
        CSM_CORE_GITHUB_OWNER
    )

    # Snapshot pre-source CSM_DIR to distinguish a stale default from an explicit custom path later.
    local _pre_source_dir="${CSM_DIR}"

    # Load ${CSM_CONF_FILE} over the defaults if it exists
    csm_user_conf="${CSM_CONFIGS}/${CSM_CONF_FILE}"
    if [[ -f "$csm_user_conf" ]]; then
        _load_conf "$csm_user_conf"
        _log STEP "Loaded user overrides from $csm_user_conf"
    else
        _log STEP "No ${CSM_CONF_FILE} found, using defaults"
    fi

    # csm.sh finds its settings by the name user.conf, so the name is fixed.
    CSM_CONF_FILE="user.conf"

    # CSM_VERSION holds the installed version; csm_version is this installer's.
    csm_installed_version="${CSM_VERSION:-undefined}"

    case "${CSM_RUNTIME:-}" in
        docker|podman|"") ;;
        *)  _log WARN "Ignoring unsupported CSM_RUNTIME '${CSM_RUNTIME}' (expected docker or podman)."
            CSM_RUNTIME="" ;;
    esac

    # For a user.conf from csm older than 1.6.1, CSM_RUNTIME becomes the runtime that version
    # auto-detects, unless CSM_RUNTIME is exported for this run.
    if [[ -f "$csm_user_conf" ]] && _version_lt "$csm_installed_version" "1.6.1" \
        && ! declare -p CSM_RUNTIME 2>/dev/null | grep -q '^declare -x '; then
        local _stored_runtime="${CSM_RUNTIME:-}"
        CSM_RUNTIME="$(_csm_auto_runtime)"
        if [[ -n "$CSM_RUNTIME" && "$CSM_RUNTIME" != "$_stored_runtime" ]]; then
            _log WARN "csm ${csm_installed_version} has been running ${CSM_RUNTIME}, not the stored CSM_RUNTIME '${_stored_runtime}'; recording ${CSM_RUNTIME}."
        fi
    fi

    # CSM_RUNTIME records the runtime in use; it stays blank until one is installed.
    if _check_cmd docker; then _docker_probe; fi
    if _detect_runtime; then
        CSM_RUNTIME="$csm_runtime"
    else
        csm_runtime=""
        csm_group="${CSM_GROUP:-docker}"
    fi

    # An existing runtime group's GID is a property of the host, so it wins over
    # whatever user.conf carries.
    local _grp _live_gid
    _grp="${CSM_GROUP:-${csm_group:-docker}}"
    _live_gid="$(_live_group_gid "$_grp")"
    if [[ -n "$_live_gid" && "$_live_gid" != "${CSM_GID:-}" ]]; then
        _log STEP "Correcting CSM_GID ${CSM_GID:-unset} -> ${_live_gid} from the existing '${_grp}' group"
        CSM_GID="$_live_gid"
    fi

    # CLI-forced tier (--system/--user) always wins over user.conf.
    if [[ -z "$system_mode_forced" ]] && [[ "${CSM_SYSTEM_INSTALL:-0}" == 1 ]]; then
        system_mode=1
    fi

    # Basic validation of loaded values
    if ! [[ "${CSM_BACKUP_MAX_AGE}" =~ ^[0-9]+$ ]]; then
        _log STEP "Invalid CSM_BACKUP_MAX_AGE: '${CSM_BACKUP_MAX_AGE}', using default"
        CSM_BACKUP_MAX_AGE="30"
    fi
    if ! [[ "${CSM_GID}" =~ ^[0-9]+$ ]]; then
        _log STEP "Invalid CSM_GID: '${CSM_GID}', using default"
        CSM_GID="2000"
    fi
    if ! [[ "${CSM_UID}" =~ ^[0-9]+$ ]] && [[ -n "${CSM_UID}" ]]; then
        _log STEP "Invalid CSM_UID: '${CSM_UID}', using default"
        CSM_UID=""
    fi
    if ! [[ "${CSM_TEMPLATE_UPDATE_INTERVAL}" =~ ^[0-9]+$ ]]; then
        _log STEP "Invalid CSM_TEMPLATE_UPDATE_INTERVAL: '${CSM_TEMPLATE_UPDATE_INTERVAL}', using default"
        CSM_TEMPLATE_UPDATE_INTERVAL="7"
    fi
    # Validate CSM_DIR: must be set, absolute, and not a checkout beside the installer or inside one
    local _in_checkout=0
    if [[ -f "${script_path}/${CSM_CORE_FILE}" ]] \
        && [[ "${CSM_DIR}" == "${script_path}" || "${CSM_DIR}" == "${script_path}/"* ]]; then
        _in_checkout=1
    fi
    if [[ -z "${CSM_DIR}" || "${CSM_DIR}" != /* || "$_in_checkout" == 1 ]]; then
        local _default_dir
        if [[ "${system_mode:-0}" == 0 ]]; then
            _default_dir="${user_home}/stacks"
        else
            _default_dir="/srv/stacks"
        fi
        _log WARN "Invalid CSM_DIR '${CSM_DIR}'; using the default: ${_default_dir}"
        CSM_DIR="$_default_dir"
    fi

    # Recompute derived paths from the final CSM_DIR.
    _derive_csm_paths "$_pre_source_dir"
    _apply_vars

    # Auto-detect system vs user install (skipped if the CLI forced a tier). Resolve symlinks first.
    local _resolved_csm_dir
    _resolved_csm_dir="$(readlink -f "$csm_dir" 2>/dev/null || echo "$csm_dir")"
    if [[ -z "$system_mode_forced" ]] && [[ "$system_mode" == 0 ]] \
        && [[ "$_resolved_csm_dir" == /srv/* || "$_resolved_csm_dir" == /opt/* || "$_resolved_csm_dir" == /usr/* ]] \
        && [[ "$_resolved_csm_dir" != "${user_home}/"* ]]; then
        _log STEP "Auto-detected system install from csm_dir=${csm_dir} (resolves to ${_resolved_csm_dir})"
        system_mode=1
        CSM_SYSTEM_INSTALL=1
        if [[ "$_resolved_csm_dir" != "$csm_dir" ]]; then
            _log WARN "CSM_DIR (${csm_dir}) is a symlink to ${_resolved_csm_dir} — correcting it to the real path."
            local _old_csm_dir="$csm_dir"
            CSM_DIR="$_resolved_csm_dir"
            _derive_csm_paths "$_old_csm_dir"
        fi
        _apply_vars
    fi

    # Set fixed values as readonly globals (mode bits and home symlink never change)
    declare -gA readonly_list=(
        [csm_link]="${user_home}/stacks"
        [mode_auth]="600"
        [mode_conf]="660"
        [mode_dirs]="700"
        [mode_exec]="770"
    )
    for var in "${!readonly_list[@]}"; do
        if [[ -z "${!var+x}" ]]; then
            declare -gr "$var"="${readonly_list[$var]}"
        fi
    done

    _log STEP "_vars_setup complete: runtime=${csm_runtime:-none}, dir=${csm_dir}"
}

_user_input() {
    if [[ "$forced_mode" == 1 ]]; then return 0; fi
    echo
    _log STEP "_user_input: csm_configs=${csm_configs}"

    # Ordered list of user prompted vars
    declare -ga csm_var_prompt
    csm_var_prompt=(
        CSM_GID
        CSM_UID
        CSM_DIR
        CSM_RUNTIME
        CSM_NET_EXTERNAL
        CSM_NET_INTERNAL
        CSM_BACKUP_MAX_AGE
        CSM_BACKUP_COMPRESSION
        )

    local var new cur updated=0
    local start_dir="$CSM_DIR"

    if [[ -f "$csm_user_conf" ]] && _confirm_no "Reset all values to defaults?"; then
        _log STEP "_user_input: resetting to defaults"
        # Settings return to their defaults; the install's location, tier, runtime, ids and source repo stay.
        for var in CSM_BACKUPS CSM_CONFIGS CSM_SECRETS CSM_TEMPLATES \
                   CSM_NET_EXTERNAL CSM_NET_INTERNAL CSM_NET_CIDR CSM_VOLUME_LABEL \
                   CSM_BACKUP_MAX_AGE CSM_BACKUP_COMPRESSION \
                   CSM_ENV_LOCAL CSM_ENV_SWARM CSM_YML_LOCAL CSM_YML_SWARM CSM_CONF_FILE \
                   CSM_TEMPLATE_SOURCE CSM_TEMPLATE_BRANCH CSM_TEMPLATE_REPO_NAME CSM_TEMPLATE_UPDATE_INTERVAL \
                   CSM_TEMPLATE_GITLAB_OWNER CSM_TEMPLATE_CODEBERG_OWNER CSM_TEMPLATE_GITHUB_OWNER; do
            unset "$var"
        done
        var_defaults
        _log STEP "All values reset to defaults"
    fi

    # Prompt for blank required configuration values. CSM_RUNTIME may be blank
    # here: the runtime step asks which one to install.
    _log STEP "Checking for blank configuration values..."
    for var in "${csm_var_prompt[@]}"; do
        [[ "$var" == "CSM_RUNTIME" ]] && continue
        if [[ -z "${!var}" ]]; then
            new=""
            while true; do
                read -r -p "Required variable '${var}' is blank, enter a value: " new \
                    || _die "No value given for ${var} and no terminal to ask on."
                if [[ -n "$new" ]]; then
                    new="$(_sanitize_input "$new")"
                    printf -v "$var" '%s' "$new"
                    _log STEP "Set ${var}=${new}"
                    break
                fi
                _log WARN "Value cannot be empty."
            done
        fi
    done

    if _confirm_no "Do you want to manually edit any configuration values?"; then
        _log STEP "Press ENTER to keep the current value in brackets."
        _log STEP "Prompting for ${#csm_var_prompt[@]} variables..."
        for var in "${csm_var_prompt[@]}"; do
            cur="${!var}"
            new=""
            read -r -p "    Current value for ${cyn}${var}${rst} [${ylw}${cur}${rst}]: " new || true
            if [[ -n "$new" ]]; then
                new="$(_sanitize_input "$new")"
                # Reject a hand-typed CSM_DIR that crosses tiers; point at --migrate instead.
                if [[ "$var" == "CSM_DIR" ]]; then
                    local _new_is_system=0 _new_is_home=0
                    [[ "$new" == /srv/* || "$new" == /opt/* || "$new" == /usr/* ]] && _new_is_system=1
                    [[ "$new" == "${user_home}" || "$new" == "${user_home}"/* ]] && _new_is_home=1
                    if { [[ "$_new_is_system" == 1 ]] && [[ "${system_mode:-0}" == 0 ]]; } \
                        || { [[ "$_new_is_home" == 1 ]] && [[ "${system_mode:-0}" == 1 ]]; }; then
                        _log WARN "'$new' looks like a $( [[ "$_new_is_system" == 1 ]] && echo system || echo user ) path, but this is currently a $( [[ "${system_mode:-0}" == 1 ]] && echo system || echo user ) install."
                        _log WARN "Changing CSM_DIR here would leave ownership, symlinks, and sudo behavior inconsistent with the new path."
                        _log WARN "Use './${script_file} --migrate $( [[ "$_new_is_system" == 1 ]] && echo system || echo user )' to switch tiers instead. Keeping CSM_DIR unchanged: ${cur}"
                        continue
                    fi
                    if [[ "$new" != /* ]]; then
                        _log WARN "CSM_DIR must be an absolute path. Keeping CSM_DIR unchanged: ${cur}"
                        continue
                    fi
                    if [[ "$new" != "$cur" && -f "${CSM_CONFIGS}/${CSM_CORE_FILE}" ]]; then
                        _log WARN "CSM is already installed at ${cur}; this prompt does not move it. Keeping CSM_DIR unchanged."
                        continue
                    fi
                fi
                if [[ "$var" == "CSM_RUNTIME" && "$new" != "docker" && "$new" != "podman" ]]; then
                    _log WARN "CSM_RUNTIME must be docker or podman. Keeping it unchanged: ${cur:-<detect>}"
                    continue
                fi
                printf -v "$var" '%s' "$new"
                _log STEP "Set ${var}=${new}"
                updated=$((updated + 1))
            fi
        done
        _log STEP "Updated ${updated} values"
    fi

    # The values chosen here drive the rest of this run; user.conf is written with the core files.
    if [[ "$CSM_DIR" != "$start_dir" ]]; then
        _derive_csm_paths "$start_dir"
    fi
    if _detect_runtime; then
        if [[ -n "${CSM_RUNTIME:-}" && "$CSM_RUNTIME" != "$csm_runtime" ]]; then
            _log WARN "CSM_RUNTIME '${CSM_RUNTIME}' is not installed; using ${csm_runtime}."
        fi
        CSM_RUNTIME="$csm_runtime"
    fi
    _apply_vars
    csm_user_conf="${CSM_CONFIGS}/${CSM_CONF_FILE}"
}

# =============================================================================
# PLATFORM DETECTION
# =============================================================================

_detect_pkg_manager() {
    if   _check_cmd nala; then pkg_mgr="nala"
    elif _check_cmd apt-get; then pkg_mgr="apt-get"
    elif _check_cmd dnf; then pkg_mgr="dnf"
    elif _check_cmd yum; then pkg_mgr="yum"
    elif _check_cmd pacman; then pkg_mgr="pacman"
    elif _check_cmd slackpkg; then pkg_mgr="slackpkg"
    else
        _log WARN "Unsupported package manager - install curl, git manually if needed."
        pkg_mgr=""
    fi
    _log STEP "_detect_pkg_manager: detected=$pkg_mgr"
}

_exec_cmd() {
    _log STEP "$@"
    if ! $var_sudo "$@"; then
        _log WARN "$@ failed"
        return 1
    fi
}

_install_pkg() {
    if [[ "$dry_run" == 1 ]]; then _log INFO "Would install packages: $*"; return 0; fi
    if [[ -z "${pkg_mgr:-}" ]]; then _log WARN "No pkg manager - skipping: $*"; return 0; fi
    _log STEP "_install_pkg: using $pkg_mgr to install: $*"
    case "$pkg_mgr" in
        apt|apt-get)
            _exec_cmd $pkg_mgr update -qq || return 1
            _exec_cmd $pkg_mgr install -y "$@" || return 1
            ;;
        nala)
            _exec_cmd nala update || return 1
            _exec_cmd nala install -y "$@" || return 1
            ;;
        dnf|yum) _exec_cmd "$pkg_mgr" install -y "$@" || return 1 ;;
        pacman) _exec_cmd $pkg_mgr -S --noconfirm "$@" || return 1 ;;
        slackpkg)
            _exec_cmd $pkg_mgr update || return 1
            _exec_cmd $pkg_mgr install "$@" || return 1
            ;;
    esac
    return 0
}

_get_file_info() {
    local file="${1:-}"
    local info=""
    # Try GNU stat first (Linux), fallback to BSD stat
    if info=$(stat -c '%U %G %a' "$file" 2>/dev/null) || info=$(stat -f '%Su %Sg %Lp' "$file" 2>/dev/null); then
        echo "$info"
    fi
}

_get_group() {
    local file="${1:-}"
    stat -c '%G' "$file" 2>/dev/null || stat -f '%Sg' "$file"
}

_get_perms() {
    local file="${1:-}"
    stat -L -c '%A' "$file" 2>/dev/null || stat -f '%Sp' "$file"
}

# =============================================================================
# CONTAINER RUNTIME DETECTION / INSTALLATION
# =============================================================================

# Prints an existing group's GID, or nothing when the group is absent.
_live_group_gid() {
    local grp="${1:-}"
    [[ -n "$grp" ]] || return 0
    case $os_type in
        Darwin|*BSD) dscl . -read /Groups/"$grp" PrimaryGroupID 2>/dev/null | awk '{print $2}' || true ;;
        *)           getent group "$grp" 2>/dev/null | cut -d: -f3 || true ;;
    esac
}

# Sets CSM_GID from the runtime's group when that group exists; a missing
# group leaves the configured CSM_GID (default 2000) in place.
_detect_group() {
    local _gid
    _gid="$(_live_group_gid "$1")"
    if [[ -n "$_gid" ]]; then
        CSM_GID="$_gid"
    else
        CSM_GID="${CSM_GID:-2000}"
    fi
}

# True when version $1 sorts before version $2 ("undefined" sorts before any version).
_version_lt() {
    [[ "$1" == "undefined" || "$1" == "unknown" ]] && return 0
    [[ "$1" != "$2" && "$(printf '%s\n' "$1" "$2" | sort -V | head -n1)" == "$1" ]]
}

# Echoes the runtime csm.sh picks when CSM_RUNTIME is blank: podman with a working
# compose, else docker, else podman; nothing when neither is installed.
_csm_auto_runtime() {
    if _check_cmd podman && _rt_as podman compose version >/dev/null 2>&1; then
        printf 'podman\n'
    elif _check_cmd docker; then
        printf 'docker\n'
    elif _check_cmd podman; then
        printf 'podman\n'
    fi
}

_detect_runtime() {
    # Honor an explicitly configured runtime when its binary exists.
    if [[ "${CSM_RUNTIME:-}" == "podman" ]] && _check_cmd podman; then
        _log STEP "Using configured runtime: podman ($(podman --version 2>/dev/null))"
        csm_runtime="podman"
        csm_group="podman"
    elif [[ "${CSM_RUNTIME:-}" == "docker" ]] && _check_cmd docker; then
        _log STEP "Using configured runtime: docker ($(docker --version 2>/dev/null))"
        csm_runtime="docker"
        csm_group="docker"
    elif _check_cmd docker; then
        _log STEP "Docker found: $(docker --version)"
        csm_runtime="docker"
        csm_group="docker"
    elif _check_cmd podman; then
        _log STEP "Podman found: $(podman --version)"
        csm_runtime="podman"
        csm_group="podman"
    else
        _log STEP "_detect_runtime: no runtime found"
        return 1
    fi
    _detect_group "$csm_group"
    _log STEP "_detect_runtime: $csm_runtime detected (GID: $CSM_GID)"
    return 0
}

# Echoes the distro-appropriate package refresh/upgrade command (no sudo prefix).
_pkg_update_cmd() {
    case "${pkg_mgr:-}" in
        apt|apt-get|nala) echo "$pkg_mgr update" ;;
        dnf|yum)          echo "$pkg_mgr makecache --refresh" ;;
        pacman)           echo "pacman -Syu" ;;
        slackpkg)         echo "slackpkg update" ;;
        *)                echo "" ;;
    esac
}

# Refreshes the package database with elevation. Returns non-zero on failure.
_pkg_update() {
    local cmd
    cmd="$(_pkg_update_cmd)"
    [[ -z "$cmd" ]] && { _log WARN "No package manager to refresh."; return 1; }
    # shellcheck disable=SC2086
    _exec_cmd $cmd
}

# Prompts for a runtime and echoes "docker" or "podman"; aborts on quit.
_choose_runtime() {
    if [[ "$forced_mode" == 1 ]]; then
        _log INFO "No container runtime found; installing Docker (force mode default)." >&2
        echo "docker"; return 0
    fi
    _log INFO "No container runtime found. Choose one to install:" >&2
    _log INFO "  1) Docker  (via the get.docker.com convenience script)" >&2
    _log INFO "  2) Podman  (via the system package manager)" >&2
    _log INFO "  q) Quit — install a runtime manually and re-run" >&2
    local choice=""
    read -r -p "${ylw}${bld} Select [1/2/q] (default 1): ${rst}" choice
    case "$choice" in
        2|podman)      echo "podman" ;;
        q|Q|quit)      echo "quit" ;;
        *)             echo "docker" ;;
    esac
}

# Installs a single runtime. Returns non-zero on any failure (never exits).
_install_runtime_one() {
    local runtime="$1"
    case "$runtime" in
        docker)
            _log WARN "Docker will be installed by downloading and running the get.docker.com convenience script (as root)."
            if [[ "$forced_mode" != 1 && ! -t 0 ]]; then
                _log WARN "Not running the Docker install script without a terminal to confirm on. Re-run interactively, or pass --force."
                return 1
            fi
            if [[ "$forced_mode" != 1 ]] && ! _confirm_yes "Download and run the get.docker.com install script?"; then
                _log WARN "Docker installation declined."
                return 1
            fi
            _log STEP "_install_docker: downloading get.docker.com..."
            local docker_script
            docker_script="$(mktemp /tmp/get-docker.XXXXXX.sh)" \
                || { _log WARN "Failed to create temp file for Docker installer."; return 1; }
            # --proto/--tlsv1.2 pin the transport; get.docker.com changes over time
            # so we can't hardcode a hash, but we verify what we got before running it.
            if ! curl --proto '=https' --tlsv1.2 -fsSL https://get.docker.com -o "$docker_script"; then
                rm -f "$docker_script"; _log WARN "Failed to download Docker installer."; return 1
            fi

            # Integrity checks before executing anything as root.
            if [[ ! -s "$docker_script" ]]; then
                rm -f "$docker_script"; _log WARN "Downloaded Docker installer is empty."; return 1
            fi
            local _first_line
            IFS= read -r _first_line < "$docker_script" || true
            if [[ "$_first_line" != '#!'* ]]; then
                rm -f "$docker_script"
                _log WARN "Downloaded Docker installer does not look like a script (no shebang) — refusing to run it."
                return 1
            fi
            local _shcheck="sh"
            _check_cmd sh || _shcheck="bash"
            if ! "$_shcheck" -n "$docker_script" 2>/dev/null; then
                rm -f "$docker_script"
                _log WARN "Downloaded Docker installer failed a syntax check — refusing to run it."
                return 1
            fi

            local _got_sha
            _got_sha="$(_sha256 "$docker_script" 2>/dev/null || true)"
            if [[ -n "${CSM_DOCKER_GET_SHA256:-}" ]]; then
                # User pinned an expected hash: enforce it (case-insensitive).
                if [[ -z "$_got_sha" ]]; then
                    rm -f "$docker_script"
                    _log WARN "CSM_DOCKER_GET_SHA256 is set but no SHA-256 tool (sha256sum/shasum/openssl) is available to verify."
                    return 1
                fi
                if [[ "${_got_sha,,}" != "${CSM_DOCKER_GET_SHA256,,}" ]]; then
                    rm -f "$docker_script"
                    _log FAIL "Docker installer SHA-256 mismatch."
                    _log INFO "  expected: ${CSM_DOCKER_GET_SHA256,,}"
                    _log INFO "  got:      ${_got_sha,,}"
                    return 1
                fi
                _log PASS "Docker installer SHA-256 matches CSM_DOCKER_GET_SHA256."
            elif [[ -n "$_got_sha" ]]; then
                _log INFO "Docker installer SHA-256: ${_got_sha}"
                _log INFO "  (pin it via CSM_DOCKER_GET_SHA256 to enforce this exact script on future installs.)"
            else
                _log WARN "No SHA-256 tool available; cannot record the installer hash."
            fi

            # Interactive: offer a review of exactly what will run as root.
            if [[ "$forced_mode" != 1 && -t 0 ]]; then
                if _confirm_no "Review the downloaded Docker install script before running it as root?"; then
                    "${PAGER:-less}" "$docker_script" || cat "$docker_script" || true
                fi
                # Default-no on the root-exec prompt: a habitual Enter aborts rather than runs.
                if ! _confirm_no "Run the verified get.docker.com script now (as root)?"; then
                    rm -f "$docker_script"; _log WARN "Docker installation declined."; return 1
                fi
            fi

            _log STEP "_install_docker: running installer..."
            if ! $var_sudo sh "$docker_script"; then
                rm -f "$docker_script"; _log WARN "Docker installation failed."; return 1
            fi
            rm -f "$docker_script"
            _log PASS "Docker installed: $(docker --version)"
            csm_runtime="docker"
            ;;
        podman)
            _log STEP "_install_podman: installing via package manager..."
            _install_pkg podman || { _log WARN "Podman installation failed."; return 1; }
            _check_cmd podman || { _log WARN "Podman installed but not on PATH."; return 1; }
            # `podman compose` runs an external provider, installed separately.
            if ! podman compose version >/dev/null 2>&1; then
                _install_pkg podman-compose \
                    || _log WARN "Could not install podman-compose. Install a compose provider (podman-compose or docker-compose) before deploying stacks."
            fi
            _log PASS "Podman installed: $(podman --version)"
            csm_runtime="podman"
            ;;
        *) _log WARN "Unsupported runtime: $runtime"; return 1 ;;
    esac
    return 0
}

_install_runtime() {
    if _detect_runtime; then
        _log STEP "Container runtime already installed."
        return 0
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would install a container runtime (Docker or Podman): none was found"
        return 0
    fi

    local runtime="${1:-${CSM_RUNTIME:-}}"

    while true; do
        [[ -z "$runtime" ]] && runtime="$(_choose_runtime)"
        if [[ "$runtime" == "quit" ]]; then
            _die "No container runtime installed. Install Docker or Podman manually, then re-run."
        fi

        if _install_runtime_one "$runtime"; then
            # The installed runtime becomes the configured one.
            CSM_RUNTIME="$runtime"
            _detect_runtime || csm_runtime="$runtime"
            CSM_RUNTIME="$csm_runtime"
            _apply_vars
            return 0
        fi

        _log FAIL "Failed to install ${runtime}."

        if [[ "$forced_mode" == 1 ]]; then
            _die "Runtime install failed (force mode). Update packages manually and re-run."
        fi
        if [[ ! -t 0 ]]; then
            _die "Runtime install failed and there is no terminal to ask how to continue. Install Docker or Podman manually, then re-run."
        fi

        # Offer to elevate and refresh packages, then retry the same runtime.
        local upd_cmd
        upd_cmd="$(_pkg_update_cmd)"
        if [[ -n "$upd_cmd" ]] && _confirm_yes "Update the system with elevated privileges and try again? (sudo ${upd_cmd})"; then
            _pkg_update || _log WARN "System update reported errors; retrying install anyway."
            continue
        fi

        # Declined (or no package manager): show the manual command, then re-ask which runtime.
        if [[ -n "$upd_cmd" ]]; then
            _log INFO "Update your system manually, then this installer can try again:"
            _log INFO "  ${ylw}sudo ${upd_cmd}${rst}"
        fi
        runtime=""
    done
}

# Runs a command as the invoking user when the installer runs as root through
# sudo, with that user's runtime directory; runs it directly otherwise.
_as_user() {
    if [[ "$running_as_root" == true && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        sudo -u "$SUDO_USER" env "HOME=${user_home}" "XDG_RUNTIME_DIR=/run/user/$(id -u "$SUDO_USER")" "PATH=${PATH}" "$@"
    else
        "$@"
    fi
}

# Runs the container runtime the way csm will: podman as the invoking user, docker directly
# when its socket is reachable and through sudo when it is not.
_rt() {
    _rt_as "$csm_runtime" "$@"
}

# Sets _docker_direct to 1 when docker is reachable without sudo, else 0; runs once.
_docker_probe() {
    [[ -v _docker_direct ]] && return 0
    if [[ "$running_as_root" == true ]] || docker info >/dev/null 2>&1; then
        _docker_direct=1
    else
        _docker_direct=0
    fi
}

# Same as _rt for the runtime named by $1.
_rt_as() {
    local rt="$1"; shift
    if [[ "$rt" == "podman" ]]; then
        _as_user podman "$@"
        return
    fi
    _docker_probe
    if [[ "$_docker_direct" == 1 ]]; then
        docker "$@"
    else
        $var_sudo docker "$@"
    fi
}

_detect_swarm() {
    local swarm_state
    swarm_state="$(_rt info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null)" || true
    if [[ "$swarm_state" == "active" ]]; then return 0; else return 1; fi
}

_configure_swarm() {
    _log STEP "_configure_swarm: configuring Docker deployment mode..."

    _log INFO "Choose your Docker deployment mode:"
    _log INFO "  1) Local Compose (Standard)"
    _log INFO "  2) Docker Swarm (Orchestration)"
    local choice=""
    read -r -p "${ylw}${bld} Select [1/2] (default 1): ${rst}" choice

    case "$choice" in
        2|swarm)
            _log STEP "_configure_swarm: Swarm mode selected."

            if _detect_swarm; then
                _log PASS "Docker is already active in Swarm mode."
                return 0
            fi

            _log INFO "Docker is not currently in Swarm mode."
            if _confirm_yes "Join an existing Swarm cluster?"; then
                local token ip
                read -r -p "Enter Swarm Join Token: " token
                read -r -p "Enter Manager IP (e.g., 192.168.1.10): " ip

                if [[ -n "$token" && -n "$ip" ]]; then
                    _log STEP "_configure_swarm: joining swarm at $ip..."
                    $var_sudo docker swarm join --token "$token" "$ip:2377" \
                        && _log PASS "Successfully joined the Swarm cluster." \
                        || _log FAIL "Failed to join the Swarm cluster."
                else
                    _log WARN "Token or IP missing. Skipping join process."
                fi
            elif _confirm_yes "Initialize this node as a Swarm Manager?"; then
                _log STEP "_configure_swarm: initializing swarm..."
                $var_sudo docker swarm init \
                    && _log PASS "Swarm initialized. This node is now a Manager." \
                    || _log FAIL "Failed to initialize Swarm."
            else
                _log INFO "No Swarm action taken. Node remains in Local mode."
            fi
            ;;
        *)
            _log INFO "Local Compose mode selected (default)."
            ;;
    esac
}

# =============================================================================
# CONTAINER SERVICE CHECK
# =============================================================================

_check_service() {
    _log STEP "_check_service: runtime=${csm_runtime:-none}"

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would check that the ${csm_runtime:-container runtime} service is running, and offer to start it"
        return 0
    fi

    # 1. Detect Init System
    local init_type="unknown"
    if [[ -d /run/systemd/system ]]; then
        init_type="systemd"
    elif [[ -x /sbin/openrc-run ]] || [[ -f /etc/init.d/functions.sh ]]; then
        # OpenRC (Common on Devuan/Alpine)
        init_type="openrc"
    elif [[ -f /etc/rc.d/rc.functions ]]; then
        # Slackware init (used in Unraid)
        init_type="slackware"
    elif [[ -f /etc/init.d/skeleton ]] || [[ -d /etc/init.d ]]; then
        # Traditional SysVinit
        init_type="sysvinit"
    fi

    # 2. Define Internal Helper for status/start
    # Usage: _srvc_manager <service_name> <action: status|start>
    _srvc_manager() {
        local srv="$1"
        local action="$2"

        case "$init_type" in
            systemd)
                [[ "$action" == "status" ]] && systemctl is-active --quiet "$srv" && return 0
                [[ "$action" == "start" ]] && $var_sudo systemctl start "$srv" && return 0
                ;;
            openrc)
                [[ "$action" == "status" ]] && rc-service "$srv" status >/dev/null 2>&1 && return 0
                [[ "$action" == "start" ]] && $var_sudo rc-service "$srv" start && return 0
                ;;
            slackware)
                [[ "$action" == "status" ]] && /etc/rc.d/rc."$srv" status >/dev/null 2>&1 && return 0
                [[ "$action" == "start" ]] && $var_sudo /etc/rc.d/rc."$srv" start && return 0
                ;;
            sysvinit)
                [[ "$action" == "status" ]] && service "$srv" status >/dev/null 2>&1 && return 0
                [[ "$action" == "start" ]] && $var_sudo service "$srv" start && return 0
                ;;
            *)
                _log WARN "Unknown init system. Manual check required for $srv."
                return 0 # Assume okay to prevent script death
                ;;
        esac
        return 1
    }

    # 3. Runtime Logic
    case "$csm_runtime" in
        docker)
            _log STEP "Checking Docker service via $init_type..."
            if _srvc_manager docker status; then
                _log PASS "Docker service is running."
                return 0
            fi

            _log WARN "Docker service is not running."
            if _confirm_yes "Start Docker now?"; then
                _srvc_manager docker start \
                    && _log PASS "Docker started." \
                    || _die "Failed to start Docker. Check logs in /var/log/."
            fi
            ;;
        podman)
            # Podman socket logic varies wildly outside systemd
            if [[ "$init_type" != "systemd" ]]; then
                _log INFO "Podman socket management is manual on $init_type."
                return 0
            fi
            # The socket belongs to whoever runs the containers: the invoking user's
            # systemd instance for rootless podman, the system instance for root.
            local -a sysctl=(_as_user systemctl --user)
            local sock_hint="systemctl --user enable --now podman.socket"
            if [[ "$running_as_root" == true && ( -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ) ]]; then
                sysctl=(systemctl)
                sock_hint="systemctl enable --now podman.socket"
            fi
            _log STEP "Checking Podman socket (systemd)..."
            if "${sysctl[@]}" is-active --quiet podman.socket 2>/dev/null; then
                _log PASS "Podman socket is active."
                return 0
            fi
            if _confirm_yes "Enable the Podman socket?"; then
                if "${sysctl[@]}" enable --now podman.socket; then
                    _log PASS "Podman socket enabled."
                else
                    _log WARN "Could not enable the Podman socket. Enable it later with: ${sock_hint}"
                fi
            fi
            ;;
    esac
}

# =============================================================================
# DOCKER USER / GROUP  (UID/GID 2000, Docker only)
# =============================================================================

# Creating the runtime group is a system-tier concern; membership in it is needed
# at both tiers to reach the runtime socket, so only creation is gated.
_create_group() {
    if [[ "${system_mode:-0}" == 1 ]]; then
        _create_runtime_group
    else
        _log STEP "_create_group: group creation skipped for user install"
        local _live_gid
        _live_gid="$(_live_group_gid "$csm_group")"
        if [[ -n "$_live_gid" ]]; then
            csm_gid="$_live_gid"
        fi
    fi
    _sync_group_membership
}

_create_runtime_group() {
    _log STEP "_create_runtime_group: checking if group '$csm_group' (GID ${csm_gid}) exists..."

    if [[ -z "${csm_gid}" ]]; then
        _log EXIT "Group ID not set; set CSM_GID and rerun installer."
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would create group '$csm_group' with GID $csm_gid"
    else
        case $os_type in
            Darwin|*BSD)
                if ! dscl . -read /Groups/"$csm_group" >/dev/null 2>&1; then
                    $var_sudo dscl . -create /Groups/"$csm_group" \
                        && $var_sudo dscl . -create /Groups/"$csm_group" PrimaryGroupID "$csm_gid" \
                        && _log INFO "Created group '$csm_group' (GID $csm_gid)" \
                        || _die "Failed to create group '$csm_group'"
                else
                    _log INFO "Group '$csm_group' (GID $csm_gid) already exists."
                fi
                ;;
            Linux)
                if ! getent group "$csm_group" >/dev/null 2>&1; then
                    local -a _gid_opt=(-g "$csm_gid")
                    local _holder
                    _holder="$(getent group "$csm_gid" 2>/dev/null | cut -d: -f1)" || true
                    if [[ -n "$_holder" && "$_holder" != "$csm_group" ]]; then
                        _log WARN "GID ${csm_gid} belongs to group '${_holder}'; creating '${csm_group}' with the next free GID."
                        _gid_opt=()
                    fi
                    $var_sudo groupadd "${_gid_opt[@]}" "$csm_group" \
                        && _log INFO "Created group '$csm_group' (GID $csm_gid)" \
                        || _die "Failed to create group '$csm_group'"
                else
                    _log STEP "Group '$csm_group' (GID $csm_gid) already exists."
                fi
                ;;
            *) _die "Unsupported OS: $os_type" ;;
        esac
        # The group's real GID replaces the configured one once the group exists.
        local _real_gid
        _real_gid="$(_live_group_gid "$csm_group")"
        [[ -n "$_real_gid" ]] && csm_gid="$_real_gid"
    fi
    _log STEP "_create_runtime_group: resolved csm_gid=$csm_gid"
}

# Adds the invoking user to the runtime group so they can reach the runtime socket.
_sync_group_membership() {
    if [[ -z "$(_live_group_gid "$csm_group")" ]]; then
        _log STEP "_sync_group_membership: group '$csm_group' does not exist; nothing to join"
        return 0
    fi

    local current_user="${SUDO_USER:-$(id -un)}"
    _log STEP "_sync_group_membership: checking if user '$current_user' is in group '$csm_group'..."
    if ! id -nG "$current_user" 2>/dev/null | tr ' ' '\n' | grep -qxF "$csm_group"; then
        _log WARN "User '$current_user' is not in the '$csm_group' group."
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would offer to add user '$current_user' to group '$csm_group'"
        elif _confirm_yes "Add '$current_user' to '$csm_group'?"; then
            _log STEP "_sync_group_membership: running gpasswd -a $current_user $csm_group"
            if [[ "$running_as_root" == false && -z "$var_sudo" ]]; then
                _log WARN "Adding '$current_user' to '$csm_group' needs root; no sudo available."
                _log INFO "  gpasswd -a ${current_user} ${csm_group}"
            elif $var_sudo gpasswd -a "$current_user" "$csm_group"; then
                _log PASS "Added '$current_user' to '$csm_group'. Log out and back in for this to take effect."
                group_membership_added=1
            else
                _log WARN "Failed to add '$current_user' to '$csm_group'. Add it manually:"
                _log INFO "  sudo gpasswd -a ${current_user} ${csm_group}"
            fi
        else
            _log WARN "Without membership in '$csm_group', '$current_user' may not reach the ${csm_group} socket."
        fi
    else
        _log PASS "User '$current_user' (UID: $csm_uid) is in the '$csm_group' group."
    fi
}

# =============================================================================
# CONTAINER DIRECTORIES AND NETWORKING
# =============================================================================

_install_dir() {
    local tgt="${1:-}" mode="${2:-}"
    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would ensure directory '$tgt' exists (mode=$mode)"
        return 0
    fi
    if [[ ! -d "$tgt" ]]; then
        _log STEP "_install_dir: creating $tgt (mode=$mode)"
        if [[ "${system_mode:-0}" == 0 ]]; then
            mkdir -p "$tgt"
        else
            $var_sudo install -o "$csm_uid" -g "$csm_gid" -m "$mode" -d "$tgt"
            _log STEP "Created: $tgt"
            return 0
        fi
        _log STEP "Created: $tgt"
    fi
    # Apply/correct permissions on user dirs and on dirs that already exist; a
    # system install's management dirs also get the CSM owner and group.
    if [[ "${system_mode:-0}" == 0 ]]; then
        chmod "$mode" "$tgt"
    else
        $var_sudo chown "${csm_uid}:${csm_gid}" "$tgt"
        $var_sudo chmod "$mode" "$tgt"
    fi
}

_install_file() {
    local src="${1:-}" dest="${2:-}" mode="${3:-}" flag="${4:-}"
    local tgt
    tgt=$(basename "$src")
    if [[ "${forced_mode}" == 1 ]]; then flag="--force"; fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would create file '$tgt' (mode=$mode)"
    else
        if [[ -f "$src" ]]; then
            # An existing scaffold or env file that differs is kept; the shipped version lands beside it as <name>.new.
            if [[ "$tgt" != "${CSM_CORE_FILE}" && "$flag" != "-f" && "$flag" != "--force" \
                    && -f "$dest/$tgt" ]] && ! cmp -s "$src" "$dest/$tgt"; then
                if [[ -f "$dest/${tgt}.new" ]] && cmp -s "$src" "$dest/${tgt}.new"; then
                    _log STEP "_install_file: kept ${tgt}; ${tgt}.new already holds the shipped version"
                    return 0
                fi
                _log WARN "Keeping the existing ${dest}/${tgt} (it differs from the shipped file); the shipped version is saved as ${tgt}.new. Use --force to replace it."
                if [[ "${system_mode:-0}" == 0 ]]; then
                    install -m "$mode" "$src" "$dest/${tgt}.new"
                else
                    $var_sudo install -o "$csm_uid" -g "$csm_gid" -m "$mode" "$src" "$dest/${tgt}.new"
                fi
                return 0
            fi
            _log STEP "_install_file: installing $tgt (mode=$mode)"
            if [[ "${system_mode:-0}" == 0 ]]; then
                case "$flag" in
                    -f | --force) install -m "$mode" -p "$src" "$dest/" ;;
                    *)            install -m "$mode" -C "$src" "$dest/" ;;
                esac
            else
                case "$flag" in
                    -f | --force) $var_sudo install -o "$csm_uid" -g "$csm_gid" -m "$mode" -p "$src" "$dest/" ;;
                    *)            $var_sudo install -o "$csm_uid" -g "$csm_gid" -m "$mode" -C "$src" "$dest/" ;;
                esac
            fi
            _log STEP "Installed: $tgt → $dest"
        else
            _log WARN "Source file missing: $src"
        fi
    fi
}

# =============================================================================
# STANDALONE SOURCE FETCH (no git clone required)
# =============================================================================

# Derive a raw-file base URL for the core CSM repo.
#   Usage: _core_url [source] [kind]
#     source: gitlab|codeberg|github   (default: CSM_CORE_SOURCE)
#     kind:   web|raw                  (default: raw)
_core_url() {
    local src="${1:-${CSM_CORE_SOURCE:-gitlab}}" kind="${2:-raw}"
    local branch="${CSM_CORE_BRANCH:-main}"
    local repo="${CSM_CORE_REPO_NAME:-container-stack-manager}"
    local owner
    case "$src" in
        gitlab)
            owner="${CSM_CORE_GITLAB_OWNER:-techtinker}"
            case "$kind" in
                web) printf 'https://gitlab.com/%s/%s\n' "$owner" "$repo" ;;
                raw) printf 'https://gitlab.com/%s/%s/-/raw/%s\n' "$owner" "$repo" "$branch" ;;
                *)   _log WARN "_core_url: unknown kind '${kind}'"; return 1 ;;
            esac ;;
        codeberg)
            owner="${CSM_CORE_CODEBERG_OWNER:-techtinker}"
            case "$kind" in
                web) printf 'https://codeberg.org/%s/%s\n' "$owner" "$repo" ;;
                raw) printf 'https://codeberg.org/%s/%s/raw/branch/%s\n' "$owner" "$repo" "$branch" ;;
                *)   _log WARN "_core_url: unknown kind '${kind}'"; return 1 ;;
            esac ;;
        github)
            owner="${CSM_CORE_GITHUB_OWNER:-techtinker-homelab}"
            case "$kind" in
                web) printf 'https://github.com/%s/%s\n' "$owner" "$repo" ;;
                raw) printf 'https://raw.githubusercontent.com/%s/%s/%s\n' "$owner" "$repo" "$branch" ;;
                *)   _log WARN "_core_url: unknown kind '${kind}'"; return 1 ;;
            esac ;;
        *)  _log WARN "_core_url: unknown source '${src}'"; return 1 ;;
    esac
}

# $1 = downloaded file, $2 = the core file name it was fetched as.
_verify_download() {
    local path="$1" name="${2:-$1}" first=""
    if [[ ! -s "$path" ]]; then
        _log WARN "_verify_download: empty download: ${name}"
        rm -f "$path"
        return 1
    fi
    if [[ "$name" == *.sh ]] && ! bash -n "$path" 2>/dev/null; then
        _log WARN "_verify_download: syntax check failed: ${name}"
        rm -f "$path"
        return 1
    fi
    # An HTML error or sign-in page served with status 200 starts with '<'.
    IFS= read -r first < "$path" || true
    if [[ "${first#"${first%%[![:space:]]*}"}" == '<'* ]]; then
        _log WARN "_verify_download: ${name} looks like an HTML page, not the file"
        rm -f "$path"
        return 1
    fi
    return 0
}

#   Usage: _fetch_core_file <filename> <dest>
_fetch_core_file() {
    local filename="$1" dest="$2"
    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would fetch ${filename} from ${CSM_CORE_SOURCE:-gitlab} into ${dest}"
        return 0
    fi

    local -a sources=("${CSM_CORE_SOURCE:-gitlab}")
    [[ "${CSM_CORE_SOURCE:-gitlab}" != "github" ]] && sources+=("github")

    # A system install's source cache is root-owned.
    local priv=""
    [[ "${system_mode:-0}" == 1 ]] && priv="$var_sudo"

    local src base tmp
    tmp="$(mktemp)"
    for src in "${sources[@]}"; do
        base="$(_core_url "$src" raw)" || continue
        _log STEP "_fetch_core_file: trying ${src} for ${filename}"
        if curl -fsSL --max-time 15 "${base}/${filename}" -o "$tmp" 2>/dev/null && _verify_download "$tmp" "$filename"; then
            $priv mkdir -p "$(dirname "$dest")"
            $priv install -m 644 "$tmp" "$dest"
            rm -f "$tmp"
            _log STEP "_fetch_core_file: fetched ${filename} from ${src}"
            return 0
        fi
    done
    rm -f "$tmp"
    _log WARN "_fetch_core_file: failed to fetch ${filename} from any source"
    return 1
}

# Fills the source cache when no checkout sits beside this installer. Only the cache is
# ever written; it is fetched again when its VERSION differs from the installer's.
_ensure_core_source() {
    core_file_stale=0
    if [[ "$CSM_REPO_PATH" != "${CSM_CONFIGS}/.source" ]]; then
        return 0
    fi

    _log STEP "_ensure_core_source: populating ${CSM_REPO_PATH} from ${CSM_CORE_SOURCE:-gitlab}"

    local cached_version="" refresh=0 from_cache=0
    if [[ -f "${CSM_REPO_PATH}/VERSION" ]]; then
        cached_version="$(<"${CSM_REPO_PATH}/VERSION")"
    fi
    if _is_source_cache "$script_path"; then
        # Running from the cache itself: csm.sh sets CSM_SOURCE_FRESH=1 after refreshing
        # every file; without it the files beside this installer may be older than it.
        from_cache=1
        [[ "${CSM_SOURCE_FRESH:-0}" == 1 ]] || refresh=1
    elif [[ "$csm_version" != "unknown" && "$cached_version" != "$csm_version" ]]; then
        refresh=1
    fi

    local f all_fetched=1
    for f in install-csm.sh "${file_list[@]}"; do
        # The installer never replaces itself while running from the cache.
        [[ "$from_cache" == 1 && "$f" == "install-csm.sh" ]] && continue
        [[ "$refresh" == 0 && -f "${CSM_REPO_PATH}/${f}" ]] && continue
        if ! _fetch_core_file "$f" "${CSM_REPO_PATH}/${f}"; then
            all_fetched=0
            if [[ -f "${CSM_REPO_PATH}/${f}" ]]; then
                [[ "$f" == "$CSM_CORE_FILE" ]] && core_file_stale=1
                _log WARN "Using the cached copy of '${f}', which may be older than this installer."
            else
                _log EXIT "Could not fetch required file '${f}' from ${CSM_CORE_SOURCE:-gitlab}/github. Check network connectivity, or run the installer from a full checkout."
            fi
        fi
    done

    # The cache's VERSION is written last and only beside a complete set of files.
    if [[ "$all_fetched" == 1 ]] && [[ "$refresh" == 1 || ! -f "${CSM_REPO_PATH}/VERSION" ]]; then
        _fetch_core_file VERSION "${CSM_REPO_PATH}/VERSION" \
            || _log WARN "Could not record the version of the cached core files in ${CSM_REPO_PATH}."
    fi
}

_setup_folders() {
    _log STEP "_setup_folders: initializing directory structure at ${CSM_DIR}"

    # System installs share their directories through the setgid bit.
    local dir dir_mode="$mode_exec"
    [[ "${system_mode:-0}" == 1 ]] && dir_mode="2770"
    for dir in "${dirs_list[@]}"; do
        _install_dir "$dir" "$dir_mode"
    done

    # Set secrets directory to more restrictive permissions
    if [[ -d "$CSM_SECRETS" ]]; then
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would set secrets directory to mode $mode_dirs"
        elif [[ "${system_mode:-0}" == 0 ]]; then
            chmod "$mode_dirs" "$CSM_SECRETS"
        else
            $var_sudo chmod "$mode_dirs" "$CSM_SECRETS"
        fi
    fi
}

_setup_files() {
    _log STEP "_setup_files: installing required files in ${csm_configs}"

    _ensure_core_source
    if [[ "$dry_run" != 1 && ! -f "${CSM_REPO_PATH}/${CSM_CORE_FILE}" ]]; then
        _die "${CSM_CORE_FILE} was not found in ${CSM_REPO_PATH}. Run the installer from a full checkout, or check network access for the standalone download."
    fi

    for file in "${file_list[@]}"; do
        if [[ "$file" == "${CSM_CORE_FILE}" ]]; then
            file_mode="$mode_exec"
        else
            file_mode="$mode_conf"
        fi
        src_file="${CSM_REPO_PATH}/${file}"
        _install_file "$src_file" "${csm_configs}" "$file_mode"
    done

    # user.conf records the values of this run and the version of the csm.sh just installed.
    if [[ "$dry_run" == 1 || ( -f "${CSM_REPO_PATH}/${CSM_CORE_FILE}" && "$core_file_stale" != 1 ) ]]; then
        CSM_VERSION="$csm_version"
    fi
    _write_conf "${csm_configs}/${CSM_CONF_FILE}"
}

# Creates a network unless it exists: attachable overlay on an active Docker
# swarm, bridge otherwise. $2 = "internal" creates it with no route to outside networks.
_ensure_network() {
    local net_name="$1" kind="${2:-}"
    local -a opts=()
    [[ "$kind" == "internal" ]] && opts=(--internal)

    # Check if the network already exists
    if _rt network inspect "$net_name" >/dev/null 2>&1; then
        _log PASS "Custom network '$net_name' exists."
        # Swarm services attach only to swarm-scoped networks.
        if [[ "$csm_runtime" == "docker" ]] && _detect_swarm \
            && [[ "$(_rt network inspect -f '{{.Scope}}' "$net_name" 2>/dev/null)" == "local" ]]; then
            _log WARN "'$net_name' is a local bridge network, which Swarm stacks cannot use. Recreate it as an overlay: docker network rm ${net_name} && csm net create"
        fi
        return 0
    fi

    # Swarm decides the network driver (docker-only concept)
    local driver_desc="bridge"
    if [[ "$csm_runtime" == "docker" ]] && _detect_swarm; then
        driver_desc="overlay"
        opts+=(--driver overlay --attachable)
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would create ${kind:+$kind }${driver_desc} network '$net_name'"
        return 0
    fi

    _log STEP "_ensure_network: creating ${kind:+$kind }${driver_desc} network $net_name"
    if _rt network create "${opts[@]}" "$net_name" >/dev/null 2>&1; then
        _log PASS "${driver_desc^} network '$net_name' created${kind:+ ($kind)}."
    else
        _log WARN "Failed to create ${driver_desc} network '$net_name'. Create it later with: csm net create"
    fi
}

_setup_network() {
    local net_external="${CSM_NET_EXTERNAL:-external_edge}"
    local net_internal="${CSM_NET_INTERNAL:-internal_only}"
    _log STEP "_setup_network: ensuring networks '$net_external' and '$net_internal' exist..."

    # Check for no container runtime
    if [[ -z "$csm_runtime" ]]; then
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would create networks '$net_external' and '$net_internal' once a runtime is installed"
        else
            _log WARN "No container runtime detected. Skipping network setup; run 'csm net create' later."
        fi
        return 0
    fi

    # Both networks are mandatory: external (edge-facing) and internal (no outside route).
    _ensure_network "$net_external"
    _ensure_network "$net_internal" internal
}

# =============================================================================
# SYMLINKS
# =============================================================================

# Gives paths created by a root-run step of a user install to the invoking user.
_own_for_user() {
    [[ "$running_as_root" == true && "${system_mode:-0}" == 0 && -n "${SUDO_USER:-}" ]] || return 0
    chown -h "${target_user}:" "$@" 2>/dev/null || true
}

_setup_symlinks() {
    _log STEP "_setup_symlinks: checking and creating symlinks"

    # System mode adds a csm_link shortcut ($HOME/stacks → /srv/stacks); user mode doesn't need one.
    local links=()
    [[ "${system_mode:-0}" == 1 ]] && links+=("${csm_link}:${csm_dir}")
    links+=("${bin_link}:${csm_configs}/${CSM_CORE_FILE}")

    # Ensure the bin directory exists for user installs
    if [[ "${system_mode:-0}" == 0 && "$dry_run" != 1 && ! -d "$(dirname "$bin_link")" ]]; then
        mkdir -p "$(dirname "$bin_link")"
        _own_for_user "${user_home}/.local" "$(dirname "$bin_link")"
    fi

    for link_spec in "${links[@]}"; do
        local source="${link_spec%:*}" target="${link_spec#*:}"
        local needs_sudo=0
        [[ "${system_mode:-0}" == 1 && "$source" == /usr/local/bin/* ]] && needs_sudo=1

        if [[ -L "$source" ]]; then
            if [[ "$(readlink -f "$source")" != "$(readlink -f "$target")" ]]; then
                _log WARN "Symlink $source is misaligned."
                if [[ "$dry_run" == 1 ]]; then
                    _log INFO "Would correct symlink: $source -> $target"
                else
                    [[ "$needs_sudo" == 1 ]] && $var_sudo rm -f "$source" || rm -f "$source"
                    [[ "$needs_sudo" == 1 ]] && $var_sudo ln -sf "$target" "$source" || ln -sf "$target" "$source"
                    _own_for_user "$source"
                    _log STEP "Corrected symlink: $source"
                fi
            fi
        elif [[ ! -e "$source" ]]; then
            if [[ "$dry_run" == 1 ]]; then
                _log INFO "Would create symlink: $source -> $target"
            else
                [[ "$needs_sudo" == 1 ]] && $var_sudo ln -sf "$target" "$source" || ln -sf "$target" "$source"
                _own_for_user "$source"
                _log STEP "Created symlink: $source"
            fi
        elif [[ "$dry_run" != 1 ]]; then
            _log WARN "$source exists and is not a symlink; leaving it in place (expected a link to $target)."
        fi
    done

    _link_sm
}

# Links the short name `sm` beside `csm`. An `sm` belonging to another tool is
# left untouched; only a link already resolving to csm.sh is refreshed.
_link_sm() {
    local sm_link="${bin_link%/*}/sm"
    local target="${csm_configs}/${CSM_CORE_FILE}"
    local needs_sudo=0
    [[ "${system_mode:-0}" == 1 && "$sm_link" == /usr/local/bin/* ]] && needs_sudo=1

    if [[ -e "$sm_link" || -L "$sm_link" ]] \
        && [[ "$(readlink -f "$sm_link")" != "$(readlink -f "$target")" ]]; then
        _log WARN "$sm_link belongs to another tool; not linking the csm short name."
        return 0
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would create symlink: $sm_link -> $target"
        return 0
    fi

    if [[ "$needs_sudo" == 1 ]]; then
        $var_sudo ln -snf "$target" "$sm_link"
    else
        ln -snf "$target" "$sm_link"
        _own_for_user "$sm_link"
    fi
    _log STEP "Linked short name: $sm_link"
}

# Removes the `sm` link only while it still resolves to CSM's core script.
_unlink_sm() {
    local sm_link="${bin_link%/*}/sm"
    [[ -L "$sm_link" ]] || return 0

    if [[ "$(readlink -f "$sm_link")" != "$(readlink -f "${csm_configs}/${CSM_CORE_FILE}")" ]]; then
        _log STEP "$sm_link belongs to another tool; leaving it in place"
        return 0
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would remove short-name symlink: $sm_link"
    elif [[ "${system_mode:-0}" == 1 ]]; then
        _log STEP "Removing short-name symlink: $sm_link"
        $var_sudo rm -f "$sm_link"
    else
        _log STEP "Removing short-name symlink: $sm_link"
        rm -f "$sm_link"
    fi
}

# Ensures ~/.local/bin is on PATH for user installs, appending to the shell rc on consent.
_ensure_user_path() {
    [[ "${system_mode:-0}" == 1 ]] && return 0

    local bin_dir="${user_home}/.local/bin"

    # Already on PATH: nothing to do. Under sudo, PATH and SHELL are root's, so
    # the user's rc file is checked instead.
    local via_sudo=0
    [[ "$running_as_root" == true && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]] && via_sudo=1
    if [[ "$via_sudo" == 0 ]]; then
        case ":${PATH}:" in
            *":${bin_dir}:"*) _log STEP "_ensure_user_path: ${bin_dir} already on PATH"; return 0 ;;
        esac
    fi

    # Pick the interactive rc for the user's login shell.
    local user_shell="${SHELL:-/bin/bash}" shell_rc
    if _check_cmd getent; then
        user_shell="$(getent passwd "$target_user" | cut -d: -f7)"
        user_shell="${user_shell:-${SHELL:-/bin/bash}}"
    fi
    case "$(basename "$user_shell")" in
        zsh)     shell_rc="${user_home}/.zshrc" ;;
        bash|sh) shell_rc="${user_home}/.bashrc" ;;
        *)
            _log INFO "Add ${bin_dir} to the PATH of your shell ($(basename "$user_shell")) so csm is found."
            return 0
            ;;
    esac

    local manual_cmd="echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ${shell_rc}"

    # Never edit a symlinked rc — it likely belongs to a managed dotfiles repo.
    if [[ -L "$shell_rc" ]]; then
        _log WARN "${shell_rc} is a symlink (managed dotfiles); not editing it."
        _log INFO "Add ~/.local/bin to your PATH manually:"
        _log INFO "  ${manual_cmd}"
        return 0
    fi

    local marker="# Added by CSM installer: ~/.local/bin on PATH"
    if [[ -f "$shell_rc" ]] && grep -qF "$marker" "$shell_rc"; then
        _log STEP "_ensure_user_path: PATH export already present in ${shell_rc}"
        _log INFO "~/.local/bin is set in ${shell_rc}; run 'source ${shell_rc}' or open a new shell."
        return 0
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would add ~/.local/bin to PATH in ${shell_rc}"
        return 0
    fi

    if [[ "$forced_mode" != 1 ]] && ! _confirm_yes "Add ~/.local/bin to your PATH in ${shell_rc}?"; then
        _log INFO "Skipped PATH update. Add it manually:"
        _log INFO "  ${manual_cmd}"
        return 0
    fi

    if ! printf '\n%s\nexport PATH="$HOME/.local/bin:$PATH"\n' "$marker" >> "$shell_rc"; then
        _log WARN "Could not write to ${shell_rc}. Add it manually:"
        _log INFO "  ${manual_cmd}"
        return 0
    fi

    _own_for_user "$shell_rc"
    _log PASS "Added ~/.local/bin to PATH in ${shell_rc}"
    _log INFO "Run 'source ${shell_rc}' or open a new shell for csm to be found."
}

_verify_ownership() {
    if [[ "${system_mode:-0}" == 0 ]]; then
        _log STEP "_verify_ownership: skipped for user install"
        return 0
    fi
    _log STEP "_verify_ownership: checking current ownership of ${csm_dir}..."
    local current_group current_perms owner

    if [[ ! -d "$csm_dir" ]]; then
        [[ "$dry_run" == 1 ]] && _log INFO "Would set group ${csm_group} and mode 2770 on ${csm_dir}"
        return 0
    fi

    read -r owner current_group _ <<< "$(_get_file_info "$csm_dir")"
    _log STEP "Current group: $current_group, target: $csm_group"

    if [[ "$current_group" != "$csm_group" ]]; then
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would run: chgrp $csm_group $csm_dir"
        else
            _log STEP "_verify_ownership: running chgrp $csm_group $csm_dir"
            $var_sudo chgrp "$csm_group" "$csm_dir"
        fi
    fi

    current_perms="$(_get_perms "$csm_dir")"
    if [[ "$current_perms" != "drwxrws---" ]]; then
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would run: chmod $mode_exec $csm_dir && chmod g+s $csm_dir"
        else
            if $var_sudo chmod $mode_exec "$csm_dir" && $var_sudo chmod g+s "$csm_dir"; then
                _log STEP "_verify_ownership: set permissions to $mode_exec with setgid on $csm_dir"
            else
                _log WARN "Failed to set permissions on $csm_dir"
            fi
        fi
    fi

    _log STEP "Current perms: $(_get_perms "$csm_dir")"
}

# =============================================================================
# REMOVE / UNINSTALL
# =============================================================================

# Removes the current tier's bin/home symlinks. Shared by uninstall and --migrate.
_remove_mode_symlinks() {
    if [[ -L "$bin_link" ]]; then
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would remove binary symlink: $bin_link"
        elif [[ "${system_mode:-0}" == 0 ]]; then
            _log STEP "Removing binary symlink: $bin_link"
            rm -f "$bin_link"
        else
            _log STEP "Removing binary symlink: $bin_link"
            $var_sudo rm -f "$bin_link"
        fi
    else
        _log STEP "Binary symlink $bin_link does not exist"
    fi

    _unlink_sm

    if [[ "${system_mode:-0}" == 1 ]]; then
        if [[ -L "$csm_link" ]]; then
            if [[ "$dry_run" == 1 ]]; then
                _log INFO "Would remove home symlink: $csm_link"
            else
                _log STEP "Removing home directory symlink: $csm_link"
                rm -f "$csm_link"
            fi
        else
            _log STEP "Home symlink $csm_link does not exist"
        fi
    fi
}

_remove_csm() {
    _log WARN "Starting CSM ${red}un${ylw}installation..."
    _log WARN "This will remove the core script and symlinks."

    _vars_setup

    if [[ "$forced_mode" == 0 ]]; then
        _log INFO "Your stacks, ${CSM_CONF_FILE}, and templates will NOT be modified."
    else
        _log INFO "Your stacks will not be touched, but ${CSM_CONF_FILE} and templates, will be removed."
    fi

    if [[ ! -L "$bin_link" && ! -f "${csm_configs}/${CSM_CORE_FILE}" ]] \
        && ! [[ "$forced_mode" == 1 && -f "${csm_configs}/${CSM_CONF_FILE}" ]]; then
        _log WARN "No CSM install found: ${bin_link} is not a link and ${csm_configs}/${CSM_CORE_FILE} does not exist. Nothing to remove."
        exit 0
    fi

    _confirm_yes "Proceed with removal?" || { _log INFO "Cancelled."; exit 0; }

    _remove_mode_symlinks

    local _rm
    [[ "${system_mode:-0}" == 0 ]] && _rm="rm" || _rm="$var_sudo rm"

    if [[ -f "${csm_configs}/${CSM_CORE_FILE}" ]]; then
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would remove: ${csm_configs}/${CSM_CORE_FILE}"
        else
            _log STEP "Removing core script: ${csm_configs}/${CSM_CORE_FILE}"
            $_rm -f "${csm_configs}/${CSM_CORE_FILE}"
        fi
    else
        _log STEP "File ${csm_configs}/${CSM_CORE_FILE} does not exist"
    fi

    # Remove user config and templates if force mode
    if [[ "$forced_mode" == 1 ]]; then
        _log WARN "Force mode: Removing user config and templates."
        for file in "${file_list[@]}"; do
            filename="${csm_configs}/${file}"
            if [[ -f "$filename" ]]; then
                if [[ "$dry_run" == 1 ]]; then
                    _log INFO "Would remove: $filename"
                else
                    _log STEP "Removing: $filename"
                    $_rm -f "$filename"
                fi
            fi
        done
        user_conf="${csm_configs}/${CSM_CONF_FILE}"
        if [[ -f "$user_conf" ]]; then
            if [[ "$dry_run" == 1 ]]; then
                _log INFO "Would remove: $user_conf"
            else
                _log STEP "Removing: $user_conf"
                $_rm -f "$user_conf"
            fi
        fi
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "DRY-RUN: No files removed. Container runtime, groups, and ${csm_dir} remain intact."
    else
        _log PASS "CSM core files and symlinks have been removed."
        _log INFO "The container runtime, groups, and ${csm_dir} directories remain intact."
    fi
    exit 0
}

# =============================================================================
# MIGRATE (switch between user and system install)
# =============================================================================

# Returns 0 if a stack is running (containers or swarm stack) in any installed runtime,
# 1 if every runtime reports none, 2 if a runtime could not be queried.
_stack_has_running_containers() {
    local stack="$1" project rt ids unknown=0
    # The compose project label is the directory name lowercased and limited to [a-z0-9_-].
    project="${stack,,}"
    project="${project//[^a-z0-9_-]/}"
    project="${project#"${project%%[a-z0-9]*}"}"
    local -a query=(ps --filter "label=com.docker.compose.project=${project}" --filter status=running --quiet)

    for rt in docker podman; do
        _check_cmd "$rt" || continue
        if ids="$(_rt_as "$rt" "${query[@]}" 2>/dev/null)"; then
            [[ -n "$ids" ]] && return 0
        else
            unknown=1
        fi
        # Under sudo, podman also has root's own containers beside the invoking user's.
        if [[ "$rt" == "podman" && "$running_as_root" == true && -n "${SUDO_USER:-}" ]]; then
            ids="$(podman "${query[@]}" 2>/dev/null)" || true
            [[ -n "$ids" ]] && return 0
        fi
    done
    if _check_cmd docker && grep -qxF -- "$stack" <<<"$(_rt_as docker stack ls --format '{{.Name}}' 2>/dev/null)"; then
        return 0
    fi
    [[ "$unknown" == 1 ]] && return 2
    return 1
}

# Moves CSM_DIR between user ($HOME/stacks) and system (/srv/stacks), stopping stacks first.
# Requires system_mode_forced to be set (main() enforces system|user alongside --migrate).
_migrate_csm() {
    _log WARN "Starting CSM tier migration..."

    local _target="$system_mode_forced"

    # Snapshot the current tier without the CLI-forced target contaminating the load.
    system_mode_forced=""
    system_mode=0
    _vars_setup

    local old_system_mode="$system_mode" old_csm_dir="$CSM_DIR" \
          old_csm_configs="$CSM_CONFIGS"

    # system_mode itself stays at the old value until _remove_mode_symlinks runs below.
    system_mode_forced="$_target"

    if [[ "$old_system_mode" == "$_target" ]]; then
        _log PASS "Already a $( [[ "$_target" == 1 ]] && echo system || echo user ) install. Nothing to migrate."
        exit 0
    fi

    if [[ ! -d "$old_csm_dir" ]]; then
        _log EXIT "Existing CSM_DIR not found: ${old_csm_dir}. Nothing to migrate."
    fi

    # Resolve CSM_DIR to its real path: find won't descend into a symlink start
    # argument, and mv on a symlink relocates the link, not its target.
    local _resolved_csm_dir _link_csm_dir="$old_csm_dir"
    _resolved_csm_dir="$(readlink -f "$old_csm_dir" 2>/dev/null)" || true
    if [[ -n "$_resolved_csm_dir" && "$_resolved_csm_dir" != "$old_csm_dir" ]]; then
        _log WARN "CSM_DIR (${old_csm_dir}) resolves through a symlink to ${_resolved_csm_dir} — migrating the real directory found there, not the link."
        old_csm_dir="$_resolved_csm_dir"
    fi

    # Require privileges whenever system mode is involved on either end.
    if [[ "$old_system_mode" == 1 || "$_target" == 1 ]] \
        && [[ "$running_as_root" == false ]] && [[ -z "$var_sudo" ]]; then
        _log EXIT "Migrating to/from a system install requires root or sudo."
    fi

    local new_csm_dir
    if [[ "$_target" == 1 ]]; then new_csm_dir="/srv/stacks"; else new_csm_dir="${user_home}/stacks"; fi

    # A symlink at new_csm_dir is only expected/harmless system -> user (the old csm_link shortcut).
    local _tolerate_existing_symlink=0
    [[ "$_target" == 0 && "$old_system_mode" == 1 ]] && _tolerate_existing_symlink=1
    if [[ -e "$new_csm_dir" ]] && { [[ "$_tolerate_existing_symlink" == 0 ]] || [[ ! -L "$new_csm_dir" ]]; }; then
        _log EXIT "Migration target already exists: ${new_csm_dir}. Remove it or resolve the conflict, then rerun."
    fi

    _log INFO "Migrating from $( [[ "$old_system_mode" == 1 ]] && echo system || echo user ) (${old_csm_dir}) to $( [[ "$_target" == 1 ]] && echo system || echo user ) (${new_csm_dir})."

    # Enumerate stack directories (skip CSM's own dot-dirs) so they can be stopped before the move.
    local -a stacks=()
    local _d
    while IFS= read -r -d '' _d; do
        stacks+=("$(basename "$_d")")
    done < <(_list_stack_dirs "$old_csm_dir")

    # Flag stacks whose compose file bind-mounts an absolute path under the old CSM_DIR.
    local -a bind_warnings=()
    local _stack _compose
    for _stack in "${stacks[@]}"; do
        for _compose in "${old_csm_dir}/${_stack}"/compose.yaml "${old_csm_dir}/${_stack}"/compose.yml \
                         "${old_csm_dir}/${_stack}"/*-compose.yaml "${old_csm_dir}/${_stack}"/*-compose.yml \
                         "${old_csm_dir}/${_stack}"/.env; do
            [[ -f "$_compose" && ! -L "$_compose" ]] || continue
            if grep -qF -e "${old_csm_dir}/" -e "${_link_csm_dir}/" "$_compose" 2>/dev/null; then
                bind_warnings+=("${_stack} (${_compose})")
            fi
        done
    done

    if [[ "${#stacks[@]}" -gt 0 ]]; then
        _log WARN "The following stacks will be stopped before migrating: ${stacks[*]}"
    fi
    if [[ "${#bind_warnings[@]}" -gt 0 ]]; then
        _log WARN "These stacks reference an absolute path under ${old_csm_dir} in their compose file and will need manual review after migration:"
        local _w
        for _w in "${bind_warnings[@]}"; do _log WARN "  - ${_w}"; done
    fi

    _confirm_yes "Proceed with migrating CSM_DIR from ${old_csm_dir} to ${new_csm_dir}?" || { _log INFO "Cancelled."; exit 0; }

    # Stop stacks using the currently-installed core script (still at the old location).
    # A stack still running afterwards blocks the move unless --force is given.
    local -a stopped_stacks=()
    local _state _tries
    for _stack in "${stacks[@]}"; do
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would stop stack: ${_stack}"
            continue
        fi
        _state=0
        _stack_has_running_containers "$_stack" || _state=$?
        if [[ "$_state" == 1 ]]; then
            _log STEP "Stack '${_stack}' is not running; nothing to stop."
            continue
        fi
        [[ "$_state" == 2 ]] && _log WARN "Could not query the container runtime for stack '${_stack}'; stopping it to be safe."

        _log STEP "Stopping stack: ${_stack}"
        # Rootless podman stacks are stopped as the user who runs them.
        local -a _stop=("${old_csm_configs}/${CSM_CORE_FILE}" --down "${_stack}")
        [[ "$csm_runtime" == "podman" ]] && _stop=(_as_user "${_stop[@]}")
        if "${_stop[@]}"; then
            # A swarm stack takes a moment to disappear after its removal is accepted.
            _tries=0
            while _stack_has_running_containers "$_stack" && (( _tries < 30 )); do
                sleep 1
                _tries=$((_tries + 1))
            done
        fi
        _state=0
        _stack_has_running_containers "$_stack" || _state=$?
        if [[ "$_state" == 1 ]]; then
            stopped_stacks+=("$_stack")
        elif [[ "$forced_mode" == 1 ]]; then
            _log WARN "Stack '${_stack}' could not be confirmed stopped; continuing because --force was given."
        elif [[ "$_state" == 2 ]]; then
            _log EXIT "An installed container runtime could not be queried, so '${_stack}' could not be confirmed stopped. Start its daemon, or re-run with --force if that runtime holds no stacks."
        else
            _log EXIT "Stack '${_stack}' could not be confirmed stopped. Refusing to migrate while it may still be running (stop it manually, or re-run with --force to migrate anyway)."
        fi
    done

    # The target tier's group and membership are settled before anything moves.
    system_mode="$_target"
    _create_group
    system_mode="$old_system_mode"

    # Remove the OLD tier's symlinks before the move (system_mode is still the old value here).
    _remove_mode_symlinks

    local _priv=""
    [[ "$old_system_mode" == 1 || "$_target" == 1 ]] && _priv="$var_sudo"

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would move ${old_csm_dir} -> ${new_csm_dir}"
        _log INFO "Would normalize ownership of CSM's own .backups/.configs/.secrets/.templates directories for the new tier"
        _log INFO "Stack directories and their contents (container bind-mounts, secrets like acme.json, container-internal UIDs) are left untouched — the move preserves them exactly"
    else
        $_priv mkdir -p "$(dirname "$new_csm_dir")"
        # -T: treat new_csm_dir as the destination itself, never as a dir to move old_csm_dir into.
        if ! $_priv mv -T "$old_csm_dir" "$new_csm_dir"; then
            # The old tier's links are put back so csm keeps working from the old location.
            _setup_symlinks || true
            _log EXIT "Failed to move ${old_csm_dir} to ${new_csm_dir}; the install is unchanged."
        fi
        _log PASS "Moved ${old_csm_dir} -> ${new_csm_dir}"
    fi

    # Re-point globals at the new tier and re-run the standard per-tier setup.
    system_mode="$_target"
    CSM_DIR="$new_csm_dir"
    CSM_SYSTEM_INSTALL="$_target"
    # Paths recorded under either spelling of the old directory follow the move.
    local _old
    for _old in "$old_csm_dir" "$_link_csm_dir"; do
        _derive_csm_paths "$_old"
    done
    _apply_vars
    csm_user_conf="${CSM_CONFIGS}/${CSM_CONF_FILE}"

    _setup_folders
    _verify_ownership
    _write_conf "$csm_user_conf"
    _setup_symlinks
    _ensure_user_path

    # Re-own only CSM's management dirs (never stack data); runs last so _write_conf/_setup_symlinks can't re-root-own their output.
    if [[ "$dry_run" != 1 ]]; then
        local _mgmt_dir _mgmt_uid _mgmt_gid
        if [[ "$_target" == 1 ]]; then
            _mgmt_uid="$csm_uid"; _mgmt_gid="$csm_gid"
        else
            _mgmt_uid="$target_user"; _mgmt_gid="$(id -gn "$target_user" 2>/dev/null || id -gn)"
        fi
        for _mgmt_dir in "$CSM_BACKUPS" "$CSM_CONFIGS" "$CSM_SECRETS" "$CSM_TEMPLATES"; do
            [[ -d "$_mgmt_dir" ]] || continue
            _log STEP "Normalizing ownership of ${_mgmt_dir} to ${_mgmt_uid}:${_mgmt_gid}"
            $_priv chown -R "${_mgmt_uid}:${_mgmt_gid}" "$_mgmt_dir"
        done
        # bin_link lives outside CSM_DIR for a user target, so chown it separately.
        if [[ "$_target" == 0 && -L "$bin_link" ]]; then
            $_priv chown -h "${_mgmt_uid}:${_mgmt_gid}" "$bin_link"
        fi
    fi

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "DRY-RUN: no changes made."
    else
        _log PASS "Migration complete: CSM is now a $( [[ "$system_mode" == 1 ]] && echo system || echo user ) install at ${CSM_DIR}."
        _log INFO "csm now lives at ${bin_link}. Run 'hash -r' (or start a new shell) so the old path is not reused."
    fi

    if [[ "${#stacks[@]}" -gt 0 ]]; then
        if [[ "${#stopped_stacks[@]}" -gt 0 ]]; then
            _log INFO "Stacks stopped for the migration and left stopped: ${stopped_stacks[*]}"
        fi
        if [[ "${#bind_warnings[@]}" -gt 0 ]]; then
            _log WARN "Review these before restarting (absolute path referenced the old location):"
            local _w
            for _w in "${bind_warnings[@]}"; do _log WARN "  - ${_w}"; done
        fi
        if [[ "$dry_run" == 1 || "${#stopped_stacks[@]}" -gt 0 ]]; then
            _log INFO "Run 'csm up <stack>' for each stopped stack once reviewed."
        fi
    fi
    exit 0
}

# =============================================================================
# UPDATE
# =============================================================================

# Exits when a user install runs as root through sudo.
_refuse_sudo_user_install() {
    if [[ "${system_mode:-0}" == 0 && "$running_as_root" == true && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        _log FAIL "A user install does not need sudo, and running it as root would leave root-owned files in ${user_home}."
        _log INFO "Re-run without sudo, or add --system for a system install. If an earlier sudo run left root-owned files, return them first:"
        _die "  sudo chown -R ${target_user}: '${CSM_DIR}' '${user_home}/.local/bin'"
    fi
}

_update_csm() {
    local installer_version="${csm_version}"
    _vars_setup
    _refuse_sudo_user_install
    _refuse_second_tier

    # Nothing installed yet: a plain install does everything an update would.
    if [[ ! -f "${csm_configs}/${CSM_CORE_FILE}" ]]; then
        _log INFO "No existing csm.sh found in ${csm_configs}; running a full install instead."
        _install_csm
        exit 0
    fi

    _check_user_conf "${csm_configs}/${CSM_CONF_FILE}"

    _log INFO "Container Stack Manager updater starting..."

    local current_version="${csm_installed_version:-unknown}"
    if [[ "$current_version" != "$installer_version" ]]; then
        _log INFO "Current version: ${mgn}${current_version}${rst}. Updating to version: ${mgn}${installer_version}${rst}"
    else
        _log INFO "Current version: ${mgn}${current_version}${rst} matches installer. Redeploy script anyway?"
    fi

    # System installs (/srv/stacks) need elevated file operations
    local run_priv=""
    [[ "${system_mode:-0}" == 1 ]] && run_priv="$var_sudo"

    local did_update=false
    if [[ "$forced_mode" == 1 ]] || _confirm_yes "Backup and overwrite ${csm_configs}/${CSM_CORE_FILE}?"; then
        # The source cache supplies csm.sh for a lone installer, and for a non-git directory
        # whose csm.sh equals the installed one while the installer's version differs.
        if [[ "$CSM_REPO_PATH" == "$script_path" && ! -d "${script_path}/.git" \
              && "$current_version" != "$installer_version" ]] \
              && cmp -s "${script_path}/${CSM_CORE_FILE}" "${csm_configs}/${CSM_CORE_FILE}"; then
            _log WARN "${CSM_CORE_FILE} beside this installer is the installed version ${current_version}; using the source cache ${CSM_CONFIGS}/.source."
            CSM_REPO_PATH="${CSM_CONFIGS}/.source"
        fi
        _ensure_core_source
        local new_core="${CSM_REPO_PATH}/${CSM_CORE_FILE}"

        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would back up ${csm_configs}/${CSM_CORE_FILE} to ${CSM_BACKUPS} and install ${new_core} over it"
        elif [[ ! -f "$new_core" ]]; then
            _log FAIL "No ${CSM_CORE_FILE} to install at ${new_core}; the installed copy is unchanged."
        elif [[ "$core_file_stale" == 1 && "$current_version" != "$installer_version" ]]; then
            _log FAIL "Could not download ${CSM_CORE_FILE} ${installer_version}; the installed copy is unchanged. Check network connectivity and run the update again."
        else
            local backup_dir="${CSM_BACKUPS}"
            $run_priv mkdir -p "$backup_dir"
            local backup_file="${backup_dir}/csm-$(date +%Y%m%d_%H%M%S).sh" backup_tmp
            _log STEP "Backing up current csm.sh to ${backup_file}"
            # The copy is written under a private name and renamed, so a link planted at the backup name is replaced, not followed.
            backup_tmp="$($run_priv mktemp "${backup_dir}/.csm-backup.XXXXXX")"
            $run_priv cp -f "${csm_configs}/${CSM_CORE_FILE}" "$backup_tmp"
            [[ "${system_mode:-0}" == 1 ]] && $run_priv chown "${csm_uid}:${csm_gid}" "$backup_tmp" 2>/dev/null || true
            $run_priv chmod "$mode_conf" "$backup_tmp" 2>/dev/null || true
            $run_priv mv -f "$backup_tmp" "$backup_file"

            # Install updated file (force to ensure overwrite)
            _log STEP "Installing updated csm.sh"
            _install_file "$new_core" "${csm_configs}" "$mode_exec" --force

            did_update=true
        fi
    fi

    # Always refresh symlinks, regardless of whether the script file was replaced.
    if [[ "$dry_run" == 1 ]]; then
        _log INFO "Would ensure ${bin_link} points to ${csm_configs}/${CSM_CORE_FILE}"
    else
        _log STEP "Ensuring symlinks point to csm.sh"
        if [[ "${system_mode:-0}" == 0 ]]; then
            mkdir -p "$(dirname "$bin_link")"
            ln -snf "${csm_configs}/${CSM_CORE_FILE}" "$bin_link"
        else
            $var_sudo ln -snf "${csm_configs}/${CSM_CORE_FILE}" "$bin_link"
            # The home shortcut is only created or re-pointed when nothing else sits at that path.
            if [[ -L "$csm_link" || ! -e "$csm_link" ]]; then
                _as_user ln -snf "${csm_dir}" "$csm_link" 2>/dev/null || true
            fi
        fi
    fi
    _link_sm
    _ensure_user_path

    # CSM_VERSION follows the csm.sh that is installed; user.conf is persisted either way.
    if [[ "$did_update" == true ]]; then
        CSM_VERSION="$installer_version"
    fi
    _write_conf "${csm_configs}/${CSM_CONF_FILE}"

    if [[ "$dry_run" == 1 ]]; then
        _log INFO "DRY-RUN: no changes made."
    elif [[ "$did_update" == true ]]; then
        echo ""
        _log PASS "CSM updated successfully! New version: ${mgn}${installer_version}${rst}"
        _log INFO "Run 'hash -r' (or start a new shell) for the changes to take effect."
    else
        _log INFO "CSM update skipped."
    fi
    exit 0
}

# Stops a --user/--system install when the other tier already holds an install.
_refuse_second_tier() {
    [[ -n "$system_mode_forced" ]] || return 0
    local wanted="$system_mode_forced" other_dir own_dir other_name="system" wanted_name="user"
    [[ "$wanted" == 1 ]] && { other_name="user"; wanted_name="system"; }
    own_dir="$(_discover_csm_dir)"
    system_mode_forced=$((1 - wanted))
    other_dir="$(_discover_csm_dir)"
    system_mode_forced="$wanted"
    # A directory reached without this tier's own csm link belongs to the other tier.
    if [[ -n "$other_dir" && ( "$other_dir" != "$CSM_DIR" || -z "$own_dir" ) ]]; then
        _die "A ${other_name} install already exists at ${other_dir}. Move it with './${script_file} --migrate ${wanted_name}', or remove it first with './${script_file} --remove'."
    fi
}

_install_csm() {
    _vars_setup
    _refuse_sudo_user_install
    _refuse_second_tier
    _check_user_conf "$csm_user_conf"

    if [[ "$csm_installed_version" != "undefined" && "$csm_version" != "$csm_installed_version" ]]; then
        _log INFO "Current version, v-$csm_installed_version, will be replaced with v-$csm_version."
    else
        _log INFO "Container Stack Manager v-${mgn}${csm_version}${rst} - installer starting."
    fi

    if [[ "$forced_mode" == 1 ]]; then
        _log WARN "FORCE MODE ACTIVE: Existing configs will be overwritten and prompts bypassed."
    fi

    # Runtime first: the group step then joins the group of a runtime installed in this run.
    _detect_pkg_manager
    _user_input
    _install_runtime
    _create_group
    _check_service
    _setup_network
    _setup_folders
    _setup_files
    _setup_symlinks
    _ensure_user_path
    _verify_ownership

    echo ""
    if [[ "$dry_run" == 1 ]]; then
        _log INFO "DRY-RUN: no changes made."
        return 0
    fi
    _log PASS "CSM installation complete!"
    echo ""
    _log INFO "Next steps:"
    _log INFO "  1. Edit user.conf      : csm --config edit"
    _log INFO "  2. View your stacks    : csm --list"
    _log INFO "  3. Show commands list  : csm --help"
    if [[ "$group_membership_added" == 1 ]]; then
        echo
        _log WARN "Remember to log out and back in so your $csm_group group membership takes effect."
    fi
}

# =============================================================================
# HELP
# =============================================================================

show_help() {
    _color_setup

    cat <<EOF
${bld}Container Stack Manager (CSM) Installation script

${bld}Syntax:${rst} ${script_path}/${script_file} [options]

${bld}Options:${rst}
    -b | --debug        Enable debug output.
    -d | --dry-run      Dry run mode: show what would be done without making changes.
    -f | --force        Overwrite script and config files without confirmation.
    -h | --help         Show this help message.
    -m | --migrate      Move existing install between user and system. Requires 'system' or 'user' to say which tier to migrate to.
         --system       System install: use /srv/stacks and /usr/local/bin (requires sudo). Refused when a user install exists (use --migrate system).
         --user         [Default mode] User install: use \$HOME/stacks and \$HOME/.local/bin (no sudo). Refused when a system install exists (use --migrate user).
    -r | --remove       Remove the csm.sh core script and its symlinks (add --force to also remove user.conf and the scaffold/env files).
    -u | --update       Update the CSM core script to the latest version.
    -v | --version      Show installer version.

${bld}Usage:${rst}
    cd ${script_path}
    Then run the below example commands:
    ./${script_file} -d          # Dry run to see what would happen
    ./${script_file} -f          # Force user install, skip prompts
    ./${script_file} -fdb        # Force install, dry-run, debug
    ./${script_file} -fu         # Force update CSM core script, skip prompts
    ./${script_file} -m system   # Move an existing user install to system (stops stacks, moves CSM_DIR)
    ./${script_file} -m user     # Move an existing system install to user (stops stacks, moves CSM_DIR)
    ./${script_file} -f --system # Force system install, skip prompts (requires sudo)
    ./${script_file} --remove    # Remove CSM
    ./${script_file} --system    # System install (requires sudo)
    ./${script_file} --update    # Update CSM core script

${bld}Container Stack Manager Installer version:${rst} ${mgn}${csm_version}${rst}
EOF
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    _color_setup
    _detect_os

    # Parse arguments
    local opts
    opts=$(getopt -o bdfhm:ruv -l debug,dry-run,force,help,user,system,migrate:,remove,update,version -n "$0" -- "$@") \
        || { show_help; exit 1; }
    eval set -- "$opts"

    while true; do
        case "$1" in
            -b|--debug)     csm_debug=1; shift ;;
            -d|--dry-run)   dry_run=1; _log INFO "DRY RUN MODE: No changes will be made."; shift ;;
            -f|--force)     forced_mode=1; shift ;;
            -h|--help)      show_help; exit 0 ;;
            -r|--remove)    remove_mode=1; shift ;;
            -u|--update)    update_mode=1; shift ;;
            -v|--version)   _log PASS "Container Stack Manager version: ${mgn}${csm_version}${rst}"; exit 0 ;;
            -m|--migrate)   migrate_mode=1
                case "$2" in
                    system) system_mode=1; system_mode_forced="1" ;;
                    user) system_mode=0; system_mode_forced="0" ;;
                esac
                shift 2
                ;;
            --system)   system_mode=1; system_mode_forced="1"; shift ;;
            --user)     system_mode=0; system_mode_forced="0"; shift ;;
            --) shift; break ;;
        esac
    done

    # Acquire the lock after arg parsing so -d/-h/-v never create lock files.
    if [[ "$dry_run" != "1" ]]; then
        LOCKDIR="${LOCKDIR:-/var/lock}"
        LOCKFILE="$LOCKDIR/csm-install.lock"
        # Fallback to a user-owned lockfile if /var/lock isn't usable (never shared /tmp).
        if [[ ! -d "$LOCKDIR" || ! -w "$LOCKDIR" ]]; then
            mkdir -p "${user_home}/.cache" 2>/dev/null || true
            LOCKFILE="${user_home}/.cache/csm-install.lock"
        # Also fall back, with a warning, if an existing lock file isn't writable.
        elif [[ -e "$LOCKFILE" && ! -w "$LOCKFILE" ]]; then
            _log WARN "Lock file ${ylw}${LOCKFILE}${rst} exists but isn't writable. Creating a user-owned lock instead."
            _log INFO "Remove the stale one with elevated privileges: ${ylw}sudo rm ${LOCKFILE}${rst}"
            mkdir -p "${user_home}/.cache" 2>/dev/null || true
            LOCKFILE="${user_home}/.cache/csm-install.lock"
        fi
        # Refuse symlinks and open in append mode: never truncate an attacker-planted target.
        if [[ -L "$LOCKFILE" ]]; then
            echo "Refusing symlinked lockfile: $LOCKFILE" >&2
            exit 1
        fi
        # A lock file another user left in a sticky directory cannot be opened, even by root.
        if ! { exec 200>>"$LOCKFILE"; } 2>/dev/null; then
            if [[ "$running_as_root" == true ]]; then
                LOCKFILE="/run/csm-install.lock"
            else
                mkdir -p "${user_home}/.cache" 2>/dev/null || true
                LOCKFILE="${user_home}/.cache/csm-install.lock"
            fi
            if [[ -L "$LOCKFILE" ]]; then
                echo "Refusing symlinked lockfile: $LOCKFILE" >&2
                exit 1
            fi
            exec 200>>"$LOCKFILE" || \
                { echo "Cannot open lockfile: $LOCKFILE" >&2; exit 1; }
        fi
        if ! flock -n 200; then
            echo "Another instance of the CSM Installer is already running." >&2
            exit 1
        fi
        trap 'flock -u 200; exec 200>&-' EXIT
    fi

    # For system installs, require root or sudo
    if [[ "$system_mode" == 1 ]] && [[ "$running_as_root" == false ]] && [[ -z "$var_sudo" ]]; then
        _log FAIL "System install requires root or sudo. Use --system only when you need a system-wide install."
        exit 1
    fi

    if [[ "$migrate_mode" == 1 ]] && [[ -z "$system_mode_forced" ]]; then
        _log FAIL "--migrate requires an explicit target: pass 'system' or 'user' to say which mode to migrate to."
        exit 1
    fi

    if [[ "$remove_mode" == 1 ]]; then
        _remove_csm
    elif [[ "$update_mode" == 1 ]]; then
        _update_csm
    elif [[ "$migrate_mode" == 1 ]]; then
        _migrate_csm
    else
        _install_csm
    fi
}

main "$@"
