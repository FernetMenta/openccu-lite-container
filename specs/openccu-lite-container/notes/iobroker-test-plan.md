# Test plan: ioBroker hm-rpc against the container on pi-home (for review)

Status: draft for review, nothing run yet. Decisions (user, 2026-12-30): test both connection types (the openccu-lite daemon
type over lite-rpc, and classic XML-RPC with callbacks); a fresh ioBroker on nuc8 from `ghcr.io/fernetmenta/iobroker:8.0.2`;
two hm-rpc instances per connection type (HmIP-RF and BidCos-RF, shared mode with the doorbell); login on.

Network (user): nuc8 (192.168.171.49, DMZ) reaches pi-home.green (192.168.170.104) fully, and pi-home reaches nuc8. No firewall
change is needed.

Rules: as in the Task 7 plan (each phase ends with a stop; the old system and its volume are never changed; old and new never use
the module at the same time; nothing is committed during the test). The production ioBroker on the Pi is not touched; its
hm-rpc instances point at the old CCU (192.168.170.222) and simply see it offline during the window.

## Phase A: preparation on nuc8 (no downtime)

1. Start a throw-away ioBroker container on nuc8 (rootless Podman, uid 1000, a new volume `iob-hmtest-data`), admin on
   `127.0.0.1:18081` (the user opens it through an SSH tunnel to nuc8), the classic RPC callback ports published on nuc8's
   address: `192.168.171.49:62001` (BidCos-RF) and `192.168.171.49:62010` (HmIP-RF).
2. Install hm-rpc in a version with the openccu-lite daemon type (4.3.0 or later, from ioBroker's beta repository); record
   the version. No instance is configured yet.

## Phase B: preparation on pi-home (no downtime)

1. Build the arm64 image for openccu-lite 3.0.3 on the dev host (`PLATFORM=linux/arm64 build/scripts/build-local.sh single 3.0.3`),
   deliver it to the Pi (checksum) and start it once without the module (`OPENCCU_RADIO=none`): the first log line shows the tag
   and openccu-lite 3.0.3.
2. The test volume `occ-t7-data` already holds the imported backup (32 HmIP devices, the doorbell). It keeps its login setting
   decided at start: with the variable unset the login is on; no administrator exists yet.

## Phase C: the window

1. Switch-over as in the Task 7 plan: stop `ccu.service`, unbind `3-1.4:1.0`, one-time access to the node.
2. Start the container in shared mode with the login on, ports published on the Pi's LAN address for this test only:
   web `192.168.170.104:18080 -> 8080`, classic RPC `192.168.170.104:2001 -> 2001` (BidCos-RF) and `192.168.170.104:2010 -> 2010`
   (HmIP-RF). Classic RPC has no login; the ports are removed with the container at the end (never published in production).
3. The user creates the first administrator on `http://192.168.170.104:18080/` (or through a tunnel).
4. openccu-lite daemon type:
   * hm-rpc instance 1: daemon type openccu-lite, interface HmIP-RF, address 192.168.170.104, port 18080, client registration
     with the six-digit code shown on the Status page.
   * hm-rpc instance 2: the same for BidCos-RF.
   * Checks: both instances connected; the device trees in ioBroker (32 HmIP devices, the doorbell); an HmIP button press and the
     doorbell press arrive as state changes; one actuator switched from ioBroker (a light); a restart of the container: both
     instances reconnect without a new registration.
   * Stop both instances.
5. Classic RPC:
   * hm-rpc instance 3: classic, HmIP-RF, 192.168.170.104:2010, callback address 192.168.171.49, callback port 62010.
   * hm-rpc instance 4: classic, BidCos-RF, 192.168.170.104:2001, callback 192.168.171.49:62001.
   * Checks: as in 4 (devices, events from the button and the doorbell, switching a light), plus: after a restart of the ioBroker
     container the instances register again (`init`), and events still arrive (Legacy.RemoveUnreachableClients is not set, as in
     openccu-lite).
6. The user's slot: look at ioBroker's objects and the CCU UI side by side.

## Phase D: way back (always)

Remove the test container, bind the board to `hb_rf_usb_2`, start `ccu.service`, the user checks the lights and the doorbell
through the production ioBroker. Afterwards stop and remove the ioBroker test container and its volume on nuc8 (or keep it for
a later round, user's choice).

## Open points

* hm-rpc's exact version and where the openccu-lite daemon type is selected (instance settings), to note in Phase A.
* Whether hm-rpc's classic callback settings ("adapter address", "adapter port") can be set to nuc8's published address while
  the adapter runs inside its container (expected yes).
