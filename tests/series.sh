#!/usr/bin/env bash
# Sourced by the smoke scripts: the openccu-lite series of the image under test ($IMAGE), for expectations that differ between series
# (patches/occulited/<major.minor>.x has the same split). The series comes from the image's label openccu-container.openccu-lite.version
# (org.opencontainers.image.version is the image tag, it does not say which openccu-lite is inside) and is mapped like
# build/lib/select-patches.sh does. An image of a series without expectations here fails loudly: add the series to KNOWN_SERIES and
# give each `is_series` check its expectation (docs/building.md, "Taking a new openccu-lite version").
KNOWN_SERIES="3.0.x 3.1.x"
# shellcheck source=../build/lib/select-patches.sh
source "$(dirname "${BASH_SOURCE[0]}")/../build/lib/select-patches.sh"
series() { # -> 3.0.x or 3.1.x, of the image under test
    local v e
    for e in podman docker; do
        v=$("$e" image inspect -f '{{index .Config.Labels "openccu-container.openccu-lite.version"}}' "$IMAGE" 2>/dev/null) && [[ -n $v ]] && break
        v=
    done
    [[ -n $v ]] || { echo "series: cannot read the label openccu-container.openccu-lite.version of $IMAGE" >&2; return 1; }
    series_of "$v"
}
is_series() { [[ $(series) == "$1" ]]; }
SERIES=$(series) || exit 1
if [[ " $KNOWN_SERIES " != *" $SERIES "* ]]; then
    echo "FAIL no test expectations for openccu-lite series $SERIES (image $IMAGE); known: $KNOWN_SERIES" >&2
    exit 1
fi
echo "openccu-lite series of the image: $SERIES"
