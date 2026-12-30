#!/bin/sh
# The first line of the container log: the image tag and the versions of the parts, for example
#   openccu-lite-container 3.0.2-r3 (openccu-lite 3.0.2, OpenCCU-Base 3.89.16)
# The image tag is baked into /usr/share/openccu-container/image-tag by the build (build arg IMAGE_TAG), the versions are the LITE=
# and VERSION= lines of /VERSION. Anything that cannot be read is shown as "unknown". Sourced by entrypoint.sh; OPENCCU_ROOT is a
# prefix for the tests.

# image_banner -> the line on stdout
image_banner() {
    _root=${OPENCCU_ROOT:-}
    _tag=$(sed -n '1p' "$_root/usr/share/openccu-container/image-tag" 2>/dev/null) || _tag=
    _lite=$(sed -n 's/^LITE=//p' "$_root/VERSION" 2>/dev/null | sed -n '1p') || _lite=
    _base=$(sed -n 's/^VERSION=//p' "$_root/VERSION" 2>/dev/null | sed -n '1p') || _base=
    printf 'openccu-lite-container %s (openccu-lite %s, OpenCCU-Base %s)\n' "${_tag:-unknown}" "${_lite:-unknown}" "${_base:-unknown}"
    unset _root _tag _lite _base
}
