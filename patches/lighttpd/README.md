# lighttpd
The image ships lighttpd from the current Debian trixie source package `lighttpd` (no version pinned), rebuilt with one patch as version
`<Debian version>+occ1` (Dockerfile stage `lighttpd`).
The patch is openccu-lite's `buildroot-external/board/lite/patches/lighttpd/0001-post-without-content-length.patch` (Apache-2.0, commit `LITE_COMMIT`).
It is not copied into this repository: the Dockerfile stage `lite-src` takes it from the openccu-lite commit of the tag and stage `lighttpd` applies it to Debian's current source (the build stops when it no longer applies). The patch does what is written in its comment: a POST without `Content-Length` and without `Transfer-Encoding`
has an empty body (RFC 9112 section 6.3) and is not answered with `411 Length Required`. Without it `curl -X POST` and simple scripts would fail against
the API (`/system/v1/backup/run` and others). The patch is written for a newer lighttpd than Debian's and applies with an offset (`patch -p1`, checked with `--dry-run` in the build).
## Build
Debian source from the Debian archive (`apt-get source lighttpd`, verified by apt), the patch added to `debian/patches/series`, a changelog entry, `apt-get build-dep -a <arch>`,
`DEB_BUILD_OPTIONS=nocheck dpkg-buildpackage -a<arch> -B -uc -us -d`. The result (`/out` of the stage) is the three packages `lighttpd`, `lighttpd-modules-lua`,
`lighttpd-mod-openssl` and `source/` (the Debian `.dsc`, `.orig.tar`, `.debian.tar` and the patch: the complete corresponding source).
Stage `runtime-base` installs these three packages instead of Debian's.
## Licence
lighttpd is BSD-3-Clause; the Debian packaging files are under the licences in `debian/copyright` of the source package; the patch is Apache-2.0.
## Fallback (design section 2)
If the Debian source does not build for an architecture, the upstream tarball `lighttpd-1.4.79.tar.xz` with a meson cross file and the same patch is the second
choice. If that fails too, the decision falls back to accepting `411`, which needs the user's consent.
