#!/usr/bin/env bash
set -euo pipefail

# Standalone installer: links <repo>/rclonex into a bin directory and creates
# the config directory. It sources nothing from lib/, so it carries its own
# small log helpers with the same prefixes and color rules.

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
Usage: ./install.sh [--bin-dir DIR] [--force]
       ./install.sh --uninstall [--bin-dir DIR]

Links rclonex into a bin directory and creates the config directory.
Run it from a clone of the repository, as your own user (never with sudo).

Options:
  --bin-dir DIR   Where to create the rclonex link
                  (default: $RCLONEX_BIN_DIR, else ~/.local/bin)
  --force         Replace a file or a foreign link at the link path
  --uninstall     Remove the link if it points to this repository
                  (config and services are kept)
  -h, --help      Show this help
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
        [FORCE]=0
        [HELP]=0
        [UNINSTALL]=0
    )
    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --bin-dir)
                if (( $# < 2 )) || [[ "$2" == -* ]]; then
                    __log_error "Option --bin-dir requires a value"

                    return 2
                fi

                options_ref[BIN_DIR]="$2"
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
        __log_error "install.sh takes no arguments: ${args_ref[*]} (see './install.sh --help')"

        return 2
    fi
}

# Prints the absolute bin directory (D25): --bin-dir, else RCLONEX_BIN_DIR,
# else ~/.local/bin.
__bin_dir() {
    local dir="$1"

    if [[ -z "$dir" ]]; then
        dir="${RCLONEX_BIN_DIR:-$HOME/.local/bin}"
    fi

    readlink -m -- "$dir"
}

__config_dir() {
    printf '%s\n' "${RCLONEX_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/rclonex}"
}

__unit_dir() {
    printf '%s\n' "${RCLONEX_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
}

# Succeeds when path is a symlink that resolves to target.
__links_to() {
    local path="$1"
    local target="$2"
    local resolved

    [[ -L "$path" ]] || return 1
    resolved="$(readlink -f -- "$path")" || return 1
    [[ "$resolved" == "$target" ]]
}

# Fills pairs_name with the pairs of managed rclonex units.
# shellcheck disable=SC2178 # pairs_ref is a nameref to the caller's array
__managed_unit_pairs() {
    local pairs_name="$1"
    local -n pairs_ref="$pairs_name"
    local file
    local name
    local first
    local marker="# Managed by rclonex"

    pairs_ref=()

    for file in "$(__unit_dir)"/rclonex-*.service; do
        if [[ -L "$file" || ! -f "$file" ]]; then
            continue
        fi

        first=""
        IFS= read -r first < "$file" || true

        if [[ "$first" == "$marker" ]]; then
            name="${file##*/rclonex-}"
            pairs_ref+=("${name%.service}")
        fi
    done
}

# Creates or keeps the link at link_path. Fails without --force when
# something else is there, and always fails on a directory.
__place_link() {
    local link="$1"
    local target="$2"
    local force="$3"
    local current=""

    if __links_to "$link" "$target"; then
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
    local target="$repo/rclonex"
    local link="$bin_dir/rclonex"
    local config_dir

    if [[ ! -f "$target" ]]; then
        __log_error "$target not found; run install.sh from a clone of the repository"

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

    config_dir="$(__config_dir)"

    if ! mkdir -p -- "$config_dir/pairs.d"; then
        __log_error "Cannot create $config_dir/pairs.d"

        return 1
    fi

    __check_tools "$bin_dir"

    __log_success "Installed $link -> $target"
    __log_info "Next: 'rclonex add <pair>' to define a pair, then 'rclonex check'"
}

__uninstall() {
    local repo="$1"
    local bin_dir="$2"
    local force="$3"
    local target="$repo/rclonex"
    local link="$bin_dir/rclonex"
    local -a pairs=()
    local pair
    local config_dir

    if (( force )); then
        __log_warn "--force has no effect with --uninstall"
    fi

    if __links_to "$link" "$target"; then
        if ! rm -- "$link"; then
            __log_error "Cannot remove $link"

            return 1
        fi

        __log_success "Removed $link"
    elif [[ ! -e "$link" && ! -L "$link" ]]; then
        __log_info "Not installed: $link does not exist"
    else
        __log_error "$link does not point to $target; not removing it"

        return 1
    fi

    __managed_unit_pairs pairs
    config_dir="$(__config_dir)"

    if (( ${#pairs[@]} > 0 )); then
        __log_warn "These services run $target and break if $repo is deleted:"

        for pair in "${pairs[@]}"; do
            __log_info "  $target service disable $pair"
        done
    fi

    if [[ -d "$config_dir" ]]; then
        __log_info "Config is kept; to delete it: rm -r $config_dir"
    fi
}

# shellcheck disable=SC2034 # args is filled and read through namerefs
main() {
    local -A options=()
    local -a args=()
    local repo
    local bin_dir

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        __usage

        return 0
    fi

    __validate_options options args || return $?

    repo="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"

    if ! bin_dir="$(__bin_dir "${options[BIN_DIR]}")" || [[ -z "$bin_dir" ]]; then
        __log_error "Cannot resolve the bin directory"

        return 1
    fi

    if (( options[UNINSTALL] )); then
        __uninstall "$repo" "$bin_dir" "${options[FORCE]}"

        return $?
    fi

    __install "$repo" "$bin_dir" "${options[FORCE]}"
}

# Guards and main run only when executed, so tests can source this file and
# call the guards with fake values (D20).
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    __require_bash "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}" || exit 1
    __refuse_root "$EUID" || exit 1
    main "$@"
fi
