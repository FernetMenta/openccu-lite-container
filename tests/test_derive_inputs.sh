#!/usr/bin/env bash
# Unit test for build/scripts/derive-inputs.sh and build/lib/derive.sh: the pure helpers on small fixtures (tests/data/derive/, taken
# from openccu-lite v3.0.2), and full runs of derive-inputs.sh against local git repositories and a local HTTP server through the
# environment overrides (no internet, no engine). Needs git, jq, curl and python3. Run: tests/test_derive_inputs.sh
set -u
# On a runner this points at the real job summary; only the test below that sets its own file may write a summary.
unset GITHUB_STEP_SUMMARY
here=$(cd "$(dirname "$0")" && pwd)
root=$here/..
script=$root/build/scripts/derive-inputs.sh
data=$here/data/derive
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
check() { # name, expected, actual
    if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: want '$2' got '$3'"; fi
}
for t in git jq curl python3; do command -v "$t" >/dev/null || { echo "$t is needed for this test" >&2; exit 1; }; done
tmp=$(mktemp -d)
server_pid=
# shellcheck disable=SC2329  # runs from the trap
cleanup() { [[ -z $server_pid ]] || kill "$server_pid" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT
export RETRY_SLEEP=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@invalid

# --- the helpers ----------------------------------------------------------------------------------------------------------------
# shellcheck source=../build/lib/derive.sh
source "$root/build/lib/derive.sh"
set +e +o pipefail
check "lite_version_field VERSION" 3.0.2 "$(lite_version_field "$data/LITE-VERSION" VERSION)"
check "lite_version_field BASE" 3.89.16 "$(lite_version_field "$data/LITE-VERSION" BASE)"
check "lite_version_field of a missing key" "" "$(lite_version_field "$data/LITE-VERSION" NOPE)"
check "mk_value commit" 4f0a0cd4e773888adf77abb9df01ad04ee2f3b92 "$(mk_value "$data/occulited.mk" OCCULITED_VERSION)"
check "mk_value site" https://git.openccu-lite.de/openccu-lite/occulited.git "$(mk_value "$data/occulited.mk" OCCULITED_SITE)"
check "mk_value azul" 21.54.201-ca-jre21.0.13.1 "$(mk_value "$data/java-azul.mk" JAVA_AZUL_VERSION)"
check "mk_value fork tag" v3.0.2 "$(mk_value "$data/detect_radio_module.mk" DETECT_RADIO_MODULE_VERSION)"
check "mk_value compat version (:= and ?= forms)" 3.89.16 "$(mk_value "$data/openccu-base.mk" OPENCCU_BASE_COMPAT_VERSION)"
check "go_minor_from_gomod" 1.26 "$(go_minor_from_gomod "$data/go.mod")"
check "java_parts" "21.54.201 21.0.13.1" "$(java_parts 21.54.201-ca-jre21.0.13.1)"
java_parts "21.54.201-ca-crac-jre21.0.13.1" >/dev/null 2>&1; check "java_parts refuses another shape" 1 $?
# semver_ge A B succeeds when A >= B
ge() { if semver_ge "$1" "$2"; then echo yes; else echo no; fi; }
check "1.1.0-dev.6 < 1.1.0-rc.1" no "$(ge 1.1.0-dev.6 1.1.0-rc.1)"
check "1.1.0-rc.1 >= 1.1.0-dev.6" yes "$(ge 1.1.0-rc.1 1.1.0-dev.6)"
check "1.1.0-rc.1 < 1.1.0" no "$(ge 1.1.0-rc.1 1.1.0)"
check "1.1.0 >= 1.1.0-rc.1" yes "$(ge 1.1.0 1.1.0-rc.1)"
check "1.1 equals 1.1.0 (>=)" yes "$(ge 1.1 1.1.0)"
check "1.1.0 equals 1.1 (>=)" yes "$(ge 1.1.0 1.1)"
check "1 equals 1.0.0" yes "$(ge 1 1.0.0)"
check "3.0.2 >= 3.0.10 is no (numeric)" no "$(ge 3.0.2 3.0.10)"
check "3.0.10 >= 3.0.2" yes "$(ge 3.0.10 3.0.2)"
check "3.1.0 >= 3.0.99" yes "$(ge 3.1.0 3.0.99)"
check "2.9.9 >= 3.0.0 is no" no "$(ge 2.9.9 3.0.0)"
check "a v prefix is ignored" yes "$(ge v3.0.2 3.0.2)"
check "build metadata is ignored" yes "$(ge 3.0.2+b5 3.0.2)"
check "alpha.2 < alpha.10 (numeric identifiers)" no "$(ge 1.0.0-alpha.2 1.0.0-alpha.10)"
check "alpha < alpha.1 (a longer prerelease is higher)" no "$(ge 1.0.0-alpha 1.0.0-alpha.1)"
check "alpha.1 < alpha.beta (numeric < alphanumeric)" no "$(ge 1.0.0-alpha.1 1.0.0-alpha.beta)"
check "beta >= alpha (alphanumeric order)" yes "$(ge 1.0.0-beta 1.0.0-alpha)"
check "junk on the right counts as compatible" yes "$(ge 3.0.2 banana)"
check "junk on the left counts as compatible" yes "$(ge banana 3.0.2)"
check "an empty requirement counts as compatible" yes "$(ge 3.0.2 "")"
# pick_hmm_release LITE: "tag requires" lines, newest first
pick() { local lite=$1; shift; printf '%s\n' "$@" | pick_hmm_release "$lite" 2>/dev/null; echo "rc=$?"; }
check "newest compatible wins" "v4.0.1
rc=0" "$(pick 3.0.2 "v5.0.0 3.1.0" "v4.0.1 3.0.0" "v4.0.0 -")"
check "nothing declared gives the newest" "v5.0.0
rc=0" "$(pick 3.0.2 "v5.0.0 -" "v4.0.1 -")"
check "a requirement equal to the version is compatible" "v5.0.0
rc=0" "$(pick 3.0.2 "v5.0.0 3.0.2" "v4.0.1 -")"
check "a short requirement is zero filled" "v5.0.0
rc=0" "$(pick 3.0.2 "v5.0.0 3.0")"
check "a prerelease of the requirement is older than the release" "v5.0.0
rc=0" "$(pick 3.0.2 "v5.0.0 3.0.2-rc.1")"
check "a prerelease lite version is older than the release it requires" "v4.0.1
rc=0" "$(pick 3.1.0-beta.1 "v5.0.0 3.1.0" "v4.0.1 3.0.0")"
check "an unparseable requirement is no restriction" "v5.0.0
rc=0" "$(pick 3.0.2 "v5.0.0 soon")"
check "all too new exits 5" "rc=5" "$(pick 3.0.2 "v5.0.0 3.1.0" "v4.0.0 3.0.5")"
check "no release at all exits 4" "rc=4" "$(pick 3.0.2)"

# map_drm_commit REPO TREE on a small repository
r=$tmp/pi; git init -q -b main "$r"
mkdir -p "$r/detect_radio_module"; echo a >"$r/detect_radio_module/a.cpp"; echo x >"$r/other"; git -C "$r" add -A; git -C "$r" commit -qm c1
c1=$(git -C "$r" rev-parse HEAD); tree=$(git -C "$r" rev-parse HEAD:detect_radio_module)
echo y >"$r/other"; git -C "$r" commit -qam c2
echo b >>"$r/detect_radio_module/a.cpp"; git -C "$r" commit -qam c3
check "map_drm_commit finds the older commit with an equal tree" "$c1" "$(map_drm_commit "$r" "$tree")"
map_drm_commit "$r" 0000000000000000000000000000000000000000 >/dev/null; check "map_drm_commit fails without an equal tree" 1 $?
echo a >"$r/detect_radio_module/a.cpp"; git -C "$r" commit -qam c4
check "map_drm_commit takes the newest of several commits with that tree" "$(git -C "$r" rev-parse HEAD)" "$(map_drm_commit "$r" "$tree")"

# --- a fixture world for the full runs ------------------------------------------------------------------------------------------
V=9.9.9 BASE=1.2.3
web=$tmp/web; mkdir -p "$web"
mkrepo() { git init -q -b main "$1"; git -C "$1" config uploadpack.allowAnySHA1InWant true; }
commit_all() { git -C "$1" add -A; git -C "$1" commit -qm "$2"; }
# occulited: go.mod
mkrepo "$tmp/occulited"; printf 'module x\n\ngo 1.26.0\n' >"$tmp/occulited/go.mod"; commit_all "$tmp/occulited" init
occ_commit=$(git -C "$tmp/occulited" rev-parse HEAD)
# OpenCCU-Base: a tag, no jars in git (the jars are fetched by URL at the commit)
mkrepo "$tmp/base"; echo base >"$tmp/base/README"; commit_all "$tmp/base" init; git -C "$tmp/base" tag "$BASE"
base_commit=$(git -C "$tmp/base" rev-parse HEAD)
for j in opt/HMServer/HMIPServer.jar opt/HMServer/HMServer.jar opt/HMServer/coupling/ESHBridge.jar opt/HmIP/hmip-copro-update.jar; do
    mkdir -p "$web/eq3raw/$base_commit/$(dirname "$j")"; echo "jar $j" >"$web/eq3raw/$base_commit/$j"
done
jarsum() { sha256sum "$web/eq3raw/$base_commit/$1" | cut -d' ' -f1; }
# the detect_radio_module fork (tag v9.9.9) and the upstream piVCCU: the upstream has the tree of the fork in an older commit
mkrepo "$tmp/fork"; mkdir -p "$tmp/fork/detect_radio_module"; echo drm >"$tmp/fork/detect_radio_module/main.cpp"; echo fork >"$tmp/fork/fork-only"
commit_all "$tmp/fork" init; git -C "$tmp/fork" tag "v$V"
fork_tree=$(git -C "$tmp/fork" rev-parse HEAD:detect_radio_module)
mkrepo "$tmp/pivccu"; mkdir -p "$tmp/pivccu/detect_radio_module"; echo old >"$tmp/pivccu/detect_radio_module/main.cpp"; commit_all "$tmp/pivccu" old
echo drm >"$tmp/pivccu/detect_radio_module/main.cpp"; commit_all "$tmp/pivccu" same-tree-as-fork
piv_commit=$(git -C "$tmp/pivccu" rev-parse HEAD)
echo unrelated >"$tmp/pivccu/README"; commit_all "$tmp/pivccu" later-unrelated
# openccu-lite at v9.9.9
L=$tmp/lite; mkrepo "$L"
mkdir -p "$L/buildroot-external/package"/{openccu-base,occulited,java-azul,detect_radio_module}
printf 'VERSION=%s\nBASE=%s\n' "$V" "$BASE" >"$L/LITE-VERSION"
printf 'OPENCCU_BASE_COMPAT_VERSION = %s\n' "$BASE" >"$L/buildroot-external/package/openccu-base/openccu-base.mk"
printf 'OCCULITED_VERSION = %s\nOCCULITED_SITE = file://%s\nOCCULITED_SITE_METHOD = git\n' "$occ_commit" "$tmp/occulited" >"$L/buildroot-external/package/occulited/occulited.mk"
printf 'JAVA_AZUL_VERSION = 21.54.201-ca-jre21.0.13.1\n' >"$L/buildroot-external/package/java-azul/java-azul.mk"
printf 'DETECT_RADIO_MODULE_VERSION = v%s\nDETECT_RADIO_MODULE_SITE = file://%s\n' "$V" "$tmp/fork" >"$L/buildroot-external/package/detect_radio_module/detect_radio_module.mk"
commit_all "$L" release; git -C "$L" tag -a "v$V" -m "release $V"
lite_commit=$(git -C "$L" rev-parse HEAD)
# web: Azul, Docker Hub, GitHub API (Manager and s6-overlay), Manager manifests and checksums
az=$web/azul/zulu/packages; mkdir -p "$az"
printf '%s\n' '[{"name":"zulu21.54.201-ca-jre21.0.13.1-linux_musl_x64.tar.gz","package_uuid":"u-musl"},{"name":"zulu21.54.201-ca-jre21.0.13.1-linux_x64.tar.gz","package_uuid":"u-x64"},{"name":"zulu21.54.201-ca-jre21.0.13.1-linux_aarch64.tar.gz","package_uuid":"u-a64"}]' >"$az/index.html"
x64=$(printf 'x64' | sha256sum | cut -d' ' -f1); a64=$(printf 'a64' | sha256sum | cut -d' ' -f1)
printf '{"sha256_hash":"%s"}' "$x64" >"$az/u-x64"; printf '{"sha256_hash":"%s"}' "$a64" >"$az/u-a64"; printf '{"sha256_hash":"deadbeef"}' >"$az/u-musl"
mkdir -p "$web/hub/repositories/library/golang/tags"; echo '{}' >"$web/hub/repositories/library/golang/tags/1.26-trixie"
mkdir -p "$web/gh/repos/hm/hmm" "$web/gh/repos/s6/s6/releases"
printf '%s\n' '[{"tag_name":"v5.0.0-beta.2","draft":false,"prerelease":true},{"tag_name":"v5.0.0","draft":false,"prerelease":false},{"tag_name":"v4.0.1","draft":false,"prerelease":false},{"tag_name":"v4.0.0","draft":false,"prerelease":false}]' >"$web/gh/repos/hm/hmm/releases"
printf '{"tag_name":"v3.2.3.2"}' >"$web/gh/repos/s6/s6/releases/latest"
manifest() { mkdir -p "$web/hmmraw/$1/apps/ccu-addon/files"; printf '%s\n' "$2" >"$web/hmmraw/$1/apps/ccu-addon/files/openccu-lite.json"; }
manifest v5.0.0-beta.2 '{"requires":{"lite":"1.0.0"}}'
manifest v5.0.0 '{"requires":{"architectures":["x86_64"],"lite":"10.0.0"}}'
manifest v4.0.1 '{"requires":{"architectures":["x86_64"]}}'
# v4.0.0 has no manifest at all (404): no restriction
hsum() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
for t in v5.0.0:5.0.0 v4.0.1:4.0.1 v4.0.0:4.0.0; do
    mkdir -p "$web/hmmdl/${t%%:*}"
    for a in x86_64 aarch64; do printf '%s  hmm-ccu-%s-%s.tar.gz\n' "$(hsum "$t$a")" "$a" "${t##*:}" >"$web/hmmdl/${t%%:*}/hmm-ccu-$a-${t##*:}.tar.gz.sha256"; done
done
mkdir -p "$web/s6dl/v3.2.3.2"
for a in noarch x86_64 aarch64; do printf '%s  s6-overlay-%s.tar.xz\n' "$(hsum "s6$a")" "$a" >"$web/s6dl/v3.2.3.2/s6-overlay-$a.tar.xz.sha256"; done
( cd "$web" && exec python3 -u -m http.server 0 --bind 127.0.0.1 ) >"$tmp/http.log" 2>&1 &
server_pid=$!
port=
for _ in $(seq 1 50); do
    port=$(sed -n 's/.*port \([0-9]\{1,\}\).*/\1/p' "$tmp/http.log" | head -n 1)
    [[ -z $port ]] || break
    sleep 0.1
done
[[ -n $port ]] || { echo "the test HTTP server did not start: $(cat "$tmp/http.log")" >&2; exit 1; }
H=http://127.0.0.1:$port
world() { # the environment of a run
    cat <<EOF
LITE_REPO=file://$L
EQ3_BASE_REPO=file://$tmp/base
EQ3_RAW_BASE=$H/eq3raw
PIVCCU_REPO=file://$tmp/pivccu
HMM_REPO=hm/hmm
HMM_RAW_BASE=$H/hmmraw
HMM_DOWNLOAD_BASE=$H/hmmdl
S6_REPO=s6/s6
S6_DOWNLOAD_BASE=$H/s6dl
GITHUB_API=$H/gh
AZUL_API=$H/azul
AZUL_BASE_URL=https://cdn.example/zulu/bin
DOCKERHUB_API=$H/hub
EOF
}
derive() { # VERSION [extra VAR=value...] -> $tmp/out.env, $tmp/err, rc
    local v=$1; shift
    # shellcheck disable=SC2046  # one KEY=VALUE word per line
    env $(world) "$@" "$script" "$v" "$tmp/out.env" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
}
val() { sed -n "s/^$1=//p" "$tmp/out.env"; }

rm -f "$tmp/out.env"; derive "$V"
check "a full run exits 0" 0 $rc
[[ $rc -eq 0 ]] || cat "$tmp/err"
check "OPENCCU_LITE_VERSION" "$V" "$(val OPENCCU_LITE_VERSION)"
check "LITE_COMMIT is the commit of the annotated tag (peeled)" "$lite_commit" "$(val LITE_COMMIT)"
check "EQ3_BASE_VERSION from LITE-VERSION" "$BASE" "$(val EQ3_BASE_VERSION)"
check "EQ3_BASE_COMMIT from the upstream tag" "$base_commit" "$(val EQ3_BASE_COMMIT)"
check "EQ3_JAR_SHA256_HMIPSERVER" "$(jarsum opt/HMServer/HMIPServer.jar)" "$(val EQ3_JAR_SHA256_HMIPSERVER)"
check "EQ3_JAR_SHA256_HMSERVER" "$(jarsum opt/HMServer/HMServer.jar)" "$(val EQ3_JAR_SHA256_HMSERVER)"
check "EQ3_JAR_SHA256_ESHBRIDGE" "$(jarsum opt/HMServer/coupling/ESHBridge.jar)" "$(val EQ3_JAR_SHA256_ESHBRIDGE)"
check "EQ3_JAR_SHA256_HMIP_COPRO_UPDATE" "$(jarsum opt/HmIP/hmip-copro-update.jar)" "$(val EQ3_JAR_SHA256_HMIP_COPRO_UPDATE)"
check "OCCULITED_COMMIT from occulited.mk" "$occ_commit" "$(val OCCULITED_COMMIT)"
check "OCCULITED_REPO from occulited.mk" "file://$tmp/occulited" "$(val OCCULITED_REPO)"
check "OCCULITED_VERSION is the openccu-lite version" "$V" "$(val OCCULITED_VERSION)"
check "OCCULITED_GO_IMAGE from go.mod" docker.io/library/golang:1.26-trixie "$(val OCCULITED_GO_IMAGE)"
check "JAVA_ZULU_BUILD" 21.54.201 "$(val JAVA_ZULU_BUILD)"
check "JAVA_VERSION" 21.0.13.1 "$(val JAVA_VERSION)"
check "JAVA_SHA256_X86_64 (not the musl package)" "$x64" "$(val JAVA_SHA256_X86_64)"
check "JAVA_SHA256_AARCH64" "$a64" "$(val JAVA_SHA256_AARCH64)"
check "PIVCCU_DRM_TREE is the tree of the fork tag" "$fork_tree" "$(val PIVCCU_DRM_TREE)"
check "PIVCCU_COMMIT is the upstream commit with that tree, not the fork and not the later commit" "$piv_commit" "$(val PIVCCU_COMMIT)"
check "DRM_FORK_TAG" "v$V" "$(val DRM_FORK_TAG)"
check "HMM_VERSION skips the prerelease and the release that needs a newer openccu-lite" 4.0.1 "$(val HMM_VERSION)"
check "HMM_SHA256_X86_64" "$(hsum "v4.0.1:4.0.1x86_64")" "$(val HMM_SHA256_X86_64)"
check "HMM_SHA256_AARCH64" "$(hsum "v4.0.1:4.0.1aarch64")" "$(val HMM_SHA256_AARCH64)"
check "S6_OVERLAY_VERSION from the latest release" 3.2.3.2 "$(val S6_OVERLAY_VERSION)"
check "S6_OVERLAY_SHA256_NOARCH" "$(hsum s6noarch)" "$(val S6_OVERLAY_SHA256_NOARCH)"
check "S6_OVERLAY_SHA256_AARCH64" "$(hsum s6aarch64)" "$(val S6_OVERLAY_SHA256_AARCH64)"
check "JAVA_BASE_URL" https://cdn.example/zulu/bin "$(val JAVA_BASE_URL)"
if grep -q '| Homematic Manager | 4.0.1 | newest release with requires.lite <= 9.9.9' "$tmp/err" && grep -q "| openccu-lite | $V | $lite_commit |" "$tmp/err"; then ok "the table of resolved versions is printed"; else bad "table"; cat "$tmp/err"; fi
# every key of the output has a value, and the same run twice gives the same file
if grep -qE '^[A-Z0-9_]+=$' "$tmp/out.env"; then bad "an empty value in the output: $(grep -E '^[A-Z0-9_]+=$' "$tmp/out.env")"; else ok "no empty value in the output"; fi
cp "$tmp/out.env" "$tmp/first.env"; derive "$V"
if cmp -s "$tmp/first.env" "$tmp/out.env"; then ok "the same input gives the same output"; else bad "output differs between two runs"; fi
# GITHUB_STEP_SUMMARY gets the table
GITHUB_STEP_SUMMARY=$tmp/summary derive "$V" GITHUB_STEP_SUMMARY="$tmp/summary"
if grep -q "### Inputs derived from openccu-lite $V" "$tmp/summary"; then ok "the table goes to GITHUB_STEP_SUMMARY"; else bad "step summary"; fi
# no requirement declared anywhere: the newest stable release
manifest v5.0.0 '{"requires":{"architectures":["x86_64"]}}'
derive "$V"; check "no requirement declared: the newest stable release" 5.0.0 "$(val HMM_VERSION)"
manifest v5.0.0 '{"requires":{"lite":"10.0.0"}}'

# --- failures -------------------------------------------------------------------------------------------------------------------
rm -f "$tmp/out.env"; derive 9.9.8
if [[ $rc -eq 4 && ! -e $tmp/out.env ]] && grep -q 'derive-inputs: ERROR openccu-lite tag v9.9.8: not found: tag v9.9.8 in file://' "$tmp/err"; then ok "a missing openccu-lite tag exits 4, names the tag, writes nothing"; else bad "missing tag: rc $rc: $(cat "$tmp/err")"; fi
derive "$V" LITE_REPO=file:///nonexistent/openccu-lite.git
if [[ $rc -eq 3 ]] && grep -q 'network failure: file:///nonexistent/openccu-lite.git' "$tmp/err"; then ok "an unreachable repository exits 3 and names it"; else bad "unreachable: rc $rc: $(cat "$tmp/err")"; fi
derive "$V" EQ3_RAW_BASE=http://127.0.0.1:9/none
if [[ $rc -eq 3 ]] && grep -q 'network failure' "$tmp/err"; then ok "an unreachable download host exits 3"; else bad "unreachable host: rc $rc: $(cat "$tmp/err")"; fi
derive "$V" EQ3_RAW_BASE="$H/missing"
if [[ $rc -eq 4 ]] && grep -q 'OpenCCU-Base 1.2.3: opt/HMServer/HMIPServer.jar: not found' "$tmp/err"; then ok "a missing jar exits 4 and names the file"; else bad "missing jar: rc $rc: $(cat "$tmp/err")"; fi
derive "$V" EQ3_BASE_REPO="file://$tmp/occulited"
if [[ $rc -eq 4 ]] && grep -q 'OpenCCU-Base tag 1.2.3: not found' "$tmp/err"; then ok "a missing OpenCCU-Base tag exits 4"; else bad "missing base tag: rc $rc: $(cat "$tmp/err")"; fi
mkrepo "$tmp/pivccu-other"; mkdir -p "$tmp/pivccu-other/detect_radio_module"; echo different >"$tmp/pivccu-other/detect_radio_module/main.cpp"; commit_all "$tmp/pivccu-other" other
derive "$V" PIVCCU_REPO="file://$tmp/pivccu-other"
if [[ $rc -eq 6 ]] && grep -q "no commit of file://$tmp/pivccu-other has detect_radio_module/ with tree $fork_tree" "$tmp/err"; then ok "no piVCCU commit with an equal tree exits 6 (no fallback to the fork)"; else bad "no equal tree: rc $rc: $(cat "$tmp/err")"; fi
rm "$web/hub/repositories/library/golang/tags/1.26-trixie"
derive "$V"
if [[ $rc -eq 4 ]] && grep -q 'no image golang:1.26-trixie' "$tmp/err"; then ok "a Go image tag that does not exist exits 4"; else bad "go image: rc $rc: $(cat "$tmp/err")"; fi
echo '{}' >"$web/hub/repositories/library/golang/tags/1.26-trixie"
derive "$V" AZUL_API="$H/azul-none"
if [[ $rc -eq 4 ]] && grep -q 'Azul package list' "$tmp/err"; then ok "an Azul list that cannot be read exits 4"; else bad "azul: rc $rc: $(cat "$tmp/err")"; fi
manifest v4.0.1 '{"requires":{"lite":"11.0.0"}}'
manifest v4.0.0 '{"requires":{"lite":"11.0.0"}}'
derive "$V"
if [[ $rc -eq 5 ]] && grep -q 'no Homematic Manager release is compatible with openccu-lite 9.9.9' "$tmp/err"; then ok "no compatible Homematic Manager exits 5"; else bad "no hmm: rc $rc: $(cat "$tmp/err")"; fi
# an inconsistent LITE-VERSION (a tag whose file says another version) exits 6
git -C "$L" tag -d "v$V" >/dev/null; printf 'VERSION=9.9.7\nBASE=%s\n' "$BASE" >"$L/LITE-VERSION"; commit_all "$L" wrong; git -C "$L" tag "v$V"
derive "$V"
if [[ $rc -eq 6 ]] && grep -q 'LITE-VERSION of tag v9.9.9 says VERSION=9.9.7' "$tmp/err"; then ok "a LITE-VERSION that disagrees with the tag exits 6"; else bad "inconsistent lite: rc $rc: $(cat "$tmp/err")"; fi
if GITHUB_ACTIONS=true derive "$V" GITHUB_ACTIONS=true && grep -q '^::error title=derive-inputs::' "$tmp/err"; then ok "the error is also an Actions annotation"; else bad "annotation: $(cat "$tmp/err")"; fi
# check-lite-tag.sh (release-promote.yml): the tag of the fixture repository is not there any more after the moves above, but v9.9.9 is
chk=$root/build/scripts/check-lite-tag.sh
out=$(LITE_REPO=file://$L "$chk" "$V" 2>/dev/null); rc=$?
check "check-lite-tag finds the tag and prints its commit" "0 $(git -C "$L" rev-parse HEAD)" "$rc $out"
LITE_REPO=file://$L "$chk" 9.9.8 >/dev/null 2>"$tmp/err"; rc=$?
if [[ $rc -eq 4 ]] && grep -q 'openccu-lite has no version 9.9.8' "$tmp/err"; then ok "check-lite-tag: a missing version exits 4 and names it"; else bad "check-lite-tag missing: rc $rc: $(cat "$tmp/err")"; fi
LITE_REPO=file:///nonexistent "$chk" "$V" >/dev/null 2>&1; check "check-lite-tag: an unreachable repository exits 3" 3 $?
"$chk" 3 >/dev/null 2>&1; check "check-lite-tag: a malformed version exits 2" 2 $?
"$script" >/dev/null 2>&1; check "no argument exits 2" 2 $?
"$script" 3.0 >/dev/null 2>&1; check "a malformed version exits 2" 2 $?
exit $fail
