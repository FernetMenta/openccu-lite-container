#!/usr/bin/env bash
# Select the patches of one patch directory for one openccu-lite version. Pure (no network), tested by tests/test_select_patches.sh.
# Usage: select-patches.sh PATCH_DIR VERSION   (prints the patch files to apply, one path per line, in order of their number)
# Layout: PATCH_DIR/NNNN-*.patch applies to every version; PATCH_DIR/<major>.<minor>.x/NNNN-*.patch only to that series
# (3.0.3 and 3.0.4 -> 3.0.x; 3.1.0-rc.0 and 3.1.0 -> 3.1.x). A number is in one place only, and the merged numbers run from 0001
# without a gap up to the highest number found in the parent or in any series folder, so a new series without its series-specific
# patch stops the build instead of building without it.
set -euo pipefail
# series_of VERSION -> prints <major>.<minor>.x (a prerelease or build suffix is ignored)
series_of() {
    local v=$1
    [[ $v =~ ^([0-9]+)\.([0-9]+)\.[0-9]+([-+].*)?$ ]] || { echo "select-patches: '$v' is not a version like 3.0.3 or 3.1.0-rc.0" >&2; return 2; }
    echo "${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.x"
}
# select_patches DIR VERSION
select_patches() {
    local dir=$1 version=$2 series f n
    series=$(series_of "$version") || return 2
    [[ -d $dir ]] || { echo "select-patches: no patch directory $dir" >&2; return 2; }
    local -A where=()
    local -a nums=()
    for f in "$dir"/*.patch "$dir/$series"/*.patch; do
        [[ -e $f ]] || continue
        n=${f##*/}
        [[ $n =~ ^([0-9]{4})-.+\.patch$ ]] || { echo "select-patches: $f does not start with a four digit number and a dash" >&2; return 1; }
        n=${BASH_REMATCH[1]}
        if [[ -n ${where[$n]:-} ]]; then
            echo "select-patches: patch number $n exists twice for series $series: ${where[$n]} and $f" >&2
            return 1
        fi
        where[$n]=$f
        nums+=("$n")
    done
    local max=0 i=1 want
    for f in "$dir"/*/*.patch; do # the highest number of every series: what this series must have as well
        [[ -e $f ]] || continue
        n=${f##*/}; n=${n%%-*}
        if [[ $n =~ ^[0-9]{4}$ ]] && ((10#$n > max)); then max=$((10#$n)); fi
    done
    if [[ ${#nums[@]} -gt 0 ]]; then
        mapfile -t nums < <(printf '%s\n' "${nums[@]}" | sort)
        if ((10#${nums[-1]} > max)); then max=$((10#${nums[-1]})); fi
    fi
    for ((i = 1; i <= max; i++)); do
        printf -v want '%04d' "$i"
        if [[ -z ${where[$want]:-} ]]; then
            echo "select-patches: patch number $want is missing for series $series in $dir (put it in $dir or in $dir/$series)" >&2
            return 1
        fi
    done
    for n in "${nums[@]}"; do echo "${where[$n]}"; done
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    [[ $# -eq 2 ]] || { echo "usage: select-patches.sh PATCH_DIR VERSION" >&2; exit 2; }
    select_patches "$1" "$2"
fi
