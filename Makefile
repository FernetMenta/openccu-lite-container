# A thin wrapper around build/scripts/ (the same scheme as ioBroker.container-image, see docs/building.md).
ARCH      ?= $(shell uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
# IMAGE_REF: the reference of the loaded image. IMAGE_VERSION_TAG: the tag baked into it (default local).
IMAGE_REF ?= openccu-lite-container:local
IMAGE     = $(IMAGE_REF)
ENGINE    ?= podman
SMOKE_ENGINES ?= podman
OUT       = .cache/out-$(ARCH)
.PHONY: help derive build build-multi export test-image verify import test test-vm16k test-vm16k-full smoke lint lint-container www-manifest clean
help:
	@echo "make derive OPENCCU_LITE_VERSION=3.0.2  derive the build inputs from the openccu-lite tag into .cache/inputs.env (needs network)"
	@echo "make build OPENCCU_LITE_VERSION=3.0.2 [ARCH=amd64|arm64]  derive the inputs, build the image (Dockerfile stage runtime) for one"
	@echo "                               architecture and load it into docker as $(IMAGE) (build/scripts/build-local.sh single; another"
	@echo "                               architecture than the host's needs QEMU for runtime-base). The version has no default."
	@echo "make build-multi OPENCCU_LITE_VERSION=...  build linux/amd64 and linux/arm64, nothing loaded, nothing pushed (build-local.sh multi)"
	@echo "make export [ARCH=...]         write the file system of the image and the Debian base root to $(OUT)/ (stage rootfs-tar)"
	@echo "make test-image [ARCH=...]     static checks of the exported image: tests/image-static.sh (incl. the ELF page-size check) and"
	@echo "                               tests/image-paths.sh (runs make export first); make verify is the same"
	@echo "make import                    copy $(IMAGE) from docker to podman (docker save | podman load)"
	@echo "make test                      unit tests (no network, no engine needed)"
	@echo "make test-vm16k                boot the Debian 16 KiB (and the 4 KiB control) arm64 kernel in QEMU and run the arm64 image's programs"
	@echo "                               (ARCH=arm64, runs make export ARCH=arm64 first)"
	@echo "make test-vm16k-full           level 2: the entrypoint in the 16 KiB VM, up to 15 minutes for the API (best effort)"
	@echo "make smoke                     start $(IMAGE) with SMOKE_ENGINES ($(SMOKE_ENGINES)) and check it, the radio bridge against a fake radio,"
	@echo "                               the container mode cases and the Homematic Manager (runs make import first)"
	@echo "make lint                      shellcheck, hadolint, yamllint, actionlint (those installed)"
	@echo "make www-manifest              rewrite tests/www-manifest.txt from the generated reference /www (by hand, at a refresh)"
	@echo "make clean                     remove the exported trees ($(OUT) and the other .cache/out-*)"
derive:
	@test -n "$(OPENCCU_LITE_VERSION)" || { echo "set OPENCCU_LITE_VERSION, for example: make derive OPENCCU_LITE_VERSION=3.0.2" >&2; exit 1; }
	build/scripts/derive-inputs.sh $(OPENCCU_LITE_VERSION) .cache/inputs.env
build:
	@test -n "$(OPENCCU_LITE_VERSION)" || { echo "set OPENCCU_LITE_VERSION, for example: make build OPENCCU_LITE_VERSION=3.0.2" >&2; exit 1; }
	PLATFORM=linux/$(ARCH) IMAGE_REF=$(IMAGE) build/scripts/build-local.sh single $(OPENCCU_LITE_VERSION)
build-multi:
	@test -n "$(OPENCCU_LITE_VERSION)" || { echo "set OPENCCU_LITE_VERSION, for example: make build-multi OPENCCU_LITE_VERSION=3.0.2" >&2; exit 1; }
	build/scripts/build-local.sh multi $(OPENCCU_LITE_VERSION)
export:
	build/scripts/export-rootfs.sh $(ARCH)
test-image: export
	IMAGE_TAR=$(OUT)/image-rootfs.tar BASE_TAR=$(OUT)/debian-base.tar tests/image-static.sh $(ARCH)
	IMAGE_TAR=$(OUT)/image-rootfs.tar tests/image-paths.sh $(ARCH)
verify: test-image
import:
	docker save $(IMAGE) | REGISTRY_AUTH_FILE=$${REGISTRY_AUTH_FILE:-/tmp/noauth.json} podman load
test:
	tests/test_lib.sh
	tests/test_entrypoint_lib.sh
	tests/test_restore.sh
	tests/test_assemble.sh
	tests/test_lite_glue.sh
	tests/test_eq3_paths.sh
	tests/test_build_args.sh
	tests/test_elf_align.sh
	tests/test_derive_inputs.sh
	tests/test_release_tags.sh
	tests/test_check_base_refresh.sh
	tests/test_build_local.sh
	tests/test_banner.sh
	tests/test_select_patches.sh
test-vm16k: export
	ENGINE=$(ENGINE) tests/vm16k/run.sh $(ARCH)
test-vm16k-full: export
	ENGINE=$(ENGINE) tests/vm16k/run.sh -l 2 $(ARCH)
smoke: import
	SMOKE_ENGINES="$(SMOKE_ENGINES)" IMAGE=$(IMAGE) tests/smoke.sh
	SMOKE_ENGINES="$(SMOKE_ENGINES)" IMAGE=$(IMAGE) tests/smoke-radio.sh
	SMOKE_ENGINES="$(SMOKE_ENGINES)" IMAGE=$(IMAGE) tests/smoke-container.sh
	SMOKE_ENGINES="$(SMOKE_ENGINES)" IMAGE=$(IMAGE) tests/smoke-hmm.sh
lint:
	@if command -v shellcheck >/dev/null; then shellcheck -x -P SCRIPTDIR build/scripts/*.sh build/lib/*.sh tests/*.sh tests/vm16k/*.sh; else echo "shellcheck not installed, skipped"; fi
	@if command -v shellcheck >/dev/null; then shellcheck -x -P SCRIPTDIR -e SC1091 -s sh image/usr/libexec/openccu-container/*.sh image/etc/s6-overlay/s6-rc.d/*/run image/etc/s6-overlay/s6-rc.d/*/data/check image/etc/s6-overlay/s6-rc.d/hmipserver/finish; else echo "shellcheck not installed, skipped"; fi
	@if command -v hadolint >/dev/null; then hadolint Dockerfile tests/vm16k/Containerfile; else echo "hadolint not installed, skipped"; fi
	@if command -v yamllint >/dev/null; then yamllint -s .github; else echo "yamllint not installed, skipped"; fi
	@if command -v actionlint >/dev/null; then actionlint; else echo "actionlint not installed, skipped"; fi
# The same checks as `lint`, in containers (no host install). shellcheck 0.9.0 is the version of Ubuntu 24.04 (CI), hadolint and
# actionlint are the pins of .github/workflows/build-publish.yml, yamllint is Debian trixie's.
LINT_RUN = podman run --rm -v $(CURDIR):/mnt:ro,z -w /mnt
lint-container:
	$(LINT_RUN) docker.io/koalaman/shellcheck:v0.9.0 -x -P SCRIPTDIR build/scripts/*.sh build/lib/*.sh tests/*.sh tests/vm16k/*.sh
	$(LINT_RUN) docker.io/koalaman/shellcheck:v0.9.0 -x -P SCRIPTDIR -e SC1091 -s sh image/usr/libexec/openccu-container/*.sh image/etc/s6-overlay/s6-rc.d/*/run image/etc/s6-overlay/s6-rc.d/*/data/check image/etc/s6-overlay/s6-rc.d/hmipserver/finish
	$(LINT_RUN) ghcr.io/hadolint/hadolint:v2.18.0 hadolint Dockerfile tests/vm16k/Containerfile
	$(LINT_RUN) docker.io/library/debian:trixie-slim sh -c 'apt-get update -qq >/dev/null && apt-get install -y -qq yamllint >/dev/null 2>&1 && yamllint -s .github'
	$(LINT_RUN) docker.io/rhysd/actionlint:1.7.7
www-manifest:
	build/scripts/www-manifest.sh
clean:
	rm -rf .cache/out-*
