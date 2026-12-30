# The version is a tag of the fork: every build round tags the commit of the fork's lite branch
# it builds with the image version (v1.0.0-<pre>.<N>, annotated) and pins that tag here
# (task 352); a tag never moves once pushed. The compat version is the release's identity
# (PRODUCT_VERSION, the recovery's hm-platform; the top Makefile reads both lines) and stays the
# release while the version is a tag of the fork; LITE-VERSION's BASE is the same release (D-127,
# lite-version-file-test.sh checks it).
OPENCCU_BASE_VERSION = v3.0.2
OPENCCU_BASE_COMPAT_VERSION = 3.89.16
# The fork's git repository on git.openccu-lite.de at that tag (buildroot's git method: it clones,
# checks the tag out and packs its own reproducible archive, <name>-<tag>-git4.tar.gz, whose hash is
# the same whichever host serves the repository; GitHub's tag archives until 3.0.0-beta.0, task 612;
