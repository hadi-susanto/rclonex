#!/usr/bin/env bash

if [[ -n "${__RCLONEX_TABLE_LOADED:-}" ]]; then
    return 0
fi

readonly __RCLONEX_TABLE_LOADED=1

# shellcheck source=lib/color.sh
source "$RCLONEX_LIB/color.sh"

##
# table_render <row>...
#
# Prints rows as an aligned table on stdout. Fields are tab-separated; the
# first row is the header, printed bold when stdout gets colors. Columns are
# separated by two spaces and the last column is not padded.
#
# Parameters:
#   row    One tab-separated row; the first one is the header.
#
# Output:
#   Prints the table.
#
table_render() {
    local -a rows=("$@")
    local -a widths=()
    local -a fields=()
    local row
    local index
    local line
    local bold
    local reset

    for row in "${rows[@]}"; do
        IFS=$'\t' read -r -a fields <<< "$row"

        for index in "${!fields[@]}"; do
            if (( ${#fields[$index]} > ${widths[$index]:-0} )); then
                widths[index]=${#fields[$index]}
            fi
        done
    done

    bold="$(color_code 1 bold)"
    reset="$(color_code 1 reset)"

    for index in "${!rows[@]}"; do
        IFS=$'\t' read -r -a fields <<< "${rows[$index]}"
        line=""

        for row in "${!fields[@]}"; do
            if (( row == ${#fields[@]} - 1 )); then
                line+="${fields[$row]}"
            else
                line+="$(printf '%-*s  ' "${widths[$row]}" "${fields[$row]}")"
            fi
        done

        if (( index == 0 )); then
            printf '%s%s%s\n' "$bold" "$line" "$reset"
        else
            printf '%s\n' "$line"
        fi
    done
}
