# Bashism scan of the openccu-lite glue scripts

Written by scripts/fetch-lite.sh (do not edit). Source: openccu-lite d557b7775ed7a82ff6152197c4af3043ec2a08a0, files of scripts/lite-glue-paths.txt.

Scope: every taken file whose first line is exactly `#!/bin/sh` (dash in the image), except `bin/restoreBackup.sh` and
`bin/cronBackup.sh`: their line 1 is rewritten to `#!/bin/bash` and they are checked with `bash -n`
and `shellcheck -s bash`. Tool: checkbashisms of the Debian devscripts package, Debian snapshot 20261220T000000Z.

Scanned input sha256: 72ccf819a706ed9b11d3d2bbdb0212e6cee9f31403a8f7e16d3a3dbaf7eeacf6

```
== usr/libexec/occu/lite-addon-own
no bashisms
== usr/libexec/occu/lite-addon-rc
no bashisms
== usr/libexec/occu/lite-ca-certificates
no bashisms
== usr/libexec/occu/lite-classic-rpc-conf
no bashisms
== usr/libexec/occu/lite-dhcp6
no bashisms
== usr/libexec/occu/lite-extension-dirs
no bashisms
== usr/libexec/occu/lite-journal-persist
no bashisms
== usr/libexec/occu/lite-radio-gate
no bashisms
== usr/libexec/occu/lite-starting-page
no bashisms
== tool
devscripts 2.25.15+deb13u1
```
