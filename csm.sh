#!/bin/bash
# =============================================================================
# Container Stack Manager (CSM)
# A unified container stack management tool supporting Docker and Podman
# Author:  Drauku
# License: MIT
# =============================================================================
# Repository file layout (pre-install):
#   ./<repo>/
#   ├── csm.sh              ← Main runtime script (symlinked to /usr/local/bin/csm or ~/.local/bin/csm during install)
#   ├── csm-install.sh      ← One-shot installer (run once; sets up the environment)

#   ├── example.env         ← Example environment template
#   └── README.md           ← Project description and instructions for installation and use.
#
# Installed layout:
#   /srv/stacks/                    ← CSM root directory
#   ├── .backups/
#   │  └── <stack>/
#   │     └── <stack>-YYYYMMDD_HHMMSS.tar.gz  ← backup file for each stack
#   ├── .configs/
#   │  ├── csm.sh                   ← main CSM script containing all helper scripts
#   │  ├── user.conf                ← user configuration variables
#   │  ├── local.env                ← Podman and Docker Local variables
#   │  ├── local.yml                ← example compose.yml for "local" Docker & Podman
#   │  ├── swarm.env                ← Docker Swarm specific variables
#   │  ├── swarm.yml                ← example compose.yml for Docker Swarm only
#   │  └── user.conf                ← user overrides (optional)
#   ├── .secrets/
#   │  └── <variable_name>.secret   ← one secret file per secret variable
#   ├── .templates/
#   │  └── <stack>/                 ← descriptive name of the stack
#   │     ├── compose.yml           ← pre-made compose.yml tailored to work with CSM
#   │     └── example.env           ← variables required for this specific compose.yml
#   └── <stack>/
#      ├── .env                     ← symlinked to the .scope.env / custom .env
#      ├── compose.yml              ← stack containers configuration file
#      └── appdata/                 ← stack appdata directory for each container
# =============================================================================

set -euo pipefail

# =============================================================================
# INITIAL VARIABLE DEFINITIONS
# =============================================================================
readonly script_dir="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")" && pwd)"

csm_debug="${CSM_DEBUG:-0}"     # set to "1" to display debug step messages
csm_cmd=""      # set by _detect_runtime
scope=""        # set by _detect_scope
dry_run=0       # set to 1 to show what would be done without making changes
forced_mode=0   # set to 1 to force-apply permission fixes without prompting
swarm_stacks="" # populated lazily by _get_swarm_stacks / _ensure_csm_state

# Permission modes (symbolic form — compatible with GNU and BSD install)
readonly mode_exec="770"   # executables:  rwxrwx---
readonly mode_conf="660"   # config files: rw-rw----
readonly mode_dirs="700"   # private dirs: rwx------
readonly mode_auth="600"   # secret files: rw-------

# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

_check_cmd() {
    command -v "$1" >/dev/null 2>&1
}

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

_detect_os() {
    os_type=$(uname -s)
    if [[ -z "$os_type" ]]; then
        _log WARN "Unable to detect OS type"
        os_type="unknown"
    fi
}

_get_mode() {
    local file
    file="${1:-}"
    case $os_type in
        Darwin|*BSD)  stat -f '%p' "$file" 2>/dev/null ;;
        Linux)        stat -L -c '%a' "$file" 2>/dev/null ;;
    esac
}

_get_gid() {
    local gid group_name
    group_name="${1:-}"
    gid=""

    case $os_type in
        Darwin|*BSD)
            gid=$(dscl . -read /Groups/"$group_name" PrimaryGroupID 2>/dev/null | awk '{print $2}')
            ;;
        Linux)
            gid=$(getent group "$group_name" | cut -d: -f3)
            ;;
    esac

    # Fallback: try to get from current user's groups
    if [[ -z "$gid" ]]; then
        gid=$(id -G "$USER" 2>/dev/null | tr ' ' '\n' | grep -w "$(id -gn "$USER" 2>/dev/null || echo "$group_name")" | head -1)
    fi

    echo "$gid"
}

_get_group() {
    local gid group_name
    gid="${1:-}"
    group_name=""

    case $os_type in
        Darwin|*BSD)
            group_name=$(dscl . -search /Groups PrimaryGroupID "$gid" 2>/dev/null | head -1 | cut -d: -f1)
            ;;
        Linux)
            group_name=$(getent group "$gid" | cut -d: -f1)
            ;;
    esac

    # Fallback: use id command
    if [[ -z "$group_name" ]]; then
        group_name=$(id -gn "$gid" 2>/dev/null)
    fi

    # Final fallback
    echo "${group_name:-${csm_cmd:-docker}}"
}

_get_uid() {
    local uid user_name
    user_name="${1:-$USER}"
    uid=""

    case $os_type in
        Darwin|*BSD)
            uid=$(dscl . -read /Users/"$user_name" UniqueID 2>/dev/null | awk '{print $2}')
            ;;
        Linux)
            uid=$(getent passwd "$user_name" | cut -d: -f3)
            ;;
    esac

    # Fallback: use id command (POSIX, works everywhere)
    if [[ -z "$uid" ]]; then
        uid=$(id -u "$user_name" 2>/dev/null)
    fi

    echo "$uid"
}

_get_owner() {
    local uid user_name
    uid="${1:-}"
    user_name=""

    case $os_type in
        Darwin|*BSD)
            user_name=$(dscl . -search /Users UniqueID "$uid" 2>/dev/null | head -1 | cut -d: -f1)
            ;;
        Linux)
            user_name=$(getent passwd "$uid" | cut -d: -f1)
            ;;
    esac

    # Fallback: use id command
    if [[ -z "$user_name" ]]; then
        user_name=$(id -un "$uid" 2>/dev/null)
    fi

    # Final fallback
    echo "${user_name:-$USER}"
}

# Clean Docker/Podman port strings (removes 0.0.0.0, [::], *, dedupes, trims trailing comma)
clean_ports() {
    sed 's/0\.0\.0\.0://g; s/\[::\]://g; s/\*://g' <<<"$1" |
        tr ',' '\n' | sort -u | tr '\n' ',' | sed 's/,$//' || true
}

# Lazy cached, non-fatal check for whether "$csm_cmd compose" actually works.
_detect_compose_plugin() {
    if [[ -v _compose_checked ]]; then
        return "${_compose_ok:-1}"
    fi

    if "$csm_cmd" compose version >/dev/null 2>&1; then
        declare -g _compose_checked=1 _compose_ok=0
    else
        declare -g _compose_checked=1 _compose_ok=1
    fi
    return "$_compose_ok"
}

# Fatal wrapper for call sites that have no fallback without compose.
_require_compose_plugin() {
    _detect_compose_plugin && return 0
    _log EXIT "'${csm_cmd} compose' is not available (the compose plugin may be missing). Install ${csm_cmd} compose plugin, or set CSM_RUNTIME to a working runtime in user.conf."
}

_detect_runtime() {
    [[ -v csm_cmd && -n "$csm_cmd" ]] && return 0

    _log STEP "_detect_runtime: probing container runtimes..."

    if _check_cmd podman && podman compose version >/dev/null 2>&1; then
        declare -g csm_cmd="podman"
        _log STEP "_detect_runtime: using podman"
    elif _check_cmd docker && docker compose version >/dev/null 2>&1; then
        declare -g csm_cmd="docker"
        _log STEP "_detect_runtime: using docker"
    elif _check_cmd docker; then
        # Docker is present but compose subcommand may be separate plugin
        declare -g csm_cmd="docker"
        _log STEP "_detect_runtime: using docker (fallback)"
    elif _check_cmd podman; then
        declare -g csm_cmd="podman"
        _log STEP "_detect_runtime: using podman (fallback)"
    else
        _log EXIT "No supported container runtime (docker/podman) found."
    fi
}

# Prints the host path of the runtime's API socket. Rootless Podman keeps its
# socket under the user's runtime dir, not /var/run.
_runtime_socket() {
    _detect_runtime
    if [[ "${csm_cmd}" != "podman" ]]; then
        printf '/var/run/docker.sock\n'
    elif [[ "$(id -u)" -eq 0 ]]; then
        printf '/run/podman/podman.sock\n'
    else
        printf '%s/podman/podman.sock\n' "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    fi
}

_detect_swarm() {
    if [[ -v swarm_active ]]; then
        [[ "$swarm_active" == "true" ]] && return 0 || return 1
    fi

    if [[ "${csm_cmd:-}" == "podman" ]]; then
        _log STEP "_detect_swarm: podman detected, skipping"
        declare -g swarm_active=false
        declare -g swarm_state="inactive"
        return 1
    fi

    local state
    state="$(docker info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null || echo "inactive")"
    _log STEP "_detect_swarm: swarm state=$state"
    if [[ "$state" == "active" ]]; then
        declare -g swarm_active=true
        declare -g swarm_state="$state"
        return 0
    fi
    declare -g swarm_active=false
    declare -g swarm_state="$state"
    return 1
}

# Lazy cached check for the Docker Swarm ingress network (used as a heuristic for swarm mode)
_has_swarm_ingress() {
    if [[ -v swarm_ingress_checked ]]; then
        return "${swarm_has_ingress:-1}"
    fi

    local has_ingress=1
    if docker network inspect ingress >/dev/null 2>&1; then
        has_ingress=0
    fi
    declare -g swarm_has_ingress="$has_ingress"
    declare -g swarm_ingress_checked=1
    return "$has_ingress"
}

# =============================================================================
# CENTRAL STATE INITIALIZATION (authoritative lazy initialization point)
# =============================================================================
# Expensive runtime/swarm/identity detection funnels through here so it runs at most once per invocation.

# Lightweight identity initialization (gid/uid etc.)
_ensure_identity() {
    if [[ ! -v csm_gid || -z "$csm_gid" ]]; then
        if _is_system_install; then
            declare -g csm_gid="${CSM_GID:-$(_get_gid "${csm_cmd:-docker}")}"
        else
            declare -g csm_gid="$(id -g)"
        fi
    fi
    if [[ ! -v csm_uid || -z "$csm_uid" ]]; then
        declare -g csm_uid="${CSM_UID:-$(_get_uid)}"
    fi
    if [[ ! -v csm_group || -z "$csm_group" ]]; then
        declare -g csm_group="$(_get_group "${csm_gid:-}")"
    fi
    if [[ ! -v csm_owner || -z "$csm_owner" ]]; then
        declare -g csm_owner="$(_get_owner "${csm_uid:-}")"
    fi
}

_ensure_csm_state() {
    # Idempotent: safe to call multiple times
    if [[ "${_csm_state_initialized:-}" == "1" ]]; then
        return 0
    fi

    _detect_runtime          # sets csm_cmd (lazy inside)
    _detect_swarm || true    # sets swarm_active + swarm_state; non-zero when swarm is inactive

    if [[ "${swarm_active}" == "true" ]]; then
        swarm_stacks="$(_get_swarm_stacks)"
    else
        swarm_stacks=""
    fi

    _ensure_identity         # gid/uid/group/owner (lazy inside)

    declare -g _csm_state_initialized=1
}

_check_prereqs() {
    _log STEP "_check_prereqs: checking container runtime, permissions, and group..."

    _ensure_csm_state

    _log STEP "_check_prereqs: swarm_active=$swarm_active"

    # Validate/ensure identity (in case user.conf overrode values)
    if [[ -z "${csm_gid:-}" ]]; then
        csm_gid="$(_get_gid "${csm_group:-docker}")"
    fi
    if [[ -z "$csm_gid" ]]; then
        _log EXIT "Container group '${cyn}$csm_group${rst}' not found or GID cannot be determined."
    fi

    if [[ -z "${csm_uid:-}" ]]; then
        csm_uid="${SUDO_UID:-$(id -u "$USER" 2>/dev/null || id -u)}"
    fi
    if [[ -z "$csm_uid" ]]; then
        _log EXIT "Unable to determine user UID."
    fi

    _log STEP "_check_prereqs: csm_group=$csm_group csm_gid=$csm_gid csm_uid=$csm_uid"

    # Check stacks directory permissions (now that uid/gid are known)
    _ensure_perms "$csm_dir"

    # Check backups directory existence
    if [[ ! -d "$csm_backups" ]]; then
        _log WARN "Backups directory not found: ${ylw}$csm_backups${rst} (run csm-install.sh to repair)"
    fi
}

_confirm_yes() {
    local prompt="${1:-Are you sure?}"
    read -r -p "${ylw}${bld} ${prompt} [Y/n]: ${rst}" reply
    if [[ -z "${reply}" || "${reply,,}" == "y" ]]; then return 0; fi
    return 1 # Explicitly return 1 so the script doesn't crash
}

_confirm_no() {
    local prompt="${1:-Are you sure?}"
    read -r -p "${red}${bld} ${prompt} [y/N]: ${rst}" reply
    if [[ "${reply,,}" == "y" ]]; then return 0; fi
    return 1 # Explicitly return 1
}

# =============================================================================
# CONFIGURATION
# =============================================================================

# Parses KEY=VALUE without sourcing; only allowlisted CSM_* keys are honored.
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
        line="${line%$'\r'}"                                   # strip CRLF
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        line="${line#export }"                                 # tolerate 'export KEY=...'
        [[ "$line" == *=* ]] || continue
        key="${line%%=*}"
        key="${key//[[:space:]]/}"                             # tolerate 'KEY = value'
        value="${line#*=}"
        ok=0
        for a in "${allowed[@]}"; do [[ "$key" == "$a" ]] && { ok=1; break; }; done
        if [[ "$ok" != 1 ]]; then
            _log WARN "_load_conf: ignoring unknown config key in ${ylw}$conf_file${rst}: ${key}"
            _csm_conf_drift=1
            continue
        fi
        # An already-exported env var wins over the conf file value (Defaults < user.conf < env).
        if declare -p "$key" 2>/dev/null | grep -q '^declare -x '; then
            _log STEP "_load_conf: ${key} is set in the environment; keeping env value over ${conf_file}"
            continue
        fi
        # Strip surrounding quotes and unescape; never evaluate the value.
        if [[ "$value" =~ $_dq ]]; then
            value="${BASH_REMATCH[1]}"
            value="${value//\\\"/\"}"                          # \" -> "
            value="${value//\\\$/\$}"                          # \$ -> $
            value="${value//\\\`/\`}"                          # \` -> `
            value="${value//\\\\/\\}"                          # \\ -> \  (must be last)
        elif [[ "$value" =~ $_sq ]]; then
            value="${BASH_REMATCH[1]}"
        else
            value="${value#"${value%%[![:space:]]*}"}"        # ltrim
            value="${value%%[[:space:]]#*}"                    # strip inline comment
            value="${value%"${value##*[![:space:]]}"}"         # rtrim
        fi
        printf -v "$key" '%s' "$value"                         # global assignment, no eval
    done < "$conf_file"
}

_setup_variables() {
    local config_files=(
        "${script_dir}/user.conf"
        "${HOME}/.config/csm/user.conf"
    )
    local _csm_conf_drift=0

    for config in "${config_files[@]}"; do
        if [[ -f "$config" ]]; then
            _load_conf "$config"
            _log STEP "_setup_variables: loaded $config"
        fi
    done

    if [[ "$_csm_conf_drift" == 1 ]]; then
        _log INFO "user.conf has deprecated/unrecognized keys — run ${ylw}csm -v u${rst} to migrate it to the current format."
    fi

    # Directory variables (cheap)
    csm_dir="${CSM_DIR:-/srv/stacks}"
    csm_backups="${CSM_BACKUPS:-${csm_dir}/.backups}"
    csm_configs="${CSM_CONFIGS:-${csm_dir}/.configs}"
    csm_secrets="${CSM_SECRETS:-${csm_dir}/.secrets}"
    csm_templates="${CSM_TEMPLATES:-${csm_dir}/.templates}"

    # Use central lazy identity initialization
    _ensure_identity

    csm_net_external="${CSM_NET_EXTERNAL:-external_edge}"
    csm_net_internal="${CSM_NET_INTERNAL:-internal_only}"
    csm_network="$csm_net_external"
    csm_version="${CSM_VERSION:-unknown}"
}

# find(1) prune clause: skip container-managed appdata/certs and separately-managed .secrets.
readonly -a _csm_perm_prune=(-type d \( -name 'appdata' -o -name 'certs' -o -name '.secrets' \) -prune -o)

# Applies the standard scheme under $1: dirs get mode $2 (+ setgid if 2770), files get 660
# (*.sh keeps 770), .secrets/ dir gets 700. Never touches ownership or certs/.secrets contents.
_apply_standard_perms() {
    local target="$1" dir_mode="$2"
    find "$target" "${_csm_perm_prune[@]}" -type f ! -name '*.sh' -exec chmod 660 {} + 2>/dev/null || true
    find "$target" "${_csm_perm_prune[@]}" -type f -name '*.sh' -exec chmod 770 {} + 2>/dev/null || true
    find "$target" "${_csm_perm_prune[@]}" -type d -exec chmod "$dir_mode" {} + 2>/dev/null || true
    [[ "$dir_mode" == "2770" ]] \
        && { find "$target" "${_csm_perm_prune[@]}" -type d -exec chmod g+s {} + 2>/dev/null || true; }
    [[ -d "${target}/.secrets" ]] && chmod 700 "${target}/.secrets" 2>/dev/null || true
}

# True for a system install (/srv/stacks-style, shared via setgid).
_is_system_install() {
    local _is_system="${CSM_SYSTEM_INSTALL:-0}"
    local _resolved
    _resolved="$(readlink -f "$csm_dir" 2>/dev/null || echo "$csm_dir")"
    if [[ "$_is_system" != 1 ]] && [[ "$_resolved" == /srv/* || "$_resolved" == /opt/* || "$_resolved" == /usr/* ]]; then
        _is_system=1
    fi
    [[ "$_is_system" == 1 ]]
}

_ensure_perms() {
    local target="${1:-}"
    _log STEP "_ensure_perms: ensuring correct permissions on $target"

    if [[ ! -d "$target" ]]; then
        _log WARN "Directory not found: ${ylw}$target${rst}"
        return 1
    fi

    # User installs don't use setgid — only system installs need the setgid 2770 scheme.
    # A user install that started life as a system install (migrated) may still carry
    # the setgid bit; that's harmless there, so 2770 is accepted alongside 770.
    local expected_mode="770"
    local -a acceptable_modes=("770" "2770")
    if _is_system_install; then
        expected_mode="2770"
        acceptable_modes=("2770")
    fi

    local mode
    mode="$(_get_mode "$target")"
    if [[ -z "$mode" ]]; then
        _log WARN "Unable to get permissions for ${ylw}$target${rst}"
        _log WARN "Fix manually: ${ylw}chmod -R ${expected_mode} \"$target\" && find \"$target\" -type f -exec chmod 660 {} +${rst}"
        return 1
    fi

    local _m
    for _m in "${acceptable_modes[@]}"; do
        if [[ "$mode" == "$_m" ]]; then
            _log STEP "_ensure_perms: permissions already correct"
            return 0
        fi
    done

    _log WARN "Directory ${ylw}$target${rst} has mode ${ylw}$mode${rst} (expected ${expected_mode})."

    local should_fix=false
    if [[ "$forced_mode" == 1 ]]; then
        should_fix=true
    elif [[ "$target" == "$csm_dir" ]]; then
        if _confirm_yes "Should I run ${cyn}chmod -R${rst} for the incorrectly permissioned stacks folder?"; then
            should_fix=true
        fi
    else
        # e.g. a newly created stack directory
        if _confirm_yes "Fix permissions on $target?"; then
            should_fix=true
        fi
    fi

    if [[ "$should_fix" == true ]]; then
        _log STEP "_ensure_perms: applying permission fixes (chmod -R + batched find for speed)"
        if [[ "$dry_run" == 1 ]]; then
            _log INFO "Would correct permissions on ${ylw}$target${rst}"
            return 0
        fi

        _log INFO "Skipping: ${ylw}appdata/${rst} (container-owned), ${ylw}certs/${rst} and ${ylw}.secrets/${rst} (managed separately)"

        _apply_standard_perms "$target" "$expected_mode"

        _log PASS "Permissions corrected on ${ylw}$target${rst}"
    else
        _log WARN "Left ${ylw}$target${rst} with non-standard permissions."
    fi
}

stack_fix_perms() {
    local stack_name="${1:-}"
    _ensure_csm_state

    local target
    if [[ -n "$stack_name" ]]; then
        target="$(_get_stack_dir "$stack_name")"
        [[ -d "$target" ]] || _log EXIT "Stack '${cyn}$stack_name${rst}' not found at ${ylw}$target${rst}"
    else
        target="$csm_dir"
    fi

    local expected_mode="770"
    _is_system_install && expected_mode="2770"

    _log INFO "Fixing permissions on ${ylw}$target${rst}"
    _log INFO "Skipping: ${ylw}appdata/${rst} (container-owned), ${ylw}certs/${rst} (700/600), ${ylw}.secrets/${rst} (700/600)"

    if [[ "${dry_run:-0}" == "1" ]]; then
        _log INFO "Would apply: dirs=${ylw}${expected_mode}$( [[ "$expected_mode" == "2770" ]] && echo "+setgid" )${rst}  files=${ylw}660${rst}  scripts=${ylw}770${rst}"
        _log INFO "Would apply: ${ylw}.secrets/${rst}=700  ${ylw}.secrets/*${rst}=600  ${ylw}certs/${rst}=700  ${ylw}certs/*${rst}=600"
        return 0
    fi

    _apply_standard_perms "$target" "$expected_mode"

    if [[ -d "${target}/.secrets" ]]; then
        find "${target}/.secrets" -type f -exec chmod 600 {} +
    fi

    # certs: directory 700, files 600.
    find "$target" -type d -name 'certs' -exec chmod 700 {} +
    find "$target" -path '*/certs/*' -type f -exec chmod 600 {} +

    # Only chown when running as root; prune keeps container-owned UIDs intact.
    if [[ "$(id -u)" -eq 0 ]]; then
        # -h: never dereference symlinks, so a planted link can't redirect the chown.
        find "$target" "${_csm_perm_prune[@]}" -exec chown -h "${csm_uid}:${csm_gid}" {} + 2>/dev/null \
            || _log WARN "chown failed on ${ylw}$target${rst}"
    else
        _log WARN "Not running as root — skipping chown. Re-run with sudo to fix ownership."
    fi

    _log PASS "Permissions corrected on ${ylw}$target${rst}"
}

_require_name() {
    if [[ -z "${1:-}" ]]; then _log EXIT "Stack name is required."; fi
    # Strict allowlist: blocks path traversal ('/', '..'), hidden names, and shell metacharacters.
    if [[ ! "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
        _log EXIT "Invalid stack name '${cyn}$1${rst}': must start with a letter or digit and contain only letters, digits, '_', '.', '-'."
    fi
    _log STEP "_require_name: ${1:-}"
    echo "${1:-}"
}

_get_stack_dir() {
    local stack_name dir
    stack_name="$(_require_name "${1:-}")"
    dir="${csm_dir}/${stack_name}"
    _log STEP "_get_stack_dir: $dir"
    echo "$dir"
}

# Echoes NUL-delimited paths of top-level stack directories under $1 (excludes dotdirs).
_list_stack_dirs() {
    find "$1" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -print0 2>/dev/null
}

# Returns the first compose file found, in priority order.
# Falls back to any *-compose.yaml/yml file and creates a compose.yaml symlink
# so bare docker/podman compose commands still work in that directory.
_find_compose_file() {
    local dir="$1" f
    # compose.yaml/yml have no prefix — not matched by the glob below
    for f in compose.yaml compose.yml; do
        [[ -f "$dir/$f" ]] && echo "$dir/$f" && return 0
    done
    # *-compose.yaml/yml catches docker-compose.*, podman-compose.*, appname-compose.*
    for f in "$dir"/*-compose.yaml "$dir"/*-compose.yml; do
        [[ -f "$f" ]] || continue
        if [[ ! -e "$dir/compose.yaml" ]]; then
            ln -sf "$(basename "$f")" "$dir/compose.yaml" 2>/dev/null \
                && _log STEP "_find_compose_file: created compose.yaml -> $(basename "$f")"
        fi
        echo "$f" && return 0
    done
    return 1
}

_require_compose() {
    local stack_name stack_dir file
    stack_name="$(_require_name "${1:-}")"
    stack_dir="${csm_dir}/${stack_name}"
    _log STEP "_require_compose: searching $stack_dir"
    file="$(_find_compose_file "$stack_dir")" \
        || _log EXIT "No compose file found in ${ylw}$stack_dir${rst}"
    echo "$file"
}

_stack_validate() {
    local stack_name stack_dir
    stack_name="${1:-}"
    stack_dir="$(_get_stack_dir "$stack_name")"
    if [[ ! -d "$stack_dir" ]]; then
        _log EXIT "Stack '${cyn}$stack_name${rst}' not found at ${ylw}$stack_dir${rst}"
    fi
    echo "$stack_name $stack_dir"
}

_detect_scope() {
    local stack_name stack_dir
    stack_name="${1:-}"
    stack_dir="$(_get_stack_dir "$stack_name")"
    _log STEP "_detect_scope: stack_name=$stack_name, stack_dir=$stack_dir"

    # Podman has no swarm — always local
    if [[ "$csm_cmd" == "podman" ]]; then
        _log STEP "_detect_scope: podman -> local"; scope="local"
        return 0
    fi

    # Explicit marker files override auto-detect
    if [[ -f "${stack_dir}/.local" ]]; then
        _log STEP "_detect_scope: .local marker found -> local"; scope="local"
        return 0
    fi
    if [[ -f "${stack_dir}/.swarm" ]]; then
        _log STEP "_detect_scope: .swarm marker found -> swarm"; scope="swarm"
        return 0
    fi

    # Check swarm status, otherwise set local scope
    if [[ "${swarm_active:-false}" == "true" ]]; then
        # Swarm is active, now check if stack is deployed
        if <<<"$swarm_stacks" grep -qw "$stack_name"; then
            _log STEP "_detect_scope: stack found in swarm_stacks -> swarm"
            scope="swarm"
            return 0
        fi
        # Ingress presence is node-wide, not per-stack; use a .swarm marker to force scope.
    else
        _log STEP "_detect_scope: swarm inactive -> local"; scope="local"
        return 0
    fi

    # Default fallback
    _log STEP "_detect_scope: default -> local"
    scope="local"
    return 0
}

# =============================================================================
# STACK LIFECYCLE (public)
# =============================================================================

# Creates one stack from the scope's template, or from a named app-stack
# template when $3 is set. Returns non-zero when the stack already exists so a
# multi-name run keeps going.
_create_one_stack() {
    local stack_name="$1" target_scope="$2" template_name="${3:-}"
    local stack_dir temp_compose temp_env
    stack_dir="$(_get_stack_dir "$stack_name")"

    if [[ -n "$template_name" ]]; then
        # Scaffold from a fetched template instead of the built-in scope scaffold.
        local _tdir
        _tdir="$(_tmpl_ensure_cached "$template_name")" \
            || _log EXIT "Could not obtain template '${cyn}${template_name}${rst}'."
        temp_compose="${_tdir}/compose.yml"
        temp_env="${_tdir}/.env"
        _log STEP "stack_create: using template '${template_name}' from ${_tdir}"
    else
        temp_compose="$csm_configs/${target_scope}.yml"
        temp_env="$csm_configs/${target_scope}.env"
    fi

    _log STEP "stack_create: name=$stack_name, dir=$stack_dir, scope=$target_scope"
    if [[ -d "$stack_dir" ]]; then
        _log WARN "Stack '${cyn}$stack_name${rst}' already exists at ${ylw}$stack_dir${rst}; skipping."
        return 1
    fi

    _log STEP "stack_create: creating directories..."
    install -o "$csm_uid" -g "$csm_gid" -m "$mode_exec" -d "$stack_dir"

    local reverse_proxy_list=(
        traefik
        caddy
        caddy-manager
        caddymanager
        nxpm
        nginx-proxy-manager
        npm
        haproxy
    )
    for app_name in "${reverse_proxy_list[@]}"; do
        if [[ "${stack_name}" == "${app_name}" ]]; then
            install -o "$csm_uid" -g "$csm_gid" -m "$mode_dirs" -d "$stack_dir"/certs
        fi
    done

    # Handle Compose File
    if [[ -f "$temp_compose" ]]; then
        _log STEP "stack_create: copying template $temp_compose"
        install -o "$csm_uid" -g "$csm_gid" -m "$mode_conf" "$temp_compose" "$stack_dir/compose.yml"

        # Inject the dynamic network name into the static template
        sed -i.bak "s/CSM_NETWORK_PLACEHOLDER/${csm_network}/g" "$stack_dir/compose.yml"
        rm -f "$stack_dir/compose.yml.bak"

        if [[ -n "$template_name" ]]; then
            _log INFO "compose.yml was scaffolded from template '${cyn}${template_name}${rst}' — review and edit ${ylw}$stack_dir/compose.yml${rst} before deploying."
        else
            _log INFO "compose.yml was scaffolded from the default ${target_scope}.yml template (currently a 'traefik/whoami' example) — review and edit ${ylw}$stack_dir/compose.yml${rst} before deploying."
        fi
    else
        _log WARN "Template not found: ${ylw}$temp_compose${rst}. Falling back to internal boilerplate."
        cat > "${stack_dir}/compose.yml" <<EOF
networks:
  ${csm_network}:
    external: true

services:
  # Add your service definitions here
  app:
    image: repo/imagename:latest
    restart: unless_stopped
    networks:
        - ${csm_network}
EOF
    fi

    # Handle Env File
    if [[ -f "$temp_env" ]]; then
        _log STEP "stack_create: copying env template $temp_env"
        install -o "$csm_uid" -g "$csm_gid" -m "$mode_conf" "$temp_env" "$stack_dir/.env"
    else
        _log STEP "stack_create: no template found, creating empty .env"
        : > "${stack_dir}/.env"
    fi

    _log STEP "stack_create: fixing permissions"
    _ensure_perms "$stack_dir"

    # If a template wrote an appname-convention file, ensure the compose.yaml symlink now
    _find_compose_file "$stack_dir" >/dev/null || true

    # Lock in the scope with a marker file
    _log STEP "stack_create: dropping .$target_scope marker file"
    touch "$stack_dir/.$target_scope"

    _log PASS "Stack '${cyn}$stack_name${rst}' created at ${ylw}${stack_dir}${rst} [Scope: ${mgn}$target_scope${rst}]"
}

stack_create() {
    local target_scope="" arg
    local -a names=()

    for arg in "$@"; do
        case "$arg" in
            --local)     target_scope="local" ;;
            --swarm)     target_scope="swarm" ;;
            local|swarm) _log EXIT "Set the scope with '${mgn}--${arg}${rst}'; a bare '${arg}' reads as a stack name." ;;
            -*)          _log EXIT "Unknown option for create: '${mgn}${arg}${rst}'" ;;
            "")          ;;
            *)           names+=("$arg") ;;
        esac
    done

    if [[ "${#names[@]}" -eq 0 ]]; then
        _log EXIT "No stack name given. Usage: ${ylw}csm create <stack> [<stack>...] [--local|--swarm]${rst}"
    fi

    # Scope applies to every name in the run; swarm only when the cluster shows ingress.
    if [[ -z "$target_scope" ]]; then
        if _has_swarm_ingress; then
            _log STEP "stack_create: ingress network found, defaulting to swarm"
            target_scope="swarm"
        else
            target_scope="local"
        fi
    fi

    local n created=0 skipped=0
    for n in "${names[@]}"; do
        if _create_one_stack "$n" "$target_scope"; then
            created=$((created + 1))
        else
            skipped=$((skipped + 1))
        fi
    done

    if [[ "${#names[@]}" -gt 1 ]]; then
        _log INFO "Created ${created} of ${#names[@]} stack(s) [Scope: ${mgn}${target_scope}${rst}]"
        if [[ "$skipped" -gt 0 ]]; then
            _log WARN "${skipped} stack(s) already existed and were skipped."
        fi
    fi
}

stack_rename() {
    local old_name old_dir new_name new_dir
    old_name="${1:-}"
    old_dir="$(_get_stack_dir "$old_name")"
    new_name="${2:-}"
    new_dir="$(_get_stack_dir "$new_name")"

    if [[ -d "$new_dir" ]]; then
        _log EXIT "Stack '${cyn}$new_name${rst}' already exists at ${ylw}$new_dir${rst}"
    fi
    if [[ ! -d "$old_dir" ]]; then
        _log EXIT "Stack '${cyn}$old_name${rst}' not found at ${ylw}$old_dir${rst}"
    fi
    mv "$old_dir" "$new_dir"
    _log PASS "Stack '${cyn}$old_name${rst}' renamed to '${cyn}$new_name${rst}'."
}

stack_edit() {
    local stack_name stack_dir file
    read -r stack_name stack_dir <<< "$(_stack_validate "${1:-}")"
    file="$(_require_compose "$stack_name")"
    "${EDITOR:-vi}" "$file"
}

# Reports why a backup failed: tar's own message, then the conditions that
# usually explain it (space, destination writability, unreadable source files).
_backup_diagnose() {
    local rc="$1" err_file="$2" src_dir="$3" dest_dir="$4"

    case "$rc" in
        1) _log WARN "tar exit 1: some files changed while being read (the stack is running)." ;;
        2) _log WARN "tar exit 2: fatal error, the archive is incomplete." ;;
        *) _log WARN "tar exit ${rc}." ;;
    esac

    if [[ -s "$err_file" ]]; then
        _log INFO "tar reported:"
        local line shown=0
        while IFS= read -r line && [[ "$shown" -lt 10 ]]; do
            printf '        %s\n' "$line"
            shown=$((shown + 1))
        done < "$err_file"
        local total extra
        total="$(wc -l < "$err_file" 2>/dev/null || echo 0)"
        extra=$((total - shown))
        if [[ "$extra" -gt 0 ]]; then
            printf '        ... %s more line(s)\n' "$extra"
        fi
    else
        _log INFO "tar produced no error output."
    fi

    # du and find exit non-zero on the very paths being diagnosed, so ignore status.
    local src_size avail
    src_size="$(du -sh "$src_dir" 2>/dev/null | cut -f1)" || true
    avail="$(df -h "$dest_dir" 2>/dev/null | awk 'NR==2 {print $4}')" || true
    _log INFO "Source ${src_dir} is ${src_size:-unknown}; ${avail:-unknown} free on ${dest_dir}."

    [[ -w "$dest_dir" ]] || _log WARN "No write permission on ${dest_dir} (running as $(id -un))."

    local unreadable
    unreadable="$(find "$src_dir" ! -readable -print 2>/dev/null | wc -l)" || true
    if [[ "${unreadable:-0}" -gt 0 ]]; then
        _log WARN "${unreadable} unreadable path(s) under ${src_dir}; container-owned files need sudo."
        find "$src_dir" ! -readable -print 2>/dev/null | head -n 5 | while IFS= read -r line; do
            printf '        %s\n' "$line"
        done || true
    fi

    # Diagnostics must never decide the caller's exit status.
    return 0
}

stack_backup() {
    if [[ -z "${1:-}" ]]; then
        if ! _confirm_yes "No stack specified. Back up ${mgn}ALL${ylw} stacks in ${csm_dir}?"; then
            _log INFO "Cancelled."
            return 0
        fi
        local d count=0
        while IFS= read -r -d '' d; do
            stack_backup "$(basename "$d")" || true
            count=$((count + 1))
        done < <(_list_stack_dirs "$csm_dir")
        _log PASS "Backed up ${count} stack(s)."
        return 0
    fi

    local stack_name stack_dir ts backup_dir backup_file
    read -r stack_name stack_dir <<< "$(_stack_validate "${1:-}")"
    stack_name="${stack_name%/}"

    ts="$(date +%Y%m%d_%H%M%S)"
    backup_dir="${csm_backups}/${stack_name}"
    backup_file="${backup_dir}/${stack_name}_${ts}.tar.gz"

    if ! mkdir -p "$backup_dir" 2>/dev/null; then
        _log FAIL "Cannot create backup directory: ${ylw}${backup_dir}${rst}"
        [[ -w "$csm_backups" ]] || _log WARN "No write permission on ${csm_backups} (running as $(id -un))."
        return 1
    fi

    local tar_err tar_rc=0
    # Guard mktemp: an empty tar_err would send tar's stderr to a bad redirect.
    tar_err="$(mktemp)" || _log EXIT "Unable to create a temporary file for backup diagnostics."
    tar -czf "$backup_file" -C "$csm_dir" "$stack_name" 2>"$tar_err" || tar_rc=$?

    if [[ "$tar_rc" -eq 0 ]]; then
        _log PASS "Backup created: ${ylw}$backup_file${rst} ($(du -h "$backup_file" 2>/dev/null | cut -f1))"
        rm -f "$tar_err"
    else
        _log FAIL "Backup failed: ${ylw}$backup_file${rst}"
        _backup_diagnose "$tar_rc" "$tar_err" "${stack_dir}" "$backup_dir"
        rm -f "$tar_err"
        # An exit-1 archive is written but inconsistent; a fatal one is not usable.
        if [[ "$tar_rc" -eq 1 ]]; then
            _log INFO "Incomplete archive kept at ${backup_file} for inspection."
        else
            rm -f "$backup_file"
        fi
        return 1
    fi

    # Retention: prune backups older than CSM_BACKUP_MAX_AGE days (0 = keep forever).
    local max_age="${CSM_BACKUP_MAX_AGE:-30}"
    if [[ ! "$max_age" =~ ^[0-9]+$ ]]; then
        _log WARN "Invalid CSM_BACKUP_MAX_AGE '${ylw}$max_age${rst}', using 30."
        max_age=30
    fi
    if (( max_age > 0 )); then
        local pruned
        pruned="$(find "$backup_dir" -maxdepth 1 -type f -name "${stack_name}_*.tar.gz" \
            -mtime "+${max_age}" -print -delete | wc -l)"
        (( pruned > 0 )) && _log INFO "Pruned ${ylw}$pruned${rst} backup(s) older than ${ylw}$max_age${rst} days."
    fi
}

stack_recreate() {
    local stack_name stack_dir
    read -r stack_name stack_dir <<< "$(_stack_validate "${1:-}")"

    _log WARN "This will delete the current stack directory and create a clean stack with the same name."
    if ! _confirm_no "Confirm RECREATE for '${cyn}$stack_name${rst}'?"; then _log INFO "Cancelled."; return 0; fi

    stack_delete "$stack_name" "force"
    stack_create "$stack_name"
}

stack_delete() {
    local stack_name stack_dir
    read -r stack_name stack_dir <<< "$(_stack_validate "${1:-}")"

    _log WARN "This will remove containers, BACKUP the stack, then PERMANENTLY DELETE '${cyn}$stack_name${rst}' and ALL data."
    if ! _confirm_no "Confirm DELETE of ${cyn}$stack_dir${red} (with backup)?"; then
    _log INFO "Delete operation cancelled."; return 0; fi

    stack_ops "down" "$stack_name"
    stack_backup "$stack_name"
        rm -rf "$stack_dir"
    _log PASS "Stack '${cyn}$stack_name${rst}' backed up and deleted."
}

stack_purge() {
    local target_stacks backups_deleted stack_dir d purge_all=false
    target_stacks=("$@")
    backups_deleted=false

    if [[ ${#target_stacks[@]} -eq 0 ]]; then
        purge_all=true
        _log WARN "No stacks specified. Gathering ${mgn}ALL${ylw} stacks for purge."
        if ! _confirm_no "Are you sure you want to iterate through ${ylw}ALL${red} stacks?"; then
            _log INFO "Cancelled."
            return 0
        fi
        while IFS= read -r -d '' d; do
            target_stacks+=("$(basename "$d")")
        done < <(_list_stack_dirs "$csm_dir")
        if [[ ${#target_stacks[@]} -eq 0 ]]; then
            _log INFO "No stacks found in ${ylw}$csm_dir${rst}."
            return 0
        fi

        _log WARN "${red}This will PERMANENTLY DELETE ALL CONTAINERS AND ALL DATA${ylw} for: ${target_stacks[*]}"
        _log WARN "Backups will ${grn}NOT${ylw} be deleted — remove ${csm_backups} manually if you also want those gone."
        if ! _confirm_no "Confirm: PURGE ALL ${#target_stacks[@]} STACKS AND THEIR DATA? This cannot be undone."; then
            _log INFO "Cancelled."
            return 0
        fi
    fi

    for stack in "${target_stacks[@]}"; do
        stack_dir="$(_get_stack_dir "$stack")"
        if [[ ! -d "$stack_dir" ]]; then continue; fi

        stack_ops "down" "$stack"
        if _confirm_no "Permanently delete '${cyn}$stack${red}' folder and ${ylw}ALL${red} associated data?"; then
            rm -rf "$stack_dir"
        else
            _log INFO "Skipping ${cyn}$stack${rst}."
            continue
        fi

        # Nuclear option - delete backups. Never offered during a bulk purge-all.
        if [[ "$purge_all" == false ]] && [[ -d "$csm_backups/$stack" ]] \
            && _confirm_no "Also DELETE ${ylw}ALL${red} ${cyn}$stack${red} BACKUPS in ${blu}$csm_backups/$stack${red}? This is ${mgn}IRREVERSIBLE${red}!"
        then
            rm -rf "$csm_backups/$stack"
            backups_deleted=true
            _log PASS "All ${cyn}$stack${rst} backups deleted."
        fi
        _log PASS "Stack '${cyn}$stack${rst}' purged."
    done
}

# =============================================================================
# STACK OPERATIONS (public)
# =============================================================================

# Exports KEY=VALUE pairs from an .env file without sourcing/evaluating it.
_load_stack_env() {
    local env_file="$1" line key value
    [[ -f "$env_file" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"                                   # strip CRLF
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        line="${line#export }"                                 # tolerate 'export KEY=...'
        if [[ "$line" != *=* ]]; then
            _log WARN "Skipping malformed line in ${ylw}$env_file${rst}: ${line}"
            continue
        fi
        key="${line%%=*}"
        value="${line#*=}"
        if [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            # Strip one layer of surrounding quotes; never evaluate the value.
            if [[ "$value" =~ ^\"([^\"]*)\"[[:space:]]*(#.*)?$ ]] \
                || [[ "$value" =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
                value="${BASH_REMATCH[1]}"
            else
                value="${value%%[[:space:]]#*}"                 # strip inline comment
                value="${value%"${value##*[![:space:]]}"}"      # rtrim trailing ws
            fi
            export "$key=$value"
        else
            _log WARN "Skipping invalid variable name in ${ylw}$env_file${rst}: ${key}"
        fi
    done < "$env_file"
}

# Waits until a removed swarm stack's services and networks are fully torn down.
_swarm_wait_removed() {
    local stack_name="$1" max="${2:-30}" n=0 svc net
    while (( n < max )); do
        svc="$(docker service ls --filter "label=com.docker.stack.namespace=$stack_name" -q 2>/dev/null || true)"
        net="$(docker network ls --filter "label=com.docker.stack.namespace=$stack_name" -q 2>/dev/null || true)"
        [[ -z "$svc" && -z "$net" ]] && return 0
        sleep 1
        n=$((n + 1))
    done
    return 1
}

# Runs a swarm deploy; on an immutable-field failure, points the user at `csm bounce`.
_swarm_deploy() {
    local stack_name="$1"; shift
    local out rc
    out="$("$@" 2>&1)" && rc=0 || rc=$?
    [[ -n "$out" ]] && printf '%s\n' "$out"
    if (( rc != 0 )) && grep -qiE 'mode change is not allowed|endpoint_mode' <<<"$out"; then
        _log WARN "An immutable service field changed; an in-place update can't apply it."
        _log WARN "Recreate the stack instead: ${mgn}csm bounce ${stack_name}${rst}"
    fi
    return "$rc"
}

stack_ops() {
    local action stack_name="" file wait_converge=false detach_flag compose_wait
    action="$1"; shift
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -w|--wait) wait_converge=true ;;
            "")        ;;
            *)         if [[ -z "$stack_name" ]]; then stack_name="$1"; fi ;;
        esac
        shift
    done

    # Swarm deploys return as soon as the spec is accepted; --wait blocks until
    # the services converge.
    detach_flag="--detach=true"
    compose_wait=""
    if [[ "$wait_converge" == true ]]; then
        detach_flag="--detach=false"
        compose_wait="--wait"
    fi

    file="$(_require_compose "$stack_name")"
    _detect_scope "$stack_name"
    stack_dir="$(_get_stack_dir "$stack_name")"
    [[ "$scope" == "local" ]] && _require_compose_plugin

    case "$action" in
        start|up)
            case "$scope" in
                swarm)
                    _load_stack_env "$stack_dir/.env"
                    if _swarm_deploy "$stack_name" docker stack deploy "$detach_flag" -c "$file" "$stack_name"; then
                        _log PASS "Swarm stack '${cyn}$stack_name${rst}' started."
                    else
                        _log EXIT "Failed to start Swarm stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
                local)
                    case "$action" in
                        start)
                            if "$csm_cmd" compose -f "$file" start; then
                                _log PASS "Stack '${cyn}$stack_name${rst}' started."
                            else
                                _log EXIT "Failed to start Local stack '${cyn}$stack_name${rst}'."
                            fi
                            ;;
                        up)
                            if "$csm_cmd" compose -f "$file" up -d --remove-orphans $compose_wait; then
                                _log PASS "Stack '${cyn}$stack_name${rst}' is up."
                            else
                                _log EXIT "Failed to bring up Local stack '${cyn}$stack_name${rst}'."
                            fi
                            ;;
                    esac
                    ;;
            esac
            ;;
        stop|down)
            case "$scope" in
                swarm)
                    if docker stack rm "$stack_name"; then
                        _log PASS "Swarm stack '${cyn}$stack_name${rst}' stopped."
                    else
                        _log EXIT "Failed to stop Swarm stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
                local)
                    case "$action" in
                        stop)
                            if "$csm_cmd" compose -f "$file" stop; then
                                _log PASS "Stack '${cyn}$stack_name${rst}' stopped."
                            else
                                _log EXIT "Failed to stop Local stack '${cyn}$stack_name${rst}'."
                            fi
                            ;;
                        down)
                            if "$csm_cmd" compose -f "$file" down; then
                                _log PASS "Stack '${cyn}$stack_name${rst}' brought down."
                            else
                                _log EXIT "Failed to bring down Local stack '${cyn}$stack_name${rst}'."
                            fi
                            ;;
                    esac
                    ;;
            esac
            ;;
        remove)
            # docker-rm-equivalent: removes containers + volumes, never touches files on disk.
            case "$scope" in
                swarm)
                    if docker stack rm "$stack_name"; then
                        _log PASS "Swarm stack '${cyn}$stack_name${rst}' removed. (docker stack rm has no clean per-stack volume prune to add safely; files on disk untouched.)"
                    else
                        _log EXIT "Failed to remove Swarm stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
                local)
                    if "$csm_cmd" compose -f "$file" down --volumes; then
                        _log PASS "Stack '${cyn}$stack_name${rst}' removed (containers + volumes; files on disk untouched)."
                    else
                        _log EXIT "Failed to remove Local stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
            esac
            ;;
        restart)
            case "$scope" in
                swarm)
                    _load_stack_env "$stack_dir/.env"
                    if _swarm_deploy "$stack_name" docker stack deploy "$detach_flag" -c "$file" "$stack_name"; then
                        _log PASS "Swarm stack '${cyn}$stack_name${rst}' restarted."
                    else
                        _log EXIT "Failed to restart Swarm stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
                local)
                    if "$csm_cmd" compose -f "$file" restart; then
                        _log PASS "Stack '${cyn}$stack_name${rst}' restarted."
                    else
                        _log EXIT "Failed to restart Local stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
            esac
            ;;
        bounce)
            case "$scope" in
                swarm)
                    _load_stack_env "$stack_dir/.env"
                    _log STEP "Bounce: removing Swarm stack '$stack_name' before redeploy."
                    docker stack rm "$stack_name" >/dev/null 2>&1 || true
                    if ! _swarm_wait_removed "$stack_name"; then
                        _log WARN "Timed out waiting for '${cyn}$stack_name${rst}' to tear down; redeploy may fail on lingering networks."
                    fi
                    if docker stack deploy "$detach_flag" -c "$file" "$stack_name"; then
                        _log PASS "Swarm stack '${cyn}$stack_name${rst}' bounced (removed and redeployed)."
                    else
                        _log EXIT "Failed to bounce Swarm stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
                local)
                    "$csm_cmd" compose -f "$file" down || true
                    if "$csm_cmd" compose -f "$file" up -d --remove-orphans $compose_wait; then
                        _log PASS "Stack '${cyn}$stack_name${rst}' bounced."
                    else
                        _log EXIT "Failed to bounce Local stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
            esac
            ;;
        update)
            case "$scope" in
                swarm)
                    _load_stack_env "$stack_dir/.env"
                    if _swarm_deploy "$stack_name" docker stack deploy "$detach_flag" -c "$file" --resolve-image=always "$stack_name"; then
                        _log PASS "Swarm stack '${cyn}$stack_name${rst}' updated."
                    else
                        _log EXIT "Failed to update Swarm stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
                local)
                    if ( "$csm_cmd" compose -f "$file" pull && "$csm_cmd" compose -f "$file" up -d $compose_wait ); then
                        _log PASS "Stack '${cyn}$stack_name${rst}' updated."
                    else
                        _log EXIT "Failed to update Local stack '${cyn}$stack_name${rst}'."
                    fi
                    ;;
            esac
            ;;
        *)
            _log EXIT "Unknown stack operation: ${mgn}$action${rst}"
            ;;
    esac
}

# =============================================================================
# SECRETS MANAGEMENT (public)
# =============================================================================

secret_dispatch() {
    local action="${1:-list}"
    shift || true

    case "$action" in
        -c|--create|create|-n|--new|new|nw)    secret_create "$@" ;;
        -l|--list|list|ls)                     secret_list   "$@" ;;
        -r|--remove|remove|rm)                 secret_remove "$@" ;;
        *) _log EXIT "Unknown secret action: '${mgn}$action${rst}' (options: create/new, ls (list), rm (remove))" ;;
    esac
}

_require_secret_name() {
    # Docker-secret-compatible allowlist: blocks path traversal ('/', '..'), and shell metacharacters.
    if [[ ! "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
        _log EXIT "Invalid secret name '${cyn}${1:-}${rst}': must start with a letter or digit and contain only letters, digits, '_', '.', '-'."
    fi
}

_safe_secret() {
    local secret_file value old_umask rc
    secret_file="${1:-}"
    value="${2-}"
    [[ -n "$secret_file" ]] || return 1

    old_umask="$(umask)"
    umask 077

    if [[ -n "$value" ]]; then
        printf '%s' "$value" > "$secret_file"
    else
        cat > "$secret_file"
    fi
    rc=$?

    (( rc == 0 )) || { umask "$old_umask"; return "$rc"; }
    umask "$old_umask" || return 1

    chmod 600 "$secret_file"
}

_secret_validate_file() {
    local file mode
    file="$1"

    if [[ -L "$file" ]]; then
        _log EXIT "Refusing symlinked secret file: ${ylw}$file${rst}"
    fi
    if [[ ! -r "$file" ]]; then
        _log EXIT "Secret file exists but is not readable: ${ylw}$file${rst}"
    fi

    mode="$(_get_mode "$file")"
    if [[ "${mode:-}" != "600" ]]; then
        _log WARN "Secret file permissions are ${ylw}${mode:-}${rst}, expected ${ylw}600${rst}."
    fi
}

secret_create() {
    local name secret_file
    name="${1:-}"
    if [[ ! "$name" =~ [^[:space:]] ]]; then _log EXIT "Secret name cannot be empty."; fi
    _require_secret_name "$name"
    secret_file="${csm_secrets}/${name}.secret"

    if [[ ! -d "$csm_secrets" ]]; then
        _log EXIT "Secrets directory not found: '${ylw}$csm_secrets${rst}'. Unable to create backup secret."
    fi

    _detect_swarm || _log EXIT "Swarm must be active to create Docker secrets."

    if docker secret inspect "$name" >/dev/null 2>&1; then
        _log EXIT "Docker secret '${cyn}$name${rst}' already exists. Use 'secret-rm' first."
    fi

    if [[ -f "$secret_file" ]]; then
        _secret_validate_file "$secret_file"
        docker secret create "$name" "$secret_file" \
            && _log PASS "Docker secret '${cyn}$name${rst}' created from '${ylw}$secret_file${rst}'" \
            || _log EXIT "Failed to create Docker secret '${cyn}$name${rst}' from file."
        return 0
    fi

    if [[ ! -t 0 ]]; then
        _safe_secret "$secret_file" || {
            rm -f "$secret_file"
            _log EXIT "Failed to write secret file."
            }
        if [[ ! -s "$secret_file" ]]; then
            rm -f "$secret_file"
            _log EXIT "Secret value is required."
        fi

        docker secret create "$name" "$secret_file" \
            && _log PASS "Docker secret '${cyn}$name${rst}' created from stdin, saved to '${ylw}$secret_file${rst}'" \
            || { rm -f "$secret_file"; _log EXIT "Failed to create Docker secret '${cyn}$name${rst}'"; }
        return 0
    fi

    local value=""
    if ! read -r -s -p "Enter secret value for '$name': " value; then
        printf '\n' >&2
        _log EXIT "Failed to read secret value."
    fi
    printf '\n' >&2
    if [[ -z "$value" ]]; then _log EXIT "Secret value is required."; fi

    _safe_secret "$secret_file" "$value" || {
        rm -f "$secret_file"
        _log EXIT "Failed to write secret file."
        }

    docker secret create "$name" "$secret_file" \
        && _log PASS "Docker secret '${cyn}$name${rst}' created from prompt input (saved to ${ylw}${secret_file}${rst})." \
        || { rm -f "$secret_file"; _log EXIT "Failed to create Docker secret '${cyn}$name${rst}'."; }

    unset value
}

secret_remove() {
    local name secret_file
    name="${1:-}"
    if [[ ! -n "$name" ]]; then _log EXIT "Secret name is required."; fi
    _require_secret_name "$name"
    secret_file="${csm_secrets}/${name}.secret"

    _detect_swarm || _log EXIT "Swarm must be active to remove Docker secrets."

    if ! _confirm_no "Remove Docker secret '${cyn}$name${rst}' and backup file?"; then
        _log INFO "Cancelled."
        return 0
    fi

    if ! docker secret inspect "$name" >/dev/null 2>&1; then
        _log EXIT "Docker secret '${cyn}$name${rst}' not found."
    fi

    docker secret rm "$name" \
        && _log PASS "Docker secret '${cyn}$name${rst}' removed." \
        || _log EXIT "Failed to remove Docker secret '${cyn}$name${rst}' (it may still be attached to a service)."

    if [[ -f "$secret_file" ]]; then
        if [[ -L "$secret_file" ]]; then _log EXIT "Refusing symlinked secret file: ${ylw}$secret_file${rst}"; fi
        rm -f "$secret_file" \
            && _log PASS "Backup secret file removed: ${ylw}$secret_file${rst}" \
            || _log WARN "Failed to remove backup secret file: ${ylw}$secret_file${rst}"
    fi
}

secret_list() {
    _detect_swarm || _log EXIT "Swarm must be active to list Docker secrets."
    if [[ -z "$(docker secret ls --quiet 2>/dev/null)" ]]; then
        _log INFO "No Docker secrets found."
    else
        docker secret ls --format "table {{.Name}}\t{{.CreatedAt}}\t{{.UpdatedAt}}"
    fi
}

# =============================================================================
# INFORMATION (public)
# =============================================================================

stack_info() {
    local action stack_name lines file
    action="$1"
    stack_name="${2:-}"
    lines="${3:-50}"

    _require_name "$stack_name"
    case "$action" in
        inspect)
            file="$(_require_compose "$stack_name")"
            _detect_scope "$stack_name"
            case "$scope" in
                local)
                    _require_compose_plugin
                    # Print the resolved compose config, then validate it.
                    "$csm_cmd" compose -f "$file" config
                    _compose_config "$file"
                    ;;
                swarm)
                    if _get_swarm_stacks | grep -qw "$stack_name"; then
                        _log PASS "Stack '${cyn}$stack_name${rst}' is deployed (config validated during deployment)."
                    elif _detect_compose_plugin; then
                        "$csm_cmd" compose -f "$file" config
                        _compose_config "$file"
                    else
                        _log WARN "Stack '${cyn}$stack_name${rst}' is not deployed and the compose plugin isn't available to validate it locally. Deploy it with '${ylw}csm up $stack_name${rst}' to validate via 'docker stack deploy' (Swarm doesn't need the compose plugin), add ${ylw}-w${rst} to block until the rollout converges instead of returning once Swarm accepts it, or install the compose plugin to check it beforehand."
                    fi
                    ;;
            esac
            ;;
        logs)
            # For logs, handle service names directly for swarm
            if docker service inspect "$stack_name" >/dev/null 2>&1; then
                scope="swarm"
                file=""  # No compose file needed for direct service logs
            else
                file="$(_require_compose "$stack_name")"
                _detect_scope "$stack_name"
            fi
            case "$scope" in
                local) _require_compose_plugin; "$csm_cmd" compose -f "$file" logs -f --tail="$lines" ;;
                swarm)
                    # Check if stack_name is a valid service name
                    if docker service inspect "$stack_name" >/dev/null 2>&1; then
                        docker service logs --tail "$lines" -f "$stack_name"
                    else
                        # Stack name not a service, show menu of services in the stack
                        local services=()
                        while IFS= read -r svc; do
                            services+=("$svc")
                        done < <(docker service ls --filter "name=$stack_name" --format "{{.Name}}" 2>/dev/null)

                        if [[ ${#services[@]} -eq 0 ]]; then
                            _log EXIT "No services found for stack '${cyn}$stack_name${rst}'"
                        fi

                        _log INFO "Available services in stack '${cyn}$stack_name${rst}':"
                        for i in "${!services[@]}"; do
                            printf "  %d) %s\n" "$((i+1))" "${services[$i]}"
                        done

                        local choice=""
                        read -r -p "Enter service number (or press Enter to cancel): " choice
                        if [[ -n "$choice" && "$choice" =~ ^[0-9]+$ ]]; then
                            local index=$((choice-1))
                            if [[ $index -ge 0 && $index -lt ${#services[@]} ]]; then
                                _log INFO "Showing logs for: ${cyn}${services[$index]}${rst}"
                                docker service logs --tail "$lines" -f "${services[$index]}"
                            else
                                _log WARN "Invalid selection"
                            fi
                        else
                            _log INFO "Cancelled"
                        fi
                    fi
                    ;;
            esac
            ;;
        *) _log EXIT "Unknown info operation: $action" ;;
    esac
}

_get_swarm_stacks() {
    if [[ -v swarm_stacks && -n "$swarm_stacks" ]]; then
        echo "$swarm_stacks"
        return 0
    fi

    local result
    result="$(docker stack ls --format '{{.Name}}' 2>/dev/null | sort)"
    declare -g swarm_stacks="$result"
    echo "$result"
}

_compose_config () {
    local file="${1}"
    if "$csm_cmd" compose -f "$file" config -q 2>&1; then
        _log PASS "Config valid: ${ylw}$file${rst}"
    else
        _log EXIT "Config invalid: ${ylw}$file${rst}"
    fi
}

_format_tabular_data() {
    local header="$1"
    # Convert \t sequences in header to actual tabs for column alignment
    local header_with_tabs="${header//\\t/$'\t'}"
    { printf "%s\n" "$header_with_tabs"; cat; } | column -ts $'\t' | sed -E "
        1 s/^.*$/${bld}&${rst}/                     # Bold Header
        2,\$ {
            s/\b(running)\b/${grn}&${rst}/g         # Color 'running' Green
            s/\b(stopped)\b/${ylw}&${rst}/g         # Color 'stopped' Yellow
            s/\b(Exited)\b/${ylw}&${rst}/g          # Color 'Exited' Yellow
            s/\b(Starting)\b/${cyn}&${rst}/g        # Color 'Starting' Cyan (Swarm task state)
            s/\b(Ready)\b/${blu}&${rst}/g           # Color 'Ready' Blue (Swarm task state)
            s/\b(Running)\b/${grn}&${rst}/g         # Color 'Running' Green (Swarm task state)
            s/\b(Shutdown)\b/${mgn}&${rst}/g        # Color 'Shutdown' Magenta (Swarm task state)
            s/\b(Failed)\b/${red}&${rst}/g          # Color 'Failed' Red (Swarm task state)
            s/^(local)(\s|$)/${blu}&/g              # Color local scope Blue
            s/^(swarm)(\s|$)/${cyn}&/g              # Color swarm scope Cyan
            s/\b(unhealthy)\b/${red}&${rst}/g       # Color 'unhealthy' Red FIRST
            s/\b(healthy)\b/${grn}&${rst}/g         # Color 'healthy' Green (only whole word)
            s/^(missing)(\s|$)/${red}&/g            # Color 'missing' Red
            s/^([^ ]+)/${blu}&/                     # Color first column Blue
            s/^([^ ]+ +)([^ ]+)/\1${mgn}\2${rst}/   # Color Name (Col 2) Magenta
        }
    "
}

stack_list() {
    local show_ports=false
    local show_unmanaged=true

    # Simple flag parsing
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p | --ports | p | ports)   show_ports=true ;;
            --no-unmanaged | no-unmanaged)  show_unmanaged=false ;;
            *)                 ;;   # ignore unknown for now
        esac
        shift
    done

    _log STEP "stack_list: csm_dir=$csm_dir"
    if [[ ! -d "$csm_dir" ]]; then _log EXIT "Stacks directory not found: ${ylw}$csm_dir${rst}"; fi

    if [[ "$swarm_active" == true ]]; then
        # _get_swarm_stacks is now lazy/cached — this is cheap after first fetch
        swarm_stacks="$(_get_swarm_stacks)"
        _log STEP "stack_list: swarm_stacks ready ($(echo "$swarm_stacks" | wc -l) stacks)"
    fi

    local -a valid_stacks=()
    local -a empty_dirs=()

    _log STEP "stack_list: scanning for stacks..."
    while IFS= read -r -d '' stack_dir; do
        local dir_name; dir_name="$(basename "$stack_dir")"
        if _find_compose_file "${stack_dir}" >/dev/null; then
            valid_stacks+=("$dir_name")
            _log STEP "stack_list: found valid stack: $dir_name"
        else
            empty_dirs+=("$dir_name")
            _log STEP "stack_list: found empty dir: $dir_name"
        fi
    done < <(_list_stack_dirs "$csm_dir" | sort -z)

    local data=""

    if [[ ${#valid_stacks[@]} -gt 0 ]]; then
        # Precompute running local projects (status) — cheap, always useful
        local running_projects=""
        running_projects="$(
            $csm_cmd ps --filter status=running --format '{{.Labels}}' 2>/dev/null |
            grep -o 'com\.docker\.compose\.project=[^,]*' |
            cut -d= -f2 |
            sort -u |
            tr '\n' ' '
        )" || true

        # Expensive port precomputes — only if user wants ports
        declare -A local_project_ports=()
        declare -A swarm_service_ports=()
        if [[ "$show_ports" == true ]]; then
            # Bulk precompute ports for all running local projects
            while IFS=$'\t' read -r labels ports; do
                proj=$(grep -o 'com\.docker\.compose\.project=[^,]*' <<<"$labels" | cut -d= -f2 | head -1 || true)
                if [[ -n "$proj" ]]; then
                    local_project_ports[$proj]="$(clean_ports "$ports")"
                fi
            done < <($csm_cmd ps --filter status=running --format "{{.Labels}}\t{{.Ports}}" 2>/dev/null)

            # Bulk precompute ports for Swarm services
            if [[ "$swarm_active" == true ]]; then
                while IFS=$'\t' read -r name ports; do
                    swarm_service_ports[$name]="$(clean_ports "$ports")"
                done < <(docker service ls --format "{{.Name}}\t{{.Ports}}" 2>/dev/null)
            fi
        fi

        for dir_name in "${valid_stacks[@]}"; do
            local stack_dir scope ports status_label
            stack_dir="${csm_dir}/${dir_name}"

            # Determine scope
            if [[ -f "${stack_dir}/.swarm" ]] || { [[ "$swarm_active" == "true" ]] && grep -qw "$dir_name" <<< "$swarm_stacks"; }; then
                scope="swarm"
            else
                scope="local"
            fi

            # Determine status
            if [[ "$scope" == "swarm" ]]; then
                if <<<"$swarm_stacks" grep -qw "$dir_name"; then
                    status_label="running"
                else
                    status_label="stopped"
                fi
            else
                # Check if this stack has running containers
                if [[ " $running_projects " == *" $dir_name "* ]]; then
                    status_label="running"
                else
                    status_label="stopped"
                fi
            fi

            ports=""
            if [[ "$show_ports" == true && "$status_label" == "running" ]]; then
                if [[ "$scope" == "swarm" ]]; then
                    ports="${swarm_service_ports[$dir_name]:-}"
                else
                    ports="${local_project_ports[$dir_name]:-}"
                fi
            fi

            # Plain fields
            local name="$dir_name"
            local status="$status_label"
            local scope_field="$scope"
            local ports_field="$ports"

            # Add to data
            data+="${scope_field}"$'\t'"${name}"$'\t'"${status}"$'\t'"${ports_field}"$'\n'
        done
    fi

    # Add unmanaged projects (expensive — only if requested).
    if [[ "$show_unmanaged" == true ]]; then
        local all_projects=""
        all_projects="$(
            {
                {
                    $csm_cmd compose ls --all --format json 2>/dev/null |
                    jq -r '.[]?.Name // empty' 2>/dev/null
                } || {
                    # No Go-template support for compose ls; pull the NAME column positionally.
                    $csm_cmd compose ls --all --format table 2>/dev/null | tail -n +2 | awk '{print $1}'
                }
            } | tr '\n' ' '
        )" || true

        for proj in $all_projects; do
            if [[ " ${valid_stacks[*]} " != *" $proj "* ]]; then
                local scope="local (unmanaged)"
                local status_label="unknown"
                local ports=""
                local name="$proj"
                data+="${scope}"$'\t'"${name}"$'\t'"${status_label}"$'\t'"${ports}"$'\n'
            fi
        done
    fi

    if [[ -n "$data" ]]; then
        # Build header based on whether ports are displayed
        local header="SCOPE"$'\t'"NAME"$'\t'"STATUS"
        if [[ "$show_ports" == true ]]; then
            header+=$'\t'"PORTS"
        fi

        # Format as table
        printf '%s' "$data" | _format_tabular_data "$header"
    else
        _log INFO "No stacks found in ${ylw}$csm_dir${rst}"
    fi

    if [[ ${#empty_dirs[@]} -gt 0 ]]; then
        echo ""
        local empty_data=""
        for dir_name in "${empty_dirs[@]}"; do
            empty_data+="missing"$'\t'"${csm_dir}/${dir_name}"$'\n'
        done
        _log WARN "Stack folder(s) missing a compose file:"
        printf '%s' "$empty_data" | _format_tabular_data "STATUS\tDIRECTORY"
    fi
}

stack_ps() {
    local show_all=false
    local show_stacks=false
    local stack_name=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -a|--all)    show_all=true ;;
            -s|--stacks) show_stacks=true ;;
            "")         ;;
            *)          [[ -z "$stack_name" ]] && stack_name="$1" ;;
        esac
        shift
    done

    _log STEP "stack_ps: listing containers${stack_name:+ for $stack_name}${show_all:+ (all)}${show_stacks:+ (grouped by stack)}"

    _ensure_csm_state   # ensure csm_cmd, swarm_active etc. are populated

    if [[ -n "$stack_name" ]]; then
        # Per-stack ps: route based on scope
        _detect_scope "$stack_name"
        case "$scope" in
            local)
                _require_compose_plugin
                # Separate declaration/assignment so a _require_compose failure
                # isn't masked by `local`'s own exit status under set -e.
                local file
                file="$(_require_compose "$stack_name")"
                local ps_flags=()
                [[ "$show_all" == true ]] && ps_flags=(--all)
                if [[ -z "$("$csm_cmd" compose -f "$file" ps --quiet "${ps_flags[@]}" 2>/dev/null)" ]]; then
                    _log INFO "No running containers for stack '${cyn}$stack_name${rst}'."
                else
                    "$csm_cmd" compose -f "$file" ps "${ps_flags[@]}"
                fi
                ;;
            swarm)
                _detect_swarm
                local swarm_filter=()
                [[ "$show_all" != true ]] && swarm_filter=(--filter "desired-state=running")
                local swarm_ps_output
                swarm_ps_output="$(docker stack ps "${swarm_filter[@]}" "$stack_name" 2>/dev/null)"
                if [[ -z "$swarm_ps_output" || "$(printf '%s\n' "$swarm_ps_output" | wc -l)" -le 1 ]]; then
                    _log INFO "No running tasks for swarm stack '${cyn}$stack_name${rst}'."
                else
                    printf '%s\n' "$swarm_ps_output"
                fi
                ;;
        esac
        return
    fi

    if [[ "$show_stacks" == true ]]; then
        # Segmented per-stack Swarm breakdown — running tasks only.
        if [[ "${swarm_active:-false}" != "true" ]]; then
            _log INFO "Swarm is not active; nothing to segment. Use 'csm ps' for the flat container list."
            return
        fi

        local sids
        sids="$(docker service ls -q 2>/dev/null)"
        if [[ -z "$sids" ]]; then
            _log INFO "No Swarm services found."
            return
        fi

        # shellcheck disable=SC2086  # word-splitting the id list is intended
        local svc stk task rest
        declare -A _stack_of_svc=() _tasks_by_stack=()

        # service full-name -> stack namespace (one inspect call for all)
        while IFS=$'\t' read -r svc stk; do
            [[ -n "$svc" ]] && _stack_of_svc["$svc"]="$stk"
        done < <(docker service inspect \
                    --format '{{.Spec.Name}}{{"\t"}}{{index .Spec.Labels "com.docker.stack.namespace"}}' \
                    $sids 2>/dev/null)

        while IFS=$'\t' read -r task rest; do
            [[ -n "$task" ]] || continue
            svc="${task%.*}"                               # drop .slot/.nodeid
            stk="${_stack_of_svc[$svc]:-}"
            [[ -n "$stk" ]] || stk="${svc%%_*}"            # fallback: name prefix
            _tasks_by_stack["$stk"]+="${task}"$'\t'"${rest}"$'\n'
        done < <(docker service ps $sids --filter "desired-state=running" --no-trunc \
                    --format '{{.Node}}{{"\t"}}{{.Name}}{{"\t"}}{{.DesiredState}}{{"\t"}}{{.CurrentState}}' \
                    2>/dev/null)

        if [[ ${#_tasks_by_stack[@]} -eq 0 ]]; then
            _log INFO "No running Swarm tasks found."
            return
        fi

        echo ""
        echo "${bld}SWARM STACKS${rst}"
        local task_header="NODE"$'\t'"NAME"$'\t'"DESIRED STATE"$'\t'"CURRENT STATE"
        while IFS= read -r stk; do
            [[ -n "$stk" ]] || continue
            echo ""
            printf "%s%s%s\n" "${mgn}" "$stk" "${rst}"
            printf "%s" "${_tasks_by_stack[$stk]}" | _format_tabular_data "$task_header"
        done < <(printf '%s\n' "${!_tasks_by_stack[@]}" | sort)
        return
    fi

    # Flat view: every container, running or not with -a/--all; running only otherwise.
    local ps_all_flag=()
    [[ "$show_all" == true ]] && ps_all_flag=(--all)
    local container_data
    container_data="$("$csm_cmd" ps "${ps_all_flag[@]}" --format "{{.ID}}\t{{.Names}}\t{{.Status}}\t{{.Ports}}" 2>/dev/null | sort -k2,2)"
    if [[ -z "$container_data" ]]; then
        _log INFO "No running containers found."
    else
        printf '%s\n' "$container_data" \
            | awk 'BEGIN { FS="\t"; OFS="\t" } {
                gsub(/0\.0\.0\.0:/, "", $4)
                gsub(/, *\[::\]:[^ ]*/, "", $4)
                gsub(/\*:/, "", $4)
                print $1, $2, $3, $4
            }' \
            | _format_tabular_data "CONTAINER ID"$'\t'"NAME"$'\t'"STATUS"$'\t'"PORTS"
    fi
}

# usage: stack_vol <stack> <list|path|shell|pull|push> [volume] [host_path]
stack_vol() {
    local stack action vol hostpath image full node here
    stack="$(_require_name "${1:-}")"
    action="${2:-list}"
    vol="${3:-}"
    hostpath="${4:-}"
    image="${CSM_VOL_IMAGE:-alpine:3.22}"

    # Accept a short volume name or the full stack-prefixed name.
    case "$vol" in
        "")           ;;
        "${stack}_"*) full="$vol" ;;
        *)            full="${stack}_${vol}" ;;
    esac

    # Flag swarm stacks scheduled on another node.
    if [[ "$csm_cmd" == "docker" && "${swarm_active:-false}" == "true" ]]; then
        node="$(docker stack ps "$stack" --filter desired-state=running --format '{{.Node}}' 2>/dev/null | head -n1)"
        here="$(docker info -f '{{.Name}}' 2>/dev/null)"
        if [[ -n "$node" && "$node" != "$here" ]]; then
            _log WARN "Stack '${cyn}$stack${rst}' runs on '$node', not '$here' — local volume is empty or stale."
        fi
    fi

    case "$action" in
        list)
            _log INFO "Volumes for '${cyn}$stack${rst}':"
            "$csm_cmd" volume ls --format '{{.Name}}' | grep "^${stack}_" | sed 's/^/  /' || true
            ;;
        path)
            [[ -n "$full" ]] || _log EXIT "path needs a volume name"
            "$csm_cmd" volume inspect -f '{{ .Mountpoint }}' "$full"
            ;;
        shell)
            [[ -n "$full" ]] || _log EXIT "shell needs a volume name"
            _log INFO "Shell on '$full' at /data"
            "$csm_cmd" run --rm -it -v "$full":/data -w /data "$image" sh
            ;;
        pull)
            [[ -n "$full" && -n "$hostpath" ]] || _log EXIT "pull needs <vol> <dest-dir>"
            mkdir -p "$hostpath"
            "$csm_cmd" run --rm -v "$full":/data:ro -v "$(realpath "$hostpath")":/out "$image" \
                tar -C /data -czf "/out/${full}.tar.gz" .
            _log PASS "Wrote ${hostpath%/}/${full}.tar.gz"
            ;;
        push)
            [[ -n "$full" && -n "$hostpath" ]] || _log EXIT "push needs <vol> <tarball>"
            [[ -f "$hostpath" ]] || _log EXIT "Tarball not found: ${ylw}$hostpath${rst}"
            _log WARN "push extracts over live data in '$full'. Stop the stack first: ${mgn}csm stop $stack${rst}"
            if [[ "$forced_mode" != 1 ]] && ! _confirm_no "Proceed with restore into '$full'?"; then
                _log INFO "push cancelled."
                return 0
            fi
            "$csm_cmd" run --rm -v "$full":/data -v "$(realpath "$hostpath")":/in.tar.gz:ro "$image" \
                tar -C /data -xzf /in.tar.gz
            _log PASS "Restored into '$full'"
            ;;
        *) _log EXIT "Unknown volume action '${mgn}$action${rst}' (options: list, path, shell, pull, push)" ;;
    esac
}

# Creates a network unless it already exists: attachable overlay on an active Docker swarm, bridge otherwise.
_ensure_network() {
    local net_name="$1"

    if "$csm_cmd" network inspect "$net_name" >/dev/null 2>&1; then
        _log PASS "Network '${cyn}$net_name${rst}' exists."
        return 0
    fi

    if [[ "$csm_cmd" == "docker" && "${swarm_active:-false}" == "true" ]]; then
        _log STEP "_ensure_network: creating attachable overlay network $net_name"
        if "$csm_cmd" network create --driver overlay --attachable "$net_name" >/dev/null; then
            _log PASS "Overlay network '${cyn}$net_name${rst}' created."
        else
            _log FAIL "Failed to create overlay network '${cyn}$net_name${rst}'."
            return 1
        fi
    else
        _log STEP "_ensure_network: creating bridge network $net_name"
        if "$csm_cmd" network create "$net_name" >/dev/null; then
            _log PASS "Bridge network '${cyn}$net_name${rst}' created."
        else
            _log FAIL "Failed to create bridge network '${cyn}$net_name${rst}'."
            return 1
        fi
    fi
}

net_info() {
    local action="${1:-list}"
    local target="${2:-${csm_network}}"

    _log STEP "net_info: action=$action"

    case "$action" in
        -h|--host|host)
            printf "Host IP : %s\n" \
                "$(curl -fsSL ifconfig.me 2>/dev/null || echo 'unavailable')"
            ;;
        -i|--inspect|inspect)
            "$csm_cmd" network inspect "$target"
            ;;
        -c|--create|create|ensure)
            # A named network creates just that one; no name ensures both configured CSM networks.
            local rc=0
            if [[ -n "${2:-}" ]]; then
                _ensure_network "$2" || rc=1
            else
                _ensure_network "$csm_net_external" || rc=1
                _ensure_network "$csm_net_internal" || rc=1
            fi
            return "$rc"
            ;;
        -l|-ls|--list|list|"")
            "$csm_cmd" network ls --format "{{.Name}}\t{{.Driver}}\t{{.Scope}}\t{{.ID}}" \
                | sort \
                | _format_tabular_data "NAME"$'\t'"DRIVER"$'\t'"SCOPE"$'\t'"ID"
            ;;
        *)
                _log FAIL "Unknown net action: ${mgn}$action${rst}"
                _log INFO "Available: h|host, i|inspect [name], l|ls|list, c|create [name]"
                return 1
            ;;
    esac
}

# =============================================================================
# CONFIG MANAGEMENT (public)
# =============================================================================

manage_config() {
    local action="${1:-show}"
    shift || true
    _log STEP "manage_config: action=$action"
    case "$action" in
        -s|--show|show)
            _log INFO "Active configuration:"
            printf "  %-28s = %s\n" \
                "csm_cmd:"      "${csm_cmd:-<not detected>}" \
                "csm_network:"   "$csm_network" \
                "csm_gid/group:" "$csm_gid/$csm_group" \
                "csm_uid/owner:" "$csm_uid/$csm_owner" \
                "csm_dir:"       "$csm_dir"   \
                "csm_backups:"   "$csm_backups"  \
                "csm_configs:"   "$csm_configs"  \
                "csm_templates:" "$csm_templates"  \
                "csm_secrets:"   "$csm_secrets"  \
            ;;
        -e|--edit|edit)
            local ucfg="${csm_configs}/user.conf"
            if [[ ! -f "$ucfg" ]]; then mkdir -p "$csm_configs"; touch "$ucfg"; fi
            "${EDITOR:-vi}" "$ucfg"
            ;;
        -r|--reload|reload)
            _setup_variables
            _log PASS "Configuration reloaded."
            ;;
        *)
            _log FAIL "Unknown config action: ${mgn}$action${rst}"
            _log INFO "Usage: csm --config [show|edit|reload]"
            return 1
            ;;
    esac
}

# =============================================================================
# TEMPLATE MANAGEMENT (public)
# =============================================================================

# Derives a template repository URL from stored primitives (never stored in user.conf directly).
#   Usage: _template_url [source] [kind]
#     source: gitlab|codeberg|github   (default: CSM_TEMPLATE_SOURCE)
#     kind:   web|raw                  (default: raw)
_template_url() {
    local src="${1:-${CSM_TEMPLATE_SOURCE:-gitlab}}" kind="${2:-raw}"
    local branch="${CSM_TEMPLATE_BRANCH:-main}"
    local repo="${CSM_TEMPLATE_REPO_NAME:-csm_templates}"
    local owner
    case "$src" in
        gitlab)
            owner="${CSM_TEMPLATE_GITLAB_OWNER:-techtinker}"
            case "$kind" in
                web) printf 'https://gitlab.com/%s/%s\n' "$owner" "$repo" ;;
                raw) printf 'https://gitlab.com/%s/%s/-/raw/%s\n' "$owner" "$repo" "$branch" ;;
                *)   _log WARN "_template_url: unknown kind '${kind}'"; return 1 ;;
            esac ;;
        codeberg)
            owner="${CSM_TEMPLATE_CODEBERG_OWNER:-techtinker}"
            case "$kind" in
                web) printf 'https://codeberg.org/%s/%s\n' "$owner" "$repo" ;;
                raw) printf 'https://codeberg.org/%s/%s/raw/branch/%s\n' "$owner" "$repo" "$branch" ;;
                *)   _log WARN "_template_url: unknown kind '${kind}'"; return 1 ;;
            esac ;;
        github)
            owner="${CSM_TEMPLATE_GITHUB_OWNER:-techtinker-homelab}"
            case "$kind" in
                web) printf 'https://github.com/%s/%s\n' "$owner" "$repo" ;;
                raw) printf 'https://raw.githubusercontent.com/%s/%s/%s\n' "$owner" "$repo" "$branch" ;;
                *)   _log WARN "_template_url: unknown kind '${kind}'"; return 1 ;;
            esac ;;
        *)  _log WARN "_template_url: unknown source '${src}'"; return 1 ;;
    esac
}

# Raw-file base URL for the templates repo (wraps _template_url with the configured source).
_tmpl_raw_base() {
    local base
    base="$(_template_url "${CSM_TEMPLATE_SOURCE:-gitlab}" raw)" || return 1
    printf '%s' "$base"
}

# Hardened fetch of a single URL to a destination file. Non-zero on any failure (incl. 404).
# Only ever called with fixed gitlab/codeberg/github hosts derived from _template_url.
# --proto-redir/--max-redirs keep any forge open-redirect on https and off other hosts' reach.
_tmpl_curl() {
    local url="$1" dest="$2"
    _check_cmd curl || _log EXIT "curl is required for template operations but was not found."
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 --max-redirs 3 \
        -fsSL --max-time 20 "$url" -o "$dest" 2>/dev/null
}

# True if a fetched file looks like an HTML/XML error or captive-portal page rather
# than a manifest or compose file (neither of which ever begins with '<').
_tmpl_looks_like_html() {
    local f="$1" first
    IFS= read -r first < "$f" 2>/dev/null || return 1
    first="${first#"${first%%[![:space:]]*}"}"          # ltrim
    [[ "$first" == '<'* ]]
}

# Refreshes the manifest cache from remote; falls back to an existing cache offline.
# Echoes the cache file path on success; non-zero when neither remote nor cache is available.
_tmpl_sync_manifest() {
    local base cache tmp
    cache="${csm_templates}/.manifest"
    base="$(_tmpl_raw_base)" || { _log WARN "Could not derive the template source URL."; return 1; }
    mkdir -p "$csm_templates" 2>/dev/null || true
    # Temp inside the cache dir so the replace is an atomic same-fs rename that also
    # inherits the setgid group on system installs.
    tmp="$(mktemp "${csm_templates}/.manifest.XXXXXX")" || return 1
    if _tmpl_curl "${base}/manifest" "$tmp" && [[ -s "$tmp" ]] && ! _tmpl_looks_like_html "$tmp"; then
        chmod "$mode_conf" "$tmp" 2>/dev/null || true    # group-readable, not mktemp's 0600
        mv -f "$tmp" "$cache" 2>/dev/null || { rm -f "$tmp"; return 1; }
        printf '%s\n' "$cache"
        return 0
    fi
    rm -f "$tmp"
    if [[ -f "$cache" ]]; then
        _log WARN "Using the cached template manifest (could not reach ${CSM_TEMPLATE_SOURCE:-gitlab})."
        printf '%s\n' "$cache"
        return 0
    fi
    return 1
}

# Emits validated "name<TAB>scope<TAB>description" rows from a manifest file.
# Manifest lines are  name[|scope[|description]] ; '#' comments and blanks are skipped.
# Names that fail the stack-name allowlist are skipped with a warning (traversal guard).
_tmpl_parse_manifest() {
    local mf="$1" line name scope desc
    [[ -f "$mf" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        IFS='|' read -r name scope desc <<< "$line"
        name="${name#"${name%%[![:space:]]*}"}"          # ltrim (ends only, so an
        name="${name%"${name##*[![:space:]]}"}"          # internal space -> rejected)
        if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then
            _log WARN "Skipping invalid template name in manifest: '${name}'"
            continue
        fi
        scope="${scope//[[:space:]]/}"
        [[ -n "$scope" ]] || scope="any"
        # Strip C0 control chars (TAB, ESC, CR, ...) so a crafted description can't
        # inject ANSI escapes or shift the tabular columns downstream.
        desc="$(printf '%s' "$desc" | tr -d '\000-\037')"
        desc="${desc#"${desc%%[![:space:]]*}"}"          # ltrim
        printf '%s\t%s\t%s\n' "$name" "$scope" "$desc"
    done < "$mf"
}

# Downloads a template into the local cache ($CSM_TEMPLATES/<name>/). compose.yml is
# required; .env and README.md are optional. Echoes the cache dir on success. Returns
# non-zero (with a WARN) when the template can't be fetched, so callers in a refresh
# loop aren't killed; genuinely fatal environment errors still _log EXIT.
_tmpl_fetch() {
    local name="$1" base dir tmp f
    _require_name "$name" >/dev/null      # validates or EXITs (blocks '/', '..', metachars)
    base="$(_tmpl_raw_base)" || _log EXIT "Could not derive the template source URL."
    dir="${csm_templates}/${name}"

    if [[ "${dry_run:-0}" == "1" ]]; then
        _log INFO "Would fetch template '${name}' from ${base}/${name}/ into ${dir}"
        printf '%s\n' "$dir"
        return 0
    fi

    mkdir -p "$csm_templates" 2>/dev/null || true
    # Download the required compose.yml first; only create the cache dir once it
    # succeeds, so a missing template never leaves an empty <name>/ dir behind.
    tmp="$(mktemp "${csm_templates}/.fetch.XXXXXX")" || _log EXIT "mktemp failed while fetching template."
    if ! { _tmpl_curl "${base}/${name}/compose.yml" "$tmp" && [[ -s "$tmp" ]] && ! _tmpl_looks_like_html "$tmp"; }; then
        rm -f "$tmp"
        _log WARN "Template '${cyn}${name}${rst}' not found at ${CSM_TEMPLATE_SOURCE:-gitlab} (no valid compose.yml)."
        return 1
    fi
    mkdir -p "$dir" || { rm -f "$tmp"; _log EXIT "Cannot create template cache dir: ${ylw}${dir}${rst}"; }
    install -m "$mode_conf" "$tmp" "${dir}/compose.yml"
    rm -f "$tmp"

    for f in .env README.md; do
        tmp="$(mktemp "${csm_templates}/.fetch.XXXXXX")" || continue
        if _tmpl_curl "${base}/${name}/${f}" "$tmp" && [[ -s "$tmp" ]]; then
            install -m "$mode_conf" "$tmp" "${dir}/${f}"
            _log STEP "_tmpl_fetch: fetched optional ${name}/${f}"
        fi
        rm -f "$tmp"
    done

    printf '%s\n' "$dir"
}

# Echoes the cache dir for a template, fetching it first if not already cached.
_tmpl_ensure_cached() {
    local name="$1" dir
    _require_name "$name" >/dev/null
    dir="${csm_templates}/${name}"
    if [[ -f "${dir}/compose.yml" ]]; then
        _log STEP "_tmpl_ensure_cached: using cached ${dir}"
        printf '%s\n' "$dir"
        return 0
    fi
    _tmpl_fetch "$name"
}

manage_template() {
    local action="${1:-list}"
    shift || true
    _log STEP "manage_template: action=$action"

    case "$action" in
        -l|--list|list|ls|"")
            local mf
            if ! mf="$(_tmpl_sync_manifest)"; then
                _log EXIT "Could not fetch the template manifest from ${CSM_TEMPLATE_SOURCE:-gitlab} and no local cache exists. Check connectivity, or the CSM_TEMPLATE_* settings in ${ylw}user.conf${rst}."
            fi
            local data="" name scope desc cached
            while IFS=$'\t' read -r name scope desc; do
                cached="no"
                [[ -f "${csm_templates}/${name}/compose.yml" ]] && cached="yes"
                data+="${name}"$'\t'"${scope}"$'\t'"${cached}"$'\t'"${desc}"$'\n'
            done < <(_tmpl_parse_manifest "$mf")
            if [[ -n "$data" ]]; then
                printf '%s' "$data" | _format_tabular_data "TEMPLATE"$'\t'"SCOPE"$'\t'"CACHED"$'\t'"DESCRIPTION"
            else
                _log INFO "No templates are listed in the manifest."
            fi
            ;;
        -s|--show|show|cat)
            local tname="${1:-}"
            [[ -n "$tname" ]] || _log EXIT "Usage: csm tm show <template>"
            _require_name "$tname" >/dev/null
            local base tmp
            base="$(_tmpl_raw_base)" || _log EXIT "Could not derive the template source URL."
            tmp="$(mktemp)" || _log EXIT "mktemp failed."
            if _tmpl_curl "${base}/${tname}/compose.yml" "$tmp" && [[ -s "$tmp" ]]; then
                _log INFO "compose.yml for template '${cyn}${tname}${rst}' (review before deploying):"
                cat "$tmp"
            else
                rm -f "$tmp"
                _log EXIT "Template '${cyn}${tname}${rst}' not found at ${CSM_TEMPLATE_SOURCE:-gitlab}."
            fi
            rm -f "$tmp"
            ;;
        -f|--fetch|fetch|get|add|pull)
            local tname="${1:-}"
            [[ -n "$tname" ]] || _log EXIT "Usage: csm tm fetch <template>"
            local d
            if d="$(_tmpl_fetch "$tname")"; then
                _log PASS "Template '${cyn}${tname}${rst}' cached at ${ylw}${d}${rst}"
            else
                _log EXIT "Could not fetch template '${cyn}${tname}${rst}'."
            fi
            ;;
        -n|--new|new|apply|run)
            local tname="${1:-}" sname="${2:-}"
            [[ -n "$tname" && -n "$sname" ]] || _log EXIT "Usage: csm tm new <template> <stackname>"
            _require_name "$tname" >/dev/null
            _require_name "$sname" >/dev/null
            _log INFO "Creating stack '${cyn}${sname}${rst}' from template '${cyn}${tname}${rst}'."
            local target_scope="local"
            if _has_swarm_ingress; then
                target_scope="swarm"
            fi
            _create_one_stack "$sname" "$target_scope" "$tname"
            ;;
        -u|--update|update|refresh)
            local mf
            if ! mf="$(_tmpl_sync_manifest)"; then
                _log EXIT "Could not refresh the template manifest from ${CSM_TEMPLATE_SOURCE:-gitlab}."
            fi
            _log PASS "Template manifest refreshed (${ylw}${mf}${rst})."
            # Best-effort refresh of already-cached template bodies (per-template failures warn, not fatal).
            local d n refreshed=0
            while IFS= read -r -d '' d; do
                n="$(basename "$d")"
                [[ -f "${d}/compose.yml" ]] || continue
                if [[ "${dry_run:-0}" == "1" ]]; then
                    _log INFO "Would re-fetch cached template '${n}'"
                elif _tmpl_fetch "$n" >/dev/null; then
                    refreshed=$((refreshed + 1))
                fi
            done < <(_list_stack_dirs "$csm_templates" 2>/dev/null)
            (( refreshed > 0 )) && _log PASS "Re-fetched ${refreshed} cached template(s)."
            ;;
        -r|--remove|remove|rm|delete)
            local tname="${1:-}"
            [[ -n "$tname" ]] || _log EXIT "Usage: csm tm rm <template>"
            _require_name "$tname" >/dev/null
            local d="${csm_templates}/${tname}"
            [[ -d "$d" ]] || _log EXIT "Template '${cyn}${tname}${rst}' is not cached at ${ylw}${d}${rst}."
            if [[ "${dry_run:-0}" == "1" ]]; then
                _log INFO "Would remove cached template dir: ${d}"
                return 0
            fi
            rm -rf "$d" && _log PASS "Removed cached template '${cyn}${tname}${rst}'."
            ;;
        *)
            _log FAIL "Unknown template action: ${mgn}$action${rst}"
            _log INFO "Usage: csm tm [list | show <t> | fetch <t> | new <t> <stack> | update | rm <t>]"
            return 1
            ;;
    esac
}

# =============================================================================
# SYSTEM INFO (public)
# =============================================================================

show_info() {
    _setup_variables
    _ensure_csm_state

    local tier="user"
    _is_system_install && tier="system"

    local runtime_label="Docker version"
    [[ "$csm_cmd" == "podman" ]] && runtime_label="Podman version"

    local runtime_version
    runtime_version="$("$csm_cmd" --version 2>/dev/null | head -1 | sed -E 's/^[A-Za-z]+ version //')"
    runtime_version="${runtime_version:-unavailable}"

    local daemon_note=""
    "$csm_cmd" info >/dev/null 2>&1 || daemon_note=" (daemon unreachable)"

    local compose_version="not available"
    if _detect_compose_plugin; then
        compose_version="$("$csm_cmd" compose version --short 2>/dev/null)"
        [[ -z "$compose_version" ]] && compose_version="$("$csm_cmd" compose version 2>/dev/null | head -1)"
        compose_version="${compose_version:-unknown}"
    fi

    local swarm_line
    if [[ "$csm_cmd" == "podman" ]]; then
        swarm_line="not supported (podman)"
    elif [[ "${swarm_active:-false}" == "true" ]]; then
        swarm_line="active"
    else
        swarm_line="inactive (stacks default to local scope)"
    fi

    local net_ext_status="missing (run: csm net create)" net_int_status="missing (run: csm net create)"
    "$csm_cmd" network inspect "$csm_net_external" >/dev/null 2>&1 && net_ext_status="ok"
    "$csm_cmd" network inspect "$csm_net_internal" >/dev/null 2>&1 && net_int_status="ok"

    local stack_count=0 _d
    while IFS= read -r -d '' _d; do
        stack_count=$((stack_count + 1))
    done < <(_list_stack_dirs "$csm_dir" 2>/dev/null)

    echo "${bld}Container Stack Manager${rst}"
    printf "  %-20s%s\n" "CSM version:" "${csm_version}"
    printf "  %-20s%s  (%s)\n" "Install tier:" "$tier" "$csm_dir"
    echo
    echo "${bld}Container Runtime${rst}"
    printf "  %-20s%s%s\n" "Runtime:" "$csm_cmd" "$daemon_note"
    printf "  %-20s%s\n" "${runtime_label}:" "$runtime_version"
    printf "  %-20s%s\n" "Compose version:" "$compose_version"
    printf "  %-20s%s\n" "Swarm:" "$swarm_line"
    echo
    echo "${bld}Networks${rst}"
    printf "  %-20s%s\n" "${csm_net_external}:" "$net_ext_status"
    printf "  %-20s%s\n" "${csm_net_internal}:" "$net_int_status"
    echo
    echo "${bld}Host${rst}"
    printf "  %-20s%s\n" "OS:" "$os_type"
    printf "  %-20s%s\n" "Running as:" "${csm_owner} (uid ${csm_uid}, gid ${csm_gid})"
    echo
    echo "${bld}Stacks${rst}"
    printf "  %-20s%s  (see 'csm ls' for status)\n" "Configured:" "$stack_count"
    echo
    echo "${bld}Updates${rst}"
    printf "  %-20s%s\n" "Source:" "${CSM_CORE_SOURCE:-gitlab}"
}

# =============================================================================
# SHELL ALIAS GENERATOR
# =============================================================================

_print_aliases() {
    _setup_variables
    _detect_runtime
    _log STEP "_print_aliases: genssh, ctupdate, cds"
    local runtime_sock
    runtime_sock="$(_runtime_socket)"
    cat <<ALIAS
# Container Stack Manager — shell helpers
# Source this in your shell rc:  eval "\$(csm --aliases)"

# Check host and container IPs
iphost() { echo "Host IP: \$(curl -fsSL http://ifconfig.me 2>/dev/null || wget -qO- http://ifconfig.me)"; }
iplan() { echo "Container IP: \$(${csm_cmd} container exec -it "\${1}" curl -fsSL http://ipinfo.io 2>/dev/null || wget -qO- http://ipinfo.io)"; }
ipvpn() { echo "Container IP: \$(${csm_cmd} container exec -it "\${1}" curl -fsSL http://ipinfo.io/ip 2>/dev/null || wget -qO- http://ipinfo.io/ip)" && \\
            echo "     Host IP: \$(curl -fsSL http://ifconfig.me 2>/dev/null || wget -qO- http://ifconfig.me)"; }
# Create encryption key
genkey() { openssl rand -hex \${1:-32}; }
# Watchtower speaks the Docker API, so the socket always mounts to /var/run/docker.sock inside.
wtup() {
    [[ -n \$1 ]] || { echo "Usage: wtup <container-name>"; return 1; }
    [[ -S ${runtime_sock} ]] || { echo "wtup: runtime socket ${runtime_sock} not found"; return 1; }
    ${csm_cmd} run --rm --name "\$1-update" -v ${runtime_sock}:/var/run/docker.sock ghcr.io/nicholas-fedor/watchtower --run-once "\$1"
}
# cd into stacks directory or a specific stack
function cds { cd "${csm_dir}\${1:+/\$1}"; }
ALIAS
}

# =============================================================================
# SELF-UPDATE
# =============================================================================

#   Usage: _core_url [source] [kind]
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

_refresh_core_source() {
    local repo_path="$1" f
    local -a sources=("${CSM_CORE_SOURCE:-gitlab}")
    [[ "${CSM_CORE_SOURCE:-gitlab}" != "github" ]] && sources+=("github")

    for f in install-csm.sh VERSION; do
        local tmp base src ok=0
        tmp="$(mktemp)"
        for src in "${sources[@]}"; do
            base="$(_core_url "$src" raw)" || continue
            if curl -fsSL --max-time 15 "${base}/${f}" -o "$tmp" 2>/dev/null \
                && [[ -s "$tmp" ]] \
                && { [[ "$f" != *.sh ]] || bash -n "$tmp" 2>/dev/null; }; then
                mkdir -p "$repo_path"
                mv -f "$tmp" "${repo_path}/${f}"
                ok=1
                break
            fi
        done
        if [[ "$ok" != 1 ]]; then
            rm -f "$tmp"
            _log WARN "csm_update: could not refresh ${f} from ${CSM_CORE_SOURCE:-gitlab}/github; using existing copy if present."
        fi
    done
}

csm_update() {
    local repo_path="${CSM_REPO_PATH:-}"
    local installer=""

    if [[ -z "$repo_path" ]]; then
        _log EXIT "CSM_REPO_PATH is not set in ${ylw}user.conf${rst}. Re-run ${ylw}install-csm.sh${rst} to set it, then retry."
    fi

    if [[ -d "${repo_path}/.git" ]]; then
        _log INFO "Refreshing ${ylw}${repo_path}${rst} via git pull..."
        git -C "$repo_path" pull --ff-only \
            || _log WARN "git pull in ${ylw}${repo_path}${rst} failed; continuing with what's currently on disk."
    else
        _log STEP "csm_update: no git checkout at ${repo_path}; refreshing install-csm.sh/VERSION over HTTPS"
        _refresh_core_source "$repo_path"
    fi

    installer="${repo_path}/install-csm.sh"
    if [[ ! -f "$installer" ]]; then
        _log EXIT "Installer not found at ${ylw}${installer}${rst}. Verify CSM_REPO_PATH in ${ylw}user.conf${rst}."
    fi

    _log INFO "Running upgrade from ${ylw}${repo_path}${rst} ..."
    if _is_system_install; then
        exec sudo bash "$installer" --update --system
    else
        exec bash "$installer" --update
    fi
}

# =============================================================================
# MIGRATE (switch between user and system install)
# =============================================================================

# Re-execs install-csm.sh --migrate. Reachable as `csm mg|-m|--migrate <system|user|s|u>`.
csm_migrate() {
    local target="${1:-}" flag=""
    case "$target" in
        s|sys|system)  flag="system" ;;
        u|usr|user)    flag="user" ;;
        *) _log EXIT "migrate requires a target: system or user" ;;
    esac

    local repo_path="${CSM_REPO_PATH:-}"
    if [[ -z "$repo_path" ]]; then
        _log EXIT "CSM_REPO_PATH is not set in ${ylw}user.conf${rst}. Re-run ${ylw}install-csm.sh${rst} to set it, then retry."
    fi

    if [[ -d "${repo_path}/.git" ]]; then
        _log INFO "Refreshing ${ylw}${repo_path}${rst} via git pull..."
        git -C "$repo_path" pull --ff-only \
            || _log WARN "git pull in ${ylw}${repo_path}${rst} failed; continuing with what's currently on disk."
    else
        _log STEP "csm_migrate: no git checkout at ${repo_path}; refreshing install-csm.sh/VERSION over HTTPS"
        _refresh_core_source "$repo_path"
    fi

    local installer="${repo_path}/install-csm.sh"
    if [[ ! -f "$installer" ]]; then
        _log EXIT "Installer not found at ${ylw}${installer}${rst}. Verify CSM_REPO_PATH in ${ylw}user.conf${rst}."
    fi

    # Run under sudo whenever system is involved on either end.
    if _is_system_install || [[ "$flag" == "system" ]]; then
        exec sudo bash "$installer" --migrate "$flag"
    else
        exec bash "$installer" --migrate "$flag"
    fi
}

# =============================================================================
# HELP (public)
# =============================================================================

show_help() {
    _setup_variables
    cat <<EOF
${bld}Container Stack Manager (CSM) v-${mgn}${csm_version}${rst}

${bld}Usage:${rst} csm <command> [<stack-name>] [options]
       ${bld}sm${rst} is the same command under a shorter name.

${bld}Stack Lifecycle:${rst}
 cr | create | new | -c | --create  <stack>...  Create stack directories + compose scaffolds
                      [--local|--swarm]         Force scope for the new stack(s)
                                                    (default: swarm if ingress exists, else local)
 ed | edit      | -e | --edit       <stack>     Open compose.yml in \$EDITOR
 rn | rename    | -r | --rename     <old> <new> Rename a stack directory
 rc | recreate  |    | --recreate   <stack>     Delete and recreate stack from scratch (prompts)
 bu | backup    |    | --backup     [stack]     Archive stack to .backups/ as tar.gz;
                                                    omit stack to back up ALL stacks
 dt | delete    |    | --delete      <stack>    Backup, remove containers, delete stack + data
 rm | remove    |    | --remove      <stack>    Remove containers + Docker volumes only (like
                                                    'docker rm'); leaves appdata/ and compose
                                                    files on disk untouched — no backup, no prompt
 xx | purge     |    | --purge      [stacks...] Purge stacks + data (optionally nuke that stack's
                                                    backups); omit stacks to purge ALL (double
                                                    confirms; never touches backups — delete those
                                                    manually)

${bld}Stack Operations:${rst}
 up             | -u | --up         <stack>     Deploy stack (up -d --remove-orphans)
 dn | down      | -d | --down       <stack>     Stop and remove containers (down)
 bn | bounce    | -b | --bounce     <stack>     Bring stack down then back up
 st | start          | --start      <stack>     Start stopped containers
 sp | stop           | --stop       <stack>     Stop containers without removing
 rs | restart        | --restart    <stack>     Restart containers
 ud | update         | --update     <stack>     Pull latest images then redeploy
 [-w|--wait] on up/bn/rs/ud                     Swarm only: block until services converge
                                                    instead of returning once Swarm accepts

${bld}Information:${rst}
 in | inspect   | -i | --inspect    <stack>     Inspect + validate stack config
 lg | logs      | -g | --logs       <stack> [n] Display logs (default: last 50 lines)
 ls | list      | -l | --list [flags]           List all stacks (default: no ports)
                      [-p|--ports]              Lists all stacks with ports displayed
                      [--no-unmanaged]            Skip unmanaged compose project detection
 ps | process   | -p | --process    [stack]     Show status of <stack> containers in a list;
                                                    omit <stack> to list all running containers (flat)
                      [-a|--all]                    No stack: list ALL containers, any status (flat)
                      [-s|--stacks]                 No stack: per-stack Swarm breakdown (running only)
 tm | template  | -t | --template   [action]    Manage app-stack templates from the configured repo
                      [ list]                   List templates from the manifest (default)
                      [ show]   <t>             Print a template's compose.yml for review
                      [ fetch]  <t>             Download a template into the local cache
                      [ new]    <t> <stack>     Create a new stack scaffolded from template <t>
                      [ update]                 Refresh the cached template manifest
                      [ rm]     <t>             Remove a cached template
 nt | net       | -n | --net        [action]    Network information (subcommands)
                      [-h|--host]               Display host networking info
                      [-i|--inspect] <name>     Inspect specific container network
                      [-l|--list]               List container networks on host
                      [-c|--create] [name]      Create missing CSM networks (or just <name>);
                                                    overlay on an active Swarm, bridge otherwise

${bld}Volumes:${rst}
 vo | volume         | --volume      <stack> [action] [vol] [path]
                      [ list]                   List volumes for <stack> (default)
                      [ path]  <vol>            Print a volume's host mountpoint
                      [ shell] <vol>            Open a shell in the volume at /data
                      [ pull]  <vol> <dest-dir> Archive volume to <dest-dir>/<vol>.tar.gz
                      [ push]  <vol> <tarball>  Restore a tarball into the volume
                                                    Helper image via \$CSM_VOL_IMAGE (default alpine)

${bld}Configuration:${rst}
 cg | config         | --config      [action]   CSM Configuration settings management
                      [ -e|--edit]                 Edit/Update CSM config variables
                      [ -r|--reload]               Reload current config variables
                      [ -s|--show]                 Display active configuration (default)

${bld}Secrets:${rst}
 sc | secret    | -s | --secret       [action]  Create a Docker secret (swarm required)
                      [ -l|--list]                 List all Docker secrets
                      [ -n|--new] <name>           Explicitly create a Docker secret
                      [ -r|--remove] <name>        Remove a Docker secret and its backup file

${bld}Maintenance:${rst}
 fp |                | --fix-perms    [stack]   Fix permissions on CSM dir or one stack
                                                    Skips: appdata/ (container-owned), certs/ and
                                                    .secrets/ (set to 700/600). Run with sudo to
                                                    also fix ownership (uid:gid).
 mg | migrate   | -m | --migrate <system|user>  Move this install between user (usr) (\$HOME/stacks)
                                                    and system (sys) (/srv/stacks) tiers, via
                                                    install-csm.sh --migrate (stops affected
                                                    stacks first; sudo required for system side).

${bld}Options:${rst}
                        --debug                  Show verbose step-by-step logging, for any command
                        --dry-run                Show what would be done, for any command, without doing it
                        --force                  Skip confirmation prompts, for any command
 al | aliases   | -a | --aliases                Print shell aliases to eval in your shell rc
 hp | help      | -h | --help                   Show this help
 vn | version   | -v | --version                Show version
                      [-u|--update]             Re-run the installer to upgrade csm (sudo for system installs)
      info           | --info                   Show CSM, runtime, and environment diagnostic info

${bld}Notes:${rst}
    Every command accepts its 2-letter code, bare long-form word, and --long-form
        interchangeably (e.g. cr, create, and --create are all the same command).
    Single-letter short flags (-a -b -c -d -e -g -h -i -l -m -n -p -r -s -t -u -v)
        are exactly equivalent too, but never combine with each other
        (each command does one thing at a time).
    System flags --dry-run/--force/--debug remain --long-form only (no bare word,
        to avoid ever mistaking a stack literally named "force" or "debug").

${bld}Container Stack Manager (csm.sh) version:${rst} ${mgn}${csm_version}${rst}
EOF
}

# =============================================================================
# COMMAND DISPATCHER
# =============================================================================

main() {
    _color_setup
    _detect_os
    _setup_variables

    # Strip long-form global modifiers from anywhere in the arg list first.
    local -a _args=()
    local _arg
    for _arg in "$@"; do
        case "$_arg" in
            --dry-run) dry_run=1 ;;
            --force)   forced_mode=1 ;;
            --debug)   csm_debug=1 ;;
            *)         _args+=("$_arg") ;;
        esac
    done
    set -- "${_args[@]}"

    local cmd="${1:-}"
    if [[ -z "$cmd" ]]; then show_help; exit 0; fi

    # Normalize single-dash short flags to their canonical 2-letter bare word.
    if [[ "$cmd" =~ ^-[abcdeghilmnprstuv]+$ ]]; then
        local _opt _resolved=""
        local OPTIND=1
        while getopts "abcdeghilmnprstuv" _opt "$cmd"; do
            if [[ -n "$_resolved" ]]; then
                _log EXIT "Cannot combine multiple actions in one option: '${mgn}${cmd}${rst}'"
            fi
            case "$_opt" in
                a) _resolved="al" ;;
                b) _resolved="bn" ;;
                c) _resolved="cr" ;;
                d) _resolved="dn" ;;
                e) _resolved="ed" ;;
                g) _resolved="lg" ;;
                h) _resolved="hp" ;;
                i) _resolved="in" ;;
                l) _resolved="ls" ;;
                m) _resolved="mg" ;;
                n) _resolved="nt" ;;
                p) _resolved="ps" ;;
                r) _resolved="rn" ;;
                s) _resolved="sc" ;;
                t) _resolved="tm" ;;
                u) _resolved="up" ;;
                v) _resolved="vn" ;;
            esac
        done
        cmd="$_resolved"
        set -- "$cmd" "${@:2}"
    fi

    case "$cmd" in
        al| aliases     |--aliases )    _print_aliases; exit 0 ;;
        hp| *help       |"")            show_help; exit 0 ;;
            info        |--info    )    show_info; exit 0 ;;
            status      |--status  )    show_info; exit 0 ;;
        mg| migrate     |--migrate )    csm_migrate "${2:-}"; exit 0 ;;
        vn| version     |--version )
            case "${2:-}" in
                -u      |--update) csm_update ;;
                *)          echo "Container Stack Manager v-${mgn}${csm_version}${rst}" ;;
            esac
            exit 0
            ;;
    esac

    _check_prereqs
    shift || true

    case "$cmd" in
        cr|create   |--create)      stack_create            "$@" ;;
        nw|new      |--new)         stack_create            "$@" ;;
        ed|edit     |--edit)        stack_edit              "$@" ;;
        rn|rename   |--rename)      stack_rename            "$@" ;;
        bu|backup   |--backup)      stack_backup            "$@" ;;
        ls|list     |--list)        stack_list              "$@" ;;
        rc|recreate |--recreate)    stack_recreate          "$@" ;;
        dt|delete   |--delete)      stack_delete            "$@" ;;
        rm|remove   |--remove)      stack_ops "remove"      "$@" ;;
        xx|purge    |--purge)       stack_purge             "$@" ;;
        bn|bounce   |--bounce)      stack_ops "bounce"      "$@" ;;
        up          |--up)          stack_ops "up"          "$@" ;;
        dn|down     |--down)        stack_ops "down"        "$@" ;;
        rs|restart  |--restart)     stack_ops "restart"     "$@" ;;
        sp|stop     |--stop)        stack_ops "stop"        "$@" ;;
        st|start    |--start)       stack_ops "start"       "$@" ;;
        ud|update   |--update)      stack_ops "update"      "$@" ;;
        in|inspect  |--inspect)     stack_info "inspect"    "$@" ;;
        lg|logs     |--logs)        stack_info "logs"       "$@" ;;
        ps|process  |--process)     stack_ps                "$@" ;;
        vo|volume   |--volume)      stack_vol               "$@" ;;
        nt|net      |--net)         net_info                "$@" ;;
        cg|config   |--config)      manage_config           "$@" ;;
        tm|template |--template)    manage_template         "$@" ;;
        sc|secret   |--secret)      secret_dispatch         "$@" ;;
        fp          |--fix-perms)   stack_fix_perms         "$@" ;;
        *) _log FAIL "Unknown command: '${mgn}$cmd${rst}'"; show_help; exit 1 ;;
    esac
}

main "$@"
