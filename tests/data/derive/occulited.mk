################################################################################
#
# occulited - the openccu-lite system service (lite-only)
#
# Built from the occulited repository on git.openccu-lite.de at a pinned commit
# (buildroot's git method; GitHub's source archive until 3.0.0-beta.0, task 612),
# vendored by buildroot's Go infrastructure at download time. The pinned commit must
# be on git.openccu-lite.de before a build (a round pushes occulited's tag there). Everything installed here comes out of that archive: the Go binary
# (the web UI is embedded from internal/ui/dist, which the repository commits
# so that this build needs no Node), deploy/lighttpd/*, deploy/init/* and the
# tclrega shim in deploy/tclrega, compiled with the target toolchain.
#
################################################################################

OCCULITED_VERSION = 4f0a0cd4e773888adf77abb9df01ad04ee2f3b92
OCCULITED_SITE = https://git.openccu-lite.de/openccu-lite/occulited.git
OCCULITED_SITE_METHOD = git
OCCULITED_LICENSE = GPL-3.0-only
OCCULITED_LICENSE_FILES = LICENSE
# openccu-base is a dependency for the install order, not for the build: buildroot installs the
# packages in dependency order, and package/openccu-base installs /lib/tclrega.so (the real one,
# which asks ReGaHss) whenever BR2_PACKAGE_OPENCCU_BASE_REGAHSS is on. The lite configs switch
# that off, and this dependency is the second guard: the shim below is installed after the base
# package whatever the option says, and board/lite/post-build.sh stops the build when
# /lib/tclrega.so is not the shim (task 126, pitfall 1).
OCCULITED_DEPENDENCIES = tcl openccu-base

OCCULITED_GOMOD = github.com/hobbyquaker/occulited
OCCULITED_BUILD_TARGETS = cmd/occulited
# The binary reports the pinned commit as its version and its commit (occulited task 16); the v<image
# version> tag a build round puts on occulited's pinned commit only names it, the binary does not carry
# it. board/lite/post-build.sh (scripts/lite-occulited-version-guard.sh) checks the binary carries the pin.
OCCULITED_LDFLAGS = -s -w -X main.version=$(OCCULITED_VERSION) -X main.commit=$(OCCULITED_VERSION)
# a static binary, no cgo, ever (D-15)
