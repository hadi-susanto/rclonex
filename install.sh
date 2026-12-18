#!/usr/bin/env bash
set -euo pipefail

# Bootstrap installer for rclonex. Without a clone:
#   curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash -s -- --force
# It clones the repository into ./rclonex (or --dir), or fast-forwards an
# existing clone there, then links rclonex into ~/.local/bin and its bash
# completion into bash-completion's user directory. Inside a clone,
# ./install.sh uses that clone instead.
#
# It runs before the repository exists, so it sources nothing from lib/ and
# carries its own small log helpers with the same prefixes and color rules.
# It never uses sudo and never installs packages.

__REPO_SLUG="hadi-susanto/rclonex"
__SSH_URL="git@github.com:${__REPO_SLUG}.git"
__HTTPS_URL="https://github.com/${__REPO_SLUG}.git"

# Same rules as lib/color.sh: a non-empty NO_COLOR disables colors, a set and
# non-zero FORCE_COLOR enables them, otherwise stderr's TTY decides.
__color_enabled() {
    if [[ -n "${NO_COLOR:-}" ]]; then
        return 1
    fi

    if [[ -n "${FORCE_COLOR:-}" && "${FORCE_COLOR}" != "0" ]]; then
        return 0
    fi

    [[ -t 2 ]]
}

# Prints "<colored prefix> <message>" to stderr and never fails.
__log_write() {
    local code="$1"
    local prefix="$2"
    shift 2

    if __color_enabled; then
        prefix=$'\e['"${code}m${prefix}"$'\e[0m'
    fi

    printf '%s %s\n' "$prefix" "$*" >&2 || true

    return 0
}

__log_info() {
    __log_write 34 "[INFO]" "$@"
}

__log_warn() {
    __log_write 33 "[WARN]" "$@"
}

__log_error() {
    __log_write 31 "[ERR ]" "$@"
}

__log_success() {
    __log_write 32 "[ OK ]" "$@"
}

##
# __require_bash <major> <minor>
#
# Checks the Bash version against the 4.4 minimum (D19). The version is a
# parameter because BASH_VERSINFO is read-only and tests pass fake values.
#
# Returns:
#   1 (after logging) when the version is older than 4.4.
#
__require_bash() {
    local major="$1"
    local minor="$2"

    if (( major < 4 || (major == 4 && minor < 4) )); then
        __log_error "rclonex needs Bash 4.4 or newer (found $major.$minor)"

        return 1
    fi
}

##
# __refuse_root <euid>
#
# rclonex is user-only. The user ID is a parameter because EUID is read-only
# and tests pass fake values.
#
# Returns:
#   1 (after logging) when euid is 0.
#
__refuse_root() {
    local euid="$1"

    if (( euid == 0 )); then
        __log_error "rclonex is user-only; run without sudo"

        return 1
    fi
}

__usage() {
    cat <<'EOF'
Usage: curl -fsSL https://raw.githubusercontent.com/hadi-susanto/rclonex/main/install.sh | bash [-s -- OPTIONS]
       ./install.sh [OPTIONS]          (inside a clone: uses that clone)

Clones rclonex into ./rclonex under the current directory (or updates the
clone already there), links rclonex into a bin directory, and creates the
config directory. Services run from the clone, so keep it where it is.
Never needs sudo.

Options:
  --dir DIR       Where to clone (default: $RCLONEX_DIR, else ./rclonex)
  --branch B      Branch for a fresh clone (default: $RCLONEX_BRANCH, else
                  the repository's default branch)
  --bin-dir DIR   Where to create the rclonex link
                  (default: $RCLONEX_BIN_DIR, else ~/.local/bin)
  --force         Replace a file or a foreign link at the link paths
  --uninstall     Remove the links if they point to an rclonex clone
                  (the clone, config, and services are kept)
  -h, --help      Show this help

Bash completion is linked into
${BASH_COMPLETION_USER_DIR:-${XDG_DATA_HOME:-~/.local/share}/bash-completion}/completions;
for zsh, add the clone's completion directory to fpath in ~/.zshrc.
EOF
}

# shellcheck disable=SC2034,SC2153 # namerefs write to the caller's arrays
__parse_args() {
    local options_name="$1"
    local args_name="$2"
    shift 2

    local -n options_ref="$options_name"
    local -n args_ref="$args_name"

    options_ref=(
        [BIN_DIR]=""
        [BRANCH]=""
        [DIR]=""
        [FORCE]=0
        [HELP]=0
        [UNINSTALL]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --dir | --branch | --bin-dir)
                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    __log_error "Option $1 requires a value"

                    return 2
                fi

                case "$1" in
                    --dir) options_ref[DIR]="$2" ;;
                    --branch) options_ref[BRANCH]="$2" ;;
                    --bin-dir) options_ref[BIN_DIR]="$2" ;;
                esac

                shift 2
                ;;

            --force)
                options_ref[FORCE]=1
                shift
                ;;

            --uninstall)
                options_ref[UNINSTALL]=1
                shift
                ;;

            -h | --help)
                options_ref[HELP]=1
                shift
                ;;

            --)
                shift
                args_ref+=("$@")
                break
                ;;

            -*)
                __log_error "Unknown option: $1"

                return 2
                ;;

            *)
                args_ref+=("$1")
                shift
                ;;
        esac
    done
}

# shellcheck disable=SC2178 # args_ref is a nameref to the caller's array
__validate_options() {
    local args_name="$2"
    local -n args_ref="$args_name"

    if (( ${#args_ref[@]} > 0 )); then
        __log_error "install.sh takes no arguments: ${args_ref[*]} (see 'install.sh --help')"

        return 2
    fi
}

# Prints the directory of this script when it is run as a file next to an
# rclonex entrypoint (local mode, D31). Fails when piped or run as a copy.
__local_repo() {
    local source="${BASH_SOURCE[0]:-}"
    local dir

    [[ -n "$source" && -f "$source" ]] || return 1
    dir="$(dirname -- "$(readlink -f -- "$source")")"
    [[ -f "$dir/rclonex" ]] || return 1
    printf '%s\n' "$dir"
}

__config_dir() {
    printf '%s\n' "${RCLONEX_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/rclonex}"
}

# The directory bash-completion v2 loads user completions from on demand.
__completion_dir() {
    printf '%s\n' "${BASH_COMPLETION_USER_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion}/completions"
}

__unit_dir() {
    printf '%s\n' "${RCLONEX_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
}

# Succeeds when dir is a git clone owned by the current user whose origin is
# the rclonex repository.
__is_rclonex_clone() {
    local dir="$1"
    local url

    [[ -e "$dir/.git" && -O "$dir" && -O "$dir/.git" ]] || return 1
    command -v git > /dev/null 2>&1 || return 1
    url="$(git -C "$dir" config --get remote.origin.url </dev/null 2>/dev/null)" || return 1
    [[ "$url" == *"$__REPO_SLUG" || "$url" == *"$__REPO_SLUG.git" ]]
}

# Prints the SSH URL when GitHub accepts the user's key, else HTTPS (D28).
# Host keys are never accepted on the fly: with BatchMode, ssh fails unless
# github.com is already in known_hosts, and HTTPS is used then. stdin is
# /dev/null: when piped, the script itself is on stdin.
__clone_url() {
    local output=""

    if command -v ssh > /dev/null 2>&1; then
        # GitHub closes the session after authenticating, so ssh exits 1.
        output="$(ssh -T -o BatchMode=yes -o ConnectTimeout=10 \
            -o StrictHostKeyChecking=yes git@github.com </dev/null 2>&1)" || true
    fi

    if [[ "$output" == *"successfully authenticated"* ]]; then
        __log_info "GitHub SSH access found; cloning over SSH"
        printf '%s\n' "$__SSH_URL"

        return 0
    fi

    __log_info "No GitHub SSH access; cloning over HTTPS"
    printf '%s\n' "$__HTTPS_URL"
}

# Clones the repository into dir, or fast-forwards the rclonex clone already
# there (D30). The branch only applies to a fresh clone.
__fetch_repo() {
    local dir="$1"
    local branch="$2"
    local url
    local -a clone_args=()

    if ! command -v git > /dev/null 2>&1; then
        __log_error "git is required to install rclonex (for example: sudo apt install git)"

        return 1
    fi

    if __is_rclonex_clone "$dir"; then
        if [[ -n "$branch" ]]; then
            __log_warn "--branch is ignored for an existing clone; switch branches with git"
        fi

        __log_info "Updating the clone in $dir"

        if ! git -C "$dir" pull --ff-only </dev/null; then
            __log_error "Cannot update $dir; resolve it with git and run install.sh again"

            return 1
        fi

        return 0
    fi

    if [[ -e "$dir" || -L "$dir" ]]; then
        __log_error "$dir exists and is not an rclonex clone; move it away or pass --dir"

        return 1
    fi

    if [[ -n "$branch" ]]; then
        clone_args+=(--branch "$branch")
    fi

    url="$(__clone_url)"
    __log_info "Cloning $url into $dir"

    if ! git clone "${clone_args[@]}" -- "$url" "$dir" </dev/null; then
        __log_error "Cannot clone $url"

        return 1
    fi
}

# Fills services_name with the pairs of managed mount services and
# schedules_name with the pairs of managed schedules.
# shellcheck disable=SC2178 # namerefs to the caller's arrays
__managed_unit_pairs() {
    local services_name="$1"
    local schedules_name="$2"
    local -n services_ref="$services_name"
    local -n schedules_ref="$schedules_name"
    local file
    local name
    local first
    local kind
    local marker="# Managed by rclonex"

    services_ref=()
    schedules_ref=()

    for file in "$(__unit_dir)"/rclonex-*.service; do
        # Templates (rclonex-notify@.service) are not pairs.
        if [[ -L "$file" || ! -f "$file" || "${file##*/}" == *@* ]]; then
            continue
        fi

        first=""
        kind=""
        { IFS= read -r first && IFS= read -r kind; } < "$file" || true

        if [[ "$first" != "$marker" ]]; then
            continue
        fi

        name="${file##*/rclonex-}"

        if [[ "$kind" == "# Kind: schedule" ]]; then
            schedules_ref+=("${name%.service}")
        else
            services_ref+=("${name%.service}")
        fi
    done
}

# Creates or keeps the link. Fails without --force when something else is
# there, and always fails on a directory.
__place_link() {
    local link="$1"
    local target="$2"
    local force="$3"
    local current=""

    if [[ -L "$link" && "$(readlink -f -- "$link" || true)" == "$target" ]]; then
        __log_info "already installed: $link -> $target"

        return 0
    fi

    if [[ -d "$link" && ! -L "$link" ]]; then
        __log_error "$link is a directory; remove it or choose another --bin-dir"

        return 1
    fi

    if [[ ! -e "$link" && ! -L "$link" ]]; then
        if ! ln -s -- "$target" "$link"; then
            __log_error "Cannot create $link"

            return 1
        fi

        return 0
    fi

    if [[ -L "$link" ]]; then
        current="a link to $(readlink -- "$link")"
    else
        current="a file"
    fi

    if (( ! force )); then
        __log_error "$link already exists ($current); pass --force to replace it"

        return 1
    fi

    if ! ln -sfn -- "$target" "$link"; then
        __log_error "Cannot replace $link"

        return 1
    fi

    __log_warn "Replaced $link ($current)"
}

# Links the bash completion into bash-completion's user directory and prints
# the zsh setup line (D100). Completion is optional, so every problem here is
# a warning and the install still succeeds.
__install_completion() {
    local repo="$1"
    local force="$2"
    local target
    local dir
    local link
    local current=""
    local bash_completion="${RCLONEX_BASH_COMPLETION_FILE:-/usr/share/bash-completion/bash_completion}"

    target="$(readlink -f -- "$repo/completion/rclonex.bash" || true)"

    if [[ -z "$target" || ! -f "$target" ]]; then
        __log_warn "$repo/completion/rclonex.bash not found; Tab completion is not installed"

        return 0
    fi

    dir="$(__completion_dir)"
    link="$dir/rclonex"

    if [[ -L "$link" && "$(readlink -f -- "$link" || true)" == "$target" ]]; then
        __log_info "bash completion already installed: $link"
    elif [[ -d "$link" && ! -L "$link" ]]; then
        __log_warn "$link is a directory; bash completion is not installed"
    elif [[ ! -e "$link" && ! -L "$link" ]]; then
        if mkdir -p -- "$dir" && ln -s -- "$target" "$link"; then
            __log_success "Installed bash completion $link -> $target"
        else
            __log_warn "Cannot create $link; bash completion is not installed"
        fi
    else
        if [[ -L "$link" ]]; then
            current="a link to $(readlink -- "$link")"
        else
            current="a file"
        fi

        if (( ! force )); then
            __log_warn "$link already exists ($current); pass --force to replace it with rclonex's bash completion"
        elif ln -sfn -- "$target" "$link"; then
            __log_warn "Replaced $link ($current) with rclonex's bash completion"
        else
            __log_warn "Cannot replace $link; bash completion is not installed"
        fi
    fi

    if [[ ! -f "$bash_completion" ]]; then
        __log_warn "bash-completion not found; install the bash-completion package, or add this line to ~/.bashrc:"
        __log_warn "  source $target"
    fi

    __log_info "zsh: add fpath=($(dirname -- "$target") \$fpath) before compinit in ~/.zshrc"
}

# Removes the bash completion link when it points into the local clone or
# any rclonex clone, like the rclonex link (D32, D100).
__uninstall_completion() {
    local local_repo="$1"
    local link
    local resolved
    local repo

    link="$(__completion_dir)/rclonex"

    if [[ ! -e "$link" && ! -L "$link" ]]; then
        return 0
    fi

    resolved="$(readlink -f -- "$link" || true)"
    repo="$(dirname -- "$(dirname -- "$resolved")")"

    if [[ ! -L "$link" || "$resolved" != */completion/rclonex.bash ]] \
        || { [[ "$repo" != "$local_repo" ]] && ! __is_rclonex_clone "$repo"; }; then
        __log_warn "$link does not point into an rclonex clone; not removing it"

        return 0
    fi

    if ! rm -- "$link"; then
        __log_warn "Cannot remove $link"

        return 0
    fi

    __log_success "Removed $link"
}

__check_tools() {
    local bin_dir="$1"

    if [[ ":$PATH:" != *":$bin_dir:"* ]]; then
        __log_warn "$bin_dir is not on PATH; add this line to ~/.bashrc or ~/.profile:"
        __log_warn "  export PATH=\"$bin_dir:\$PATH\""
    fi

    if ! command -v rclone > /dev/null 2>&1; then
        __log_warn "rclone not found on PATH (see https://rclone.org/install/)"
    fi

    if ! command -v fusermount3 > /dev/null 2>&1 && ! command -v fusermount > /dev/null 2>&1; then
        __log_warn "neither fusermount3 nor fusermount found; mounts need the fuse3 package"
    fi
}

__install() {
    local repo="$1"
    local bin_dir="$2"
    local force="$3"
    local target
    local link="$bin_dir/rclonex"
    local config_dir

    target="$(readlink -f -- "$repo/rclonex" || true)"

    if [[ -z "$target" || ! -f "$target" ]]; then
        __log_error "$repo/rclonex not found; is $repo an rclonex clone?"

        return 1
    fi

    if [[ ! -x "$target" ]] && ! chmod +x -- "$target"; then
        __log_error "Cannot make $target executable"

        return 1
    fi

    if ! mkdir -p -- "$bin_dir"; then
        __log_error "Cannot create $bin_dir"

        return 1
    fi

    __place_link "$link" "$target" "$force" || return 1
    __install_completion "$(dirname -- "$target")" "$force"

    config_dir="$(__config_dir)"

    if ! mkdir -p -- "$config_dir/pairs.d"; then
        __log_error "Cannot create $config_dir/pairs.d"

        return 1
    fi

    __check_tools "$bin_dir"

    __log_success "Installed $link -> $target"
    __log_info "rclonex runs from $repo; services use it too, so do not move or delete it"
    __log_info "Next: 'rclonex add <pair>' to define a pair, then 'rclonex check'"
}

# Removes the link when it points into the local clone or any rclonex clone
# (D32), then prints how to remove the rest.
__uninstall() {
    local local_repo="$1"
    local bin_dir="$2"
    local link="$bin_dir/rclonex"
    local resolved
    local repo
    local -a services=()
    local -a schedules=()
    local pair
    local config_dir

    __uninstall_completion "$local_repo"

    if [[ ! -e "$link" && ! -L "$link" ]]; then
        __log_info "Not installed: $link does not exist"

        return 0
    fi

    resolved="$(readlink -f -- "$link" || true)"
    repo="$(dirname -- "$resolved")"

    if [[ ! -L "$link" || "${resolved##*/}" != "rclonex" ]] \
        || { [[ "$repo" != "$local_repo" ]] && ! __is_rclonex_clone "$repo"; }; then
        __log_error "$link does not point into an rclonex clone; not removing it"

        return 1
    fi

    if ! rm -- "$link"; then
        __log_error "Cannot remove $link"

        return 1
    fi

    __log_success "Removed $link"

    __managed_unit_pairs services schedules

    if (( ${#services[@]} + ${#schedules[@]} > 0 )); then
        __log_warn "These services and schedules run $repo/rclonex and break if $repo is deleted:"

        for pair in "${services[@]}"; do
            __log_info "  $repo/rclonex service disable $pair"
        done

        for pair in "${schedules[@]}"; do
            __log_info "  $repo/rclonex schedule disable $pair"
        done
    fi

    __log_info "The clone is kept; to delete it: rm -r $repo"
    __log_info "If ~/.zshrc adds $repo/completion to fpath, remove that line"
    config_dir="$(__config_dir)"

    if [[ -d "$config_dir" ]]; then
        __log_info "Config is kept; to delete it: rm -r $config_dir"
    fi
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local local_repo=""
    local repo
    local dir
    local branch
    local bin_dir

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        __usage

        return 0
    fi

    __validate_options options args || return $?

    dir="${options[DIR]:-${RCLONEX_DIR:-$PWD/rclonex}}"
    branch="${options[BRANCH]:-${RCLONEX_BRANCH:-}}"
    bin_dir="${options[BIN_DIR]:-${RCLONEX_BIN_DIR:-$HOME/.local/bin}}"

    # D25: only the resolved paths are used from here on.
    dir="$(readlink -m -- "$dir")"
    bin_dir="$(readlink -m -- "$bin_dir")"
    local_repo="$(__local_repo || true)"

    if (( options[UNINSTALL] )); then
        if (( options[FORCE] )) || [[ -n "${options[BRANCH]}" ]]; then
            __log_warn "--force and --branch have no effect with --uninstall"
        fi

        __uninstall "$local_repo" "$bin_dir"

        return $?
    fi

    if [[ -n "$local_repo" ]]; then
        if [[ -n "${options[DIR]}${options[BRANCH]}" ]]; then
            __log_warn "--dir and --branch are ignored: using the clone at $local_repo"
        fi

        repo="$local_repo"
    else
        __fetch_repo "$dir" "$branch" || return $?
        repo="$dir"
    fi

    __install "$repo" "$bin_dir" "${options[FORCE]}"
}

# Runs when executed or piped into bash (BASH_SOURCE is empty then), but not
# when sourced, so tests can call the guards with fake values (D20).
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    __require_bash "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}" || exit 1
    __refuse_root "$EUID" || exit 1
    main "$@"
fi
