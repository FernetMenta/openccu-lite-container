#!/bin/sh
# shellcheck shell=sh
# Builds a synthetic CCU-format backup (.sbk) for the import test of tests/smoke-container.sh. It
# runs INSIDE the image (podman exec -i <c> sh -s OUT < tests/make-sbk.sh), because the signature
# is the image's own crypttool's (restoreBackup.sh -c checks it against the default key).
#
# The format is the one createBackup.sh writes and occulited reads (internal/system/radioimport.go
# walkSBK, backupreport.go): an outer tar with usr_local.tar.gz (a tar of usr/local/...),
# signature (crypttool -s -t 1 of usr_local.tar.gz), signature.sha256, key_index and
# firmware_version ("VERSION=<base>", no LITE= line, so occulited takes it for an (Open)CCU
# backup that is imported, not restored).
#
# Content, all made up (no real data, no keys): an HmIP identity file named after a made-up SGTIN
# (crRFD/data/<SGTIN>.ap, random bytes), one HmIP device file, hmip_address.conf, a marker file, a BidCos-RF
# central address (ids) with one device file (rfd/REQ1031795.dev), and a small ReGa database
# (homematic.regadom) that names one BidCos-RF device ("Doorbell Test", REQ1031795) and one HmIP device
# ("Garden Blind Test", 000A1BE9AB9013) so that the names import of the device import can be checked.
#   make-sbk.sh OUT.sbk
set -eu
out=${1:?usage: make-sbk.sh OUT.sbk}
sgtin=3014F711A0000EDA8994A1B2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cfg=$work/usr/local/etc/config
mkdir -p "$cfg/crRFD/data"
head -c 256 /dev/urandom >"$cfg/crRFD/data/$sgtin.ap"
printf 'synthetic device file of the openccu-container smoke test\n' >"$cfg/crRFD/data/3014F711A0001FD8A9B1C2D3.dev"
printf 'Adapter.1.Address=12AB34\n' >"$cfg/hmip_address.conf"
mkdir -p "$cfg/rfd"
printf 'synthetic device file of the openccu-container smoke test\n' >"$cfg/rfd/REQ1031795.dev"
printf 'BidCoS-Address = 0x0B1A1E\nSerialNumber=TEQ0000001\n' >"$cfg/ids"
{
    echo '<?xml version="1.0" encoding="iso-8859-1" ?>'
    echo '<dom><objmap>'
    ifc() { echo "<oid>$1</oid><ifc><obj><id>$1</id><name>$2</name><type>458753</type></obj></ifc>"; }
    dev() { # id name address
        echo "<oid>$1</oid><device><obj><id>$1</id><name>$2</name><type>17</type><metadata><count>1</count><property>DEVDESC</property><value>[ADDRESS:&quot;$3&quot;,CHILDREN:{}]</value></metadata></obj></device>"
    }
    chn() { # id name address parent
        echo "<oid>$1</oid><channel><obj><id>$1</id><name>$2</name><type>33</type><metadata><count>1</count><property>DEVDESC</property><value>[ADDRESS:&quot;$3&quot;,PARENT:&quot;$4&quot;]</value></metadata></obj></channel>"
    }
    dp() { echo "<oid>$1</oid><dp><obj><id>$1</id><name>$2</name><type>393281</type></obj></dp>"; }
    ifc 1035 BidCos-RF
    ifc 1011 HmIP-RF
    dev 3000 "Doorbell Test" REQ1031795
    chn 3001 "Doorbell Test:1" REQ1031795:1 REQ1031795
    dp 3002 BidCos-RF.REQ1031795:1.PRESS_SHORT
    dev 3100 "Garden Blind Test" 000A1BE9AB9013
    chn 3101 "Garden Blind Test:3" 000A1BE9AB9013:3 000A1BE9AB9013
    dp 3102 HmIP-RF.000A1BE9AB9013:3.LEVEL
    echo '</objmap></dom>'
} >"$cfg/homematic.regadom"
printf 'synthetic CCU backup of the openccu-container smoke test\n' >"$cfg/occ-t6-sbk-marker.txt"
tar -C "$work" --owner=root --group=root -czf "$work/usr_local.tar.gz" usr/local
/bin/crypttool -s -t 1 <"$work/usr_local.tar.gz" >"$work/signature"
/bin/crypttool -g -t 1 >"$work/key_index"
echo "VERSION=3.83.6" >"$work/firmware_version"
(cd "$work" && sha256sum usr_local.tar.gz signature key_index firmware_version | sed 's|  |  ./|' >signature.sha256)
tar -C "$work" --owner=root --group=root -cf "$out" usr_local.tar.gz signature signature.sha256 key_index firmware_version
echo "$out"
