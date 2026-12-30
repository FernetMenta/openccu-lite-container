#!/usr/bin/env bash
# Helpers of build/scripts/derive-inputs.sh: everything that turns the openccu-lite version into the inputs of the build. Sourced.
# The pure helpers (lite_version_field, mk_value, go_minor_from_gomod, semver_ge, pick_hmm_release, java_parts) need no network and are
# tested by tests/test_derive_inputs.sh.
#
# Failure classes (exit codes of derive-inputs.sh), each message starts with "derive-inputs: ERROR":
#   3 network: a host could not be reached after three tries (the URL is named)
#   4 missing: an upstream tag, file or release that must exist is not there (named)
#   5 no compatible Homematic Manager release
#   6 inconsistent upstream (a value does not match another one, e.g. no piVCCU commit with the same detect_radio_module tree)
# shellcheck disable=SC2034  # E_INCONSISTENT is used by derive-inputs.sh
E_NET=3 E_MISSING=4 E_NO_HMM=5 E_INCONSISTENT=6

# die CODE MESSAGE: one error line (plus the GitHub Actions annotation), exit CODE.
die() {
    local code=$1; shift
    echo "derive-inputs: ERROR $*" >&2
    [[ -z ${GITHUB_ACTIONS:-} ]] || echo "::error title=derive-inputs::$*" >&2
    exit "$code"
}

# retry CMD...: up to three tries, two seconds apart (RETRY_SLEEP overrides the pause).
retry() {
    local n=1
    until "$@"; do
        [[ $n -lt 3 ]] || return 1
        n=$((n + 1)); sleep "${RETRY_SLEEP:-2}"
    done
}

# fetch URL: the body on stdout. A 404 (or a missing file:// path) is E_MISSING, any other failure E_NET after three tries.
# GITHUB_TOKEN is sent to api.github.com and raw.githubusercontent.com only.
fetch() {
    local url=$1 code rc tmp n=1 auth=()
    if [[ -n ${GITHUB_TOKEN:-} && $url == https://api.github.com/* ]]; then auth=(-H "Authorization: Bearer $GITHUB_TOKEN"); fi
    tmp=$(mktemp)
    while :; do
        rc=0
        code=$(curl -sSL "${auth[@]}" -o "$tmp" -w '%{http_code}' "$url" 2>"$tmp.err") || rc=$?
        if [[ $rc -eq 0 && ${code:-000} -lt 400 ]]; then cat "$tmp"; rm -f "$tmp" "$tmp.err"; return 0; fi
        if [[ $code == 404 || $rc -eq 37 ]]; then rm -f "$tmp" "$tmp.err"; echo "$url" >&2; return "$E_MISSING"; fi
        if [[ $n -ge 3 ]]; then
            echo "$url (curl exit $rc, HTTP ${code:-none}: $(tr '\n' ' ' <"$tmp.err"))" >&2
            rm -f "$tmp" "$tmp.err"; return "$E_NET"
        fi
        n=$((n + 1)); sleep "${RETRY_SLEEP:-2}"
    done
}

# fetch_or_die WHAT URL: fetch with a clear error.
fetch_or_die() {
    local what=$1 url=$2 out rc=0 err
    err=$(mktemp)
    out=$(fetch "$url" 2>"$err") || rc=$?
    if [[ $rc -ne 0 ]]; then
        local detail; detail=$(cat "$err"); rm -f "$err"
        case $rc in
            "$E_MISSING") die "$E_MISSING" "$what: not found: $detail" ;;
            *) die "$E_NET" "$what: network failure: $detail" ;;
        esac
    fi
    rm -f "$err"
    printf '%s\n' "$out"
}

# sha256_of_url WHAT URL: the sha256 of the downloaded file.
sha256_of_url() {
    local what=$1 url=$2 tmp rc=0
    tmp=$(mktemp)
    fetch "$url" >"$tmp" 2>"$tmp.err" || rc=$?
    if [[ $rc -ne 0 ]]; then
        local detail; detail=$(cat "$tmp.err"); rm -f "$tmp" "$tmp.err"
        if [[ $rc -eq $E_MISSING ]]; then die "$E_MISSING" "$what: not found: $detail"; fi
        die "$E_NET" "$what: network failure: $detail"
    fi
    sha256sum "$tmp" | cut -d' ' -f1
    rm -f "$tmp" "$tmp.err"
}

# git_tag_commit REPO TAG: the commit of the tag (peeled when the tag is annotated). E_NET when the repository cannot be listed,
# E_MISSING when it has no such tag.
git_tag_commit() {
    local repo=$1 tag=$2 out line
    out=$(retry git ls-remote "$repo" "refs/tags/$tag" "refs/tags/$tag^{}" 2>/dev/null) || { echo "$repo" >&2; return "$E_NET"; }
    line=$(awk -v r="refs/tags/$tag^{}" '$2 == r { print $1 }' <<<"$out")
    [[ -n $line ]] || line=$(awk -v r="refs/tags/$tag" '$2 == r { print $1 }' <<<"$out")
    [[ -n $line ]] || { echo "tag $tag in $repo" >&2; return "$E_MISSING"; }
    printf '%s\n' "$line"
}

# lite_version_field FILE KEY: the value of KEY= in LITE-VERSION.
lite_version_field() { sed -n "s/^$2=//p" "$1" | head -n 1; }

# mk_value FILE VAR: the value of "VAR = value" in a Buildroot .mk file (first assignment, trimmed).
mk_value() { sed -n "s/^$2[[:space:]]*[:?]*=[[:space:]]*//p" "$1" | head -n 1 | sed 's/[[:space:]]*$//'; }

# go_minor_from_gomod FILE: "go 1.26.0" -> 1.26
go_minor_from_gomod() { sed -n 's/^go[[:space:]]\{1,\}\([0-9]\{1,\}\.[0-9]\{1,\}\).*/\1/p' "$1" | head -n 1; }

# java_parts "21.54.201-ca-jre21.0.13.1" -> "21.54.201 21.0.13.1" (Zulu build, Java version)
java_parts() {
    if [[ $1 =~ ^([0-9.]+)-ca-jre([0-9.]+)$ ]]; then printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; else return 1; fi
}

# semver_ge A B: succeeds when version A >= version B (semver 2.0 precedence, a short version is zero-filled, "1.1" is "1.1.0").
# A value that is not a version on either side counts as compatible (succeeds): nothing to compare, no restriction.
semver_ge() {
    local a=$1 b=$2 re='^v?([0-9]+)(\.([0-9]+))?(\.([0-9]+))?(-([0-9A-Za-z.-]+))?(\+[0-9A-Za-z.-]+)?$'
    local am an ap bm bn bp apre bpre
    [[ $a =~ $re ]] || return 0
    am=${BASH_REMATCH[1]} an=${BASH_REMATCH[3]:-0} ap=${BASH_REMATCH[5]:-0} apre=${BASH_REMATCH[7]:-}
    [[ $b =~ $re ]] || return 0
    bm=${BASH_REMATCH[1]} bn=${BASH_REMATCH[3]:-0} bp=${BASH_REMATCH[5]:-0} bpre=${BASH_REMATCH[7]:-}
    local x y i
    for i in 0 1 2; do
        case $i in 0) x=$am y=$bm ;; 1) x=$an y=$bn ;; 2) x=$ap y=$bp ;; esac
        if ((10#$x > 10#$y)); then return 0; fi
        if ((10#$x < 10#$y)); then return 1; fi
    done
    # equal core: a version without a prerelease part is higher than one with
    if [[ -z $apre && -z $bpre ]]; then return 0; fi
    if [[ -z $apre ]]; then return 0; fi
    if [[ -z $bpre ]]; then return 1; fi
    local -a ai bi; IFS=. read -ra ai <<<"$apre"; IFS=. read -ra bi <<<"$bpre"
    local n=${#ai[@]}; [[ ${#bi[@]} -gt $n ]] && n=${#bi[@]}
    for ((i = 0; i < n; i++)); do
        if [[ $i -ge ${#ai[@]} ]]; then return 1; fi
        if [[ $i -ge ${#bi[@]} ]]; then return 0; fi
        x=${ai[i]} y=${bi[i]}
        if [[ $x =~ ^[0-9]+$ && $y =~ ^[0-9]+$ ]]; then
            if ((10#$x > 10#$y)); then return 0; fi
            if ((10#$x < 10#$y)); then return 1; fi
        elif [[ $x =~ ^[0-9]+$ ]]; then return 1
        elif [[ $y =~ ^[0-9]+$ ]]; then return 0
        elif [[ $x > $y ]]; then return 0
        elif [[ $x < $y ]]; then return 1
        fi
    done
    return 0
}

# pick_hmm_release LITE_VERSION: stdin has one release per line, newest first: "<tag> <requires.lite or ->". Prints the tag of the
# first release whose requires.lite is absent ("-") or not newer than LITE_VERSION. Exit E_NO_HMM when every release requires a newer
# openccu-lite, E_MISSING when there is no release at all.
pick_hmm_release() {
    local lite=$1 tag req any=0
    while read -r tag req; do
        [[ -n $tag ]] || continue
        any=1
        if [[ -z $req || $req == - ]] || semver_ge "$lite" "$req"; then printf '%s\n' "$tag"; return 0; fi
    done
    [[ $any -eq 1 ]] || return "$E_MISSING"
    return "$E_NO_HMM"
}

# map_drm_commit REPO TREE: the newest commit of REPO (a local clone) that changed detect_radio_module/ and has the tree TREE there.
# Prints nothing and fails when there is none.
map_drm_commit() {
    local repo=$1 tree=$2 c
    while read -r c; do
        [[ -n $c ]] || continue
        if [[ $(git -C "$repo" rev-parse "$c:detect_radio_module" 2>/dev/null) == "$tree" ]]; then printf '%s\n' "$c"; return 0; fi
    done < <(git -C "$repo" rev-list HEAD -- detect_radio_module)
    return 1
}

# azul_sha256 NAME ARCH: the sha256 of the Zulu package NAME, from Azul's metadata API (the list has no checksum, the package does).
azul_sha256() {
    local name=$1 arch=$2 list uuid sum
    list=$(fetch_or_die "Azul package list" "${AZUL_API:-https://api.azul.com/metadata/v1}/zulu/packages/?os=linux&arch=${arch}&archive_type=tar.gz&java_package_type=jre&release_status=ga&availability_types=CA&page_size=1000") || exit $?
    uuid=$(jq -r --arg n "$name" '[.[] | select(.name == $n)][0].package_uuid // empty' <<<"$list")
    [[ -n $uuid ]] || die "$E_MISSING" "Azul has no package $name"
    sum=$(fetch_or_die "Azul package $name" "${AZUL_API:-https://api.azul.com/metadata/v1}/zulu/packages/$uuid" | jq -r '.sha256_hash // empty')
    [[ $sum =~ ^[0-9a-f]{64}$ ]] || die "$E_MISSING" "Azul gives no sha256 for $name"
    printf '%s\n' "$sum"
}

# github_stable_tags REPO: the tags of the stable (no draft, no prerelease) releases, newest first.
github_stable_tags() {
    local repo=$1 json
    json=$(fetch_or_die "GitHub releases of $repo" "${GITHUB_API:-https://api.github.com}/repos/$repo/releases?per_page=30") || exit $?
    jq -r '.[] | select((.draft | not) and (.prerelease | not)) | .tag_name' <<<"$json"
}

# sha256_from_sumfile WHAT URL: the first field of a "<sha256>  <name>" file.
sha256_from_sumfile() {
    local what=$1 url=$2 line
    line=$(fetch_or_die "$what" "$url") || exit $?
    line=${line%% *}
    [[ $line =~ ^[0-9a-f]{64}$ ]] || die "$E_MISSING" "$what: $url holds no sha256"
    printf '%s\n' "$line"
}
