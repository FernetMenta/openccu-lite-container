# Investigation: rooms, functions and the Control tab (Problems 1 and 2)
Date 2026-12-30. Both partial investigations finished; nothing is unfinished.
Basis: occulited 4f0a0cd (3.0.2, `versions.env`) with `patches/occulited/0001..0015`, Manager 4.0.1, the user's backup and the test volume's metadata after the import and the user's action.
The backup and its extracts were deleted after the analysis. Only room, function, device-type and channel names and the addresses needed to match devices are quoted.

## Overview
| Part | Cause | Upstream or ours |
|---|---|---|
| 1 (a) | The backup holds the factory rooms and functions; 158 channels are assigned, 101 of them virtual keys of the central receivers. The import is faithful (158 of 158 arrived). | Data, no defect |
| 1 (b) | The importer creates a store object only for a non-default name or a room/function member. Control lists store objects only, so unnamed and unassigned devices are invisible. | Upstream |
| 1 (c) | Container mode and our patches change nothing here. | Not ours |
| 1 (d) | The BidCos doorbell has the CCU default name in the backup; default names are never imported. | Upstream, by design |
| 2 | The Manager's occulite provider writes the room to the device object; Control shows channel objects only. | Upstream |

Fixes implemented: none. Tests added: none. Files changed in the repository: this report only. The one repository change we propose (a docs paragraph) is not implemented; it waits for confirmation that the devices page is reachable in the container.

# Problem 1
### Summary

1. The user's OpenCCU has the factory rooms and functions (13 rooms, 10 functions, English names equal to openccu-lite's defaults).
   The import is faithful: every assignment in the backup arrived in `meta.json` (158 of 158), nothing was mapped wrongly.
   What looks wrong is the content: only 57 channels of real devices are in a room or function, the other 101 are the virtual keys of the two central receivers (function "Central").
2. Control builds its tiles from the metadata store only. The importer creates a store object only for a name that is not the default name, or for a member of a room/function.
   Devices that have the default name and no assignment have no object, so they appear neither in a room nor under "Unassigned channels". That is the "only part of the devices".
3. The BidCos doorbell has the CCU default name (`HM-Sen-DB-PCB <address>`); upstream never imports default names. The backup contains no other name for it.
4. Container mode and our patches change nothing here. The appliance (openccu-lite) runs the same code on the same input.
5. Nothing is ours to fix in `patches/occulited`. Two items go upstream (draft at the end). One doc note is ours.

### (a) What the backup's ReGa data contains, and how it compares with meta.json

Source: `usr_local.tar.gz` inside the .sbk, `usr/local/etc/config/homematic.regadom` (XML, ISO-8859-1, 5.1 MB), parsed with the importer's own
`regaimport.RegadomFromSBK` (`internal/regaimport/regadom.go:366`).

| Item | Backup |
|---|---|
| Objects (devices + channels) | 366: 311 on HmIP-RF, 55 on BidCos-RF |
| Devices | 36: 34 HmIP-RF, 2 BidCos-RF (the central receiver HM-RCV-50 and one HM-Sen-DB-PCB doorbell) |
| Rooms | 13, all factory names: Attic, Basement, Bathroom, Bedroom, Floor, Garage, Garden, Guest, Home office, Kitchen, Living room, Terrace, Utility room |
| Functions | 10, all factory names: Button, Central, Climatic conditions, Energy management, Environment, Heating, Light, Lock, Security, Weather |
| Favorites | none (0 pages imported) |
| Names | plain English, no `${...}` translation keys, no mojibake |

Assignments (channel to enum), measured:

- Rooms with members: Attic 3, Basement 1, Bathroom 3, Bedroom 3, Floor 10, Guest 1, Home office 7, Kitchen 15, Living room 10. Garage, Garden, Terrace, Utility room: empty.
- Functions with members: Central 101 (the 50 + 50 virtual key channels of the two central receivers, plus one more), Button 3, Lock 4, Climatic conditions 2. Light, Heating, Security, Weather, Environment, Energy management: empty.
  (Counted over all 158 channels with an assignment: 101 in Central, 57 elsewhere.)
- The three tracked doors/windows and the garage gate are only in function "Lock"; the light switches are in rooms; the doorbell channel `:1` is only in function "Button" (no room).

Names: 278 of the 330 channels and devices carry the default name `<type> <address>` or the address alone and are not imported as names by design (see (b)).
The user-given names (e.g. the light, window and thermostat names) are in `meta.json`.

Comparison with the test volume's `meta.json` (script over both files):

- Default tree: room tree 13 nodes, function tree 10 nodes, ids are slugs of the same names. No extra nodes, no renames (`Result.Renamed` empty).
- Every one of the 158 channels with an assignment in the backup is in meta.json with exactly the same room/function path set: 0 differences, 0 missing.
- meta.json has 219 objects: 217 from the import (the importer, run on the backup with all three interfaces known, produces 217 objects, 158 with enums, 36 devices, 330 channels, 278 unnamed) plus 2 objects with an assignment that are not in the backup:
  the doorbell device and the HmIP-FWI device, each with `room/utility-room` and `function/security` on the **device** ref. That is the user's "add DoorBell to the utility room" action (problem 2). Control ignores device refs, see below.
- Devices with no store object at all (default name, no assignment): HmIP-FALMOT-C12 (16 channels), HmIP-FSI16 (6), HmIP-FWI (14), HmIP-SMO230 (14 channels). Also the radio module and the HmIP-RCV-50 device row.
  HmIP-PCBS2 (11 channels) has 2 named channels without assignment; one more named channel (FenceGateButton `:1`) has none either. Those three are visible only under "Unassigned channels".
  (This differs from the brief's "4 devices without any channel assigned: FWI, DSD-PCB, PCBS, SMO230". By the data: FWI and SMO230 yes; FALMOT-C12 and FSI16 have no object at all; PCBS2 has two unassigned objects; the DSD-PCB is not in the dump as such. The brief's list was probably built from device names in the Control UI.)

Why this "does not look as expected": the user's CCU never had a room structure of their own (they keep that in ioBroker, user message 4/10), so the result is the factory tree with a few
assignments. The importer did what it should. A user with factory rooms in a CCU gets exactly the default tree; one with other room names would get those nodes added next to the defaults (see (b), merge).


### (b) What occulited's import does with it

Path: `POST restore/import-devices` -> `restoreImportDevices` (`internal/httpapi/restoredevices.go:330-340`) calls `NamesImport` before the device import (the checked file is deleted at boot, line 327) ->
`MetaAPI.ImportNamesFromSBK` (`internal/httpapi/meta.go:852-876`) -> `regaimport.RegadomFromSBK` -> `ConvertKnown(dump, store enums, known)` -> `Store.Import(..., ImportMerge)`.
The first-boot import of a regadom on the box (`cmd/occulited/main.go:2788-2803`) and the Backup page's "import regadom" (`httpapi/meta.go:697-840`) use the same `Convert`.
It is documented as D-17/D-35 (names, rooms, functions only; the regadom is read, never written, `regadom.go:33`).

- Rooms and functions: **no mapping onto the default tree besides equal names.** `Convert.add` (`regaimport.go:330-387`): the CCU enum's name goes through `BuiltinName` (translation keys of factory entries, `builtin.go`),
  then an existing tree node with the **same display name** is reused (`:345-349`); otherwise a new node is appended with `Slug(name)` (collision: `-2` suffix, reported in `Result.Renamed`, `:350-362`).
  Mode merge means base = the store's current enums, which on a fresh store are `meta.Defaults()` (`httpapi/meta.go:861`). The user's factory names therefore hit the defaults 1:1.
  A German CCU ("Dachboden", "Küche") would not match English default nodes and would get 13 extra nodes next to the 13 defaults; not the case here.
- Members: a channel id in an enum is resolved to `<interface>.<address>` through the object list (`byID`, `:307-329`). Members whose interface is foreign (`known` false) or unresolved are dropped (`:371-374`).
  Rooms and functions are flat: a nested CCU structure does not exist in ReGa, so nothing is lost there.
- Names: an object gets its ReGa name only if `isDefaultName` is false (`:324`, `:424-437`). Default is: empty, equal to the address, or `<anything> <address>` (a type prefix; on VirtualDevices only a device type as prefix).
  A default-named object that is a member of a room/function is kept with its **address** as name (`:375-380`). A default-named object that is no member is not created (`:324-327`, `continue`).
  147 of the 366 objects (all with a default name, none in a room/function) end up with no store object. Default-named members of a room/function exist under their address.
- Dropped on purpose: interface `System` (`PseudoInterfaces`, `:286`; maintainer decision, B-84), interfaces that `known` does not list (counted in `Result.Foreign`). With all three interfaces known: foreign 0. With HmIP-RF only (a stack without rfd): 55 BidCos objects foreign, 107 instead of 158 assigned.
  In this backup BidCos-RF is known because `ids`/`rfd/*.dev` exist (`RadioBackup.Interfaces`, brought in by the import, B-190), as the import log of the test volume also shows (objects with `BidCos-RF.` refs are in meta.json).
- Favorites: imported only from a regadom file (`regadom.go:311-339`, task 193); the user has none. Not a loss.
- Not imported by design: device-level room/function assignments (ReGa has channel members only), programs, system variables, the ReGa's own users/rights, channel-to-channel links (the radio import carries those).
- Never imported: the user's choice of which channel is "visible" in the CCU (`visible` flag): not read.

**Why Control shows only part of the devices.** `AppPage.svelte` computes every tile from `snap.objects`, the metadata snapshot:
- room/function view: `members()` at `:311-318`; favorites the same; "Unassigned channels": `:335-337` = `Object.entries(snap.objects)` filtered to channels (`isChannel`, `:303-306`: ref has `:n`, `n != 0`, interface operable) without a non-favorite enum.
- there is no code that lists devices from `listDevices`/the interface processes and adds them as tiles (grep for `snap =`: only the snapshot GET, `:54-62`); the store never creates objects by itself (`internal/meta/store.go` has no auto-register).
- The unassigned entry is shown only if `canConfigure` (`:1340-1350`).
So a channel that the importer did not create (default name, no room/function) is invisible in Control altogether. Those are the 4 devices named in (a) (FALMOT-C12, FSI16, FWI, SMO230 have 0 objects).
HmIP-PCBS2 and the FenceGateButton have objects without assignment and show only under "Unassigned channels". Device refs (`<if>.<addr>` without `:n`) are never tiles (`isChannel`, `:303-306`);
that is why the room set on the FWI and on the doorbell device (user's action) shows nothing in Control (problem 2; whether HMM may set rooms on devices is for that investigation).
This is upstream behaviour of the pinned occulited, in a normal install the same.

BidCos channels: tiles are also hidden when lite-rpc reports the interface as not served (`unknownIfaces`, `AppPage.svelte:300-306`, `lib/app/rpc.ts:44-49`). On a stack that runs HmIP only, the doorbell
(BidCos-RF, function "Button") has its object but no tile. I did not verify the stack's mode for the user's session; the test volume's `meta.json` has the doorbell channel assigned to "Button".

### (c) Appliance versus container: container mode or our patches?

No difference from container mode or our patches in this feature:

- The only change to the names path in `patches/occulited` is in `restoredevices.go` (patch 0006): `a.Manager == nil` becomes `!a.canRestart()` and `Manager.Reboot` becomes `a.restart` (s6 restart instead of reboot).
  Both lines come after `NamesImport` and `ImportRadio`; they do not affect what is imported.
- Patches 0009/0010/0015 touch `internal/system/radioimport.go` (owner/mode handling) and the radio detection. `RadioBackup.Interfaces()` (what makes BidCos-RF "known") is untouched.
- `regaimport`, `meta`, `httpapi/meta.go` and the UI are byte-identical to upstream.
- Behavioural difference that can matter: on the appliance `etc/config/homematic.regadom` of a former OpenCCU may remain on disk after a system update, and the first-boot import
  (`main.go:2788`) would import it **only if the store holds no names**. In the container the regadom is not present (restore/import-devices does not restore ReGa), so only the explicit names import runs. It is the same code and gives the same result.
- Also the same: `known` for the explicit import is "InterfacesList.xml names plus the interfaces the import brings" (B-190). If the container ran with the radio module not up, `InterfacesList.xml` would list VirtualDevices only; the `brings` argument covers that (log line `restore: names imported ...`, field `foreign`).

I verified by running the importer on the real backup with the three interfaces known (result equals meta.json) and with HmIP only (what a stack without BidCos would have got).
I did not run the appliance (no access to the Pi); the claim rests on the identical code path and the empty diff above.

### (d) Why the BidCos name is missing

Cause: the doorbell has the CCU's default name in the backup. In the regadom the device object is `HM-Sen-DB-PCB <address>` (channels `...:0`, `...:1` likewise), the pattern "<type> <address>" that
`isDefaultName` (`regaimport.go:424-437`) treats as "nobody named it"; BidCos-RF is not VirtualDevices, so the suffix rule applies (`:433`). Such a device is not imported as a name (`Unnamed` counter).
The channel `:1` is a member of function "Button", so it exists in the store, with its **address** as name (`:375-380`), which matches meta.json (name equals the address).
The backup holds no other name for this device: a case-insensitive search for "doorbell" in the regadom, the rfd device files and the rest of `usr_local` finds nothing; the only matching
string in the data is the type label. The "DoorBell" the user sees in HMM is most likely HMM's own type label (`HM-SEN-DB-PCB` is translated "Wireless Doorbell Sensor" in its `translations/en.json`), or a name the user typed there; either way it is not a ReGa name.

Not the cause: the interface is resolved (the datapoints `BidCos-RF.<addr>:n.<param>` exist in `hssdpmap`, so `dumpFromObjs` derives the interface, `regadom.go:240-248`, `:259-263`) and BidCos-RF is known. This excludes the second candidate in
`.agents/tasks/task25-fixes/coder-notes.md` (item 3, "none of its channels has a datapoint in hssdpmap"); its first candidate (default name) is the confirmed one. The synthetic test there is consistent: a named BidCos device is imported.
Task25-fixes made no change here and none is needed; nothing was edited in its files.

### Proposed fixes

Ours (this repository):
1. No patch change. The behaviour is upstream's and intended there (B-84, B-102, D-17).
2. `docs/` (one paragraph, in the restore/import section): the import takes names, rooms and functions from the backup's ReGa; default names are not imported; a device without a name and without room/function does not show in Control
   until it gets an assignment; devices are configured on the devices page of the addon (user message 7/8). Text to add:
   "The device import also takes the names, rooms and functions of the backup's ReGa database. Objects that still have the CCU's default name and belong to no room or function are not imported;
   they do not appear on the Control tab. Open the device from the devices page to configure it or to give it a name."
   Only after problem 2's investigation confirms that the devices page is reachable this way in the container.
3. Optional, ours, needs the user's decision (it changes what the user sees): nothing in `patches/occulited` should add objects for unnamed devices; it would diverge from upstream's import and from the appliance. I recommend waiting for upstream's answer.

For the user, with today's code: put one channel of each missing device into any room or function (through occulited's meta API/UI element for existing objects does not help, since the object has to exist first);
the practical route is the devices page of the Logic addon, or `PUT /api/meta/v1/objects/<ref>` on a channel (creates the object). I did not test the second route.

### Upstream issue draft (not sent)

Title: Control: devices with the default CCU name and no room/function disappear after the ReGa import

Body:
> occulited 3.0.2 (4f0a0cd). Importing a CCU backup (restore/import-devices, regaimport.Convert) creates a metadata object only for a name that is not the default name
> or for a member of a room/function (regaimport.go:324-327, 375-380). Control (AppPage.svelte, tiles from snap.objects) lists only objects in the store, and "Unassigned channels" is
> `snap.objects` without an assignment (AppPage.svelte:335-337). A device that was never renamed in the CCU and sits in no room therefore shows nowhere in Control,
> not even under "Unassigned channels" (example: HmIP-FWI, HmIP-FSI16, HmIP-FALMOT-C12, HmIP-SMO230 from a real OpenCCU backup). A BidCos device with the default name has no imported name
> (by design) but also none to show, because its channels are not members of anything.
> Proposal (any one): (1) Convert creates an object (name = address, as it already does for members) for every operable channel of a known interface; (2) the unassigned view merges channels from listDevices of the served interfaces;
> (3) the import report says "N devices not shown: unnamed and unassigned" and links to the devices page.
> Second item: a room/function assignment on a device ref (`<interface>.<address>`, no channel) is stored but never shown (isChannel, AppPage.svelte:303-306); either reject it at the API or show the device's channels in that room.

### Verification and limits

- Parsing, comparison and counts were run on the real backup with the pinned tree plus patches (Go 1.26.8, `go run` of a scratch command in a clone outside the repository, since deleted).
- The Control behaviour is from reading `AppPage.svelte`; I did not open the UI. The claim "no auto-registration of objects" rests on a grep of `internal/meta` and `httpapi/meta.go`.
- Whether "DoorBell" in HMM is the type label could not be verified without HMM's UI.


# Problem 2
### Cause

The Manager writes the room to the object it was given, and Control only lists channels.
The doorbell row in the Manager is the device `BidCos-RF.REQ1031795`, so the room went onto the device object.
Control's tile list ignores every object whose ref has no `:n` part, so the device-level room never shows a tile.
occulited stores and returns exactly what it was sent. This repository's patches are not involved.

### Evidence

Reproduction on the dev system (podman, uid 1000, synthetic backup from `tests/make-sbk.sh` imported through `restore/import-devices`, which gives one BidCos-RF and one HmIP device with their channels):

1. Created the room node `room/utility-room` (`POST /api/meta/v1/enums/room/nodes`).
2. Through the Manager's WebSocket (`/addons/hmm/api`, the calls its UI makes) `meta.assign [["BidCos-RF.REQ1031795"], "room/utility-room", true]`.
   Result in `/data/etc/occulite/meta.json` and in `GET /api/meta/v1/objects`: only `BidCos-RF.REQ1031795` has `["room/utility-room"]`; `BidCos-RF.REQ1031795:1` has `[]`. This is the user's meta.json.
3. Same call with the channel ref `BidCos-RF.REQ1031795:1`: the channel gets the room (Manager writes the ref verbatim). Control lists channels, so this one would show.
4. openccu-lite's own assignment dialog (AssignSheet) sends `PATCH /api/meta/v1/objects/<channel ref>` with `{"enums": [...]}`. For an HmIP channel this put the channel in the room. The dialog only exists on channel tiles, so it can only produce channel assignments.
5. `GET /api/meta/v1/objects?enum=room/utility-room` returns the device object and the channel object as separate members. occulited does not copy a device's room to its channels or the reverse. No lite-rpc method deals with rooms (docs/lite-rpc-methods.json has none).

Code:

- Control: occulited `ui/src/pages/AppPage.svelte:303-306` `isChannel(ref)` requires `i > 0 && suffix != '0'` after the last `:`; `:316` `members()` skips everything else. A device ref has no `:`, so it is never a tile. The unassigned view (`:336`) also takes channels only.
- Manager backend, `@homematic-manager/backend/dist/meta/service.js:290-315` `assign()`: only `if (provider.kind === 'rega')` are device refs replaced by their channels (`channelsOfDevices`, `:526-545`, with the comment "ReGa files channels, so a device holds no path of its own"). For the `occulite` provider the refs go through unchanged to `occuliteProvider.js:128-136` `setMembership` (`objects.bulk`).
- Manager UI (bundle `index-CosQgr_k.js`, function `C2`): adding a room puts the selected row's ref only into the list, removing also walks the row's channels. So a room added on a device row lands on the device, while a removal also cleans the channels.
- Our patches: `grep` over `patches/occulited/*.patch` touches no file of `internal/meta`, `internal/literpc`, `internal/regaimport` or `ui/src`. The container-mode changes are in `internal/httpapi`, `internal/ui/ui.go` and system code. The behaviour comes from the pinned upstream source, so a build without the patches would behave the same. I did not build a patch-free stage, because the code path has no overlap with the patches.

The channel with `function/button` only in the user's meta.json is the import from the CCU's ReGa database (rooms/functions on channels), which is why the function shows on the channel and the room on the device.

### Upstream behaviour vs. this repository

- Upstream openccu-lite (Control): shows channel members only, no inheritance from the device.
- Upstream Manager: the ReGa provider spreads a device assignment over its channels, the occulite provider does not. This asymmetry is the cause of the missing tile.
- This repository: nothing.

### Proposed fix

None here. A fix in this repo would mean patching the Manager bundle or the UI, which is a behaviour decision for upstream (inherit from device in Control, or spread to channels in the Manager, as the ReGa provider does). The second is the smaller one: apply `channelsOfDevices` for both provider kinds in `service.js assign()`.

Workaround for the user: assign the room to the channel rows (expand the device, or use the assignment dialog on the tile in Control), or in the Manager select the channel rows.

### Files changed, tests added

None.

### Issue draft (not sent), for the Homematic Manager

Title: Room assigned to a device row is not applied to its channels with the openccu-lite (occulite) provider

With the occulite provider, `meta.assign` writes the room to the device object (`BidCos-RF.XXX`) only. The ReGa provider replaces a device by its channels (`channelsOfDevices`, service.js) and Control in openccu-lite lists channels only (`isChannel` in AppPage.svelte), so the room never shows there. Steps: create a room, select a device row in the Manager, assign the room, open Control, open the room: the device's channels are missing; `meta.json` has the room on the device and not on the channels. Expected: same as with ReGa (the room lands on the channels, `:0` excluded), or Control shows device-level members. Suggested fix: use `channelsOfDevices` for both provider kinds. Also note the removal path already walks the channels, so a room removed from the device row also leaves the channels, but one added does not reach them.

For openccu-lite (alternative or addition): Control could show the channels of a device that is itself a room member, or the assignment dialog could say that the room belongs on channels.


## Upstream answer (2026-12-30, the maintainer, in the forum)

Both points confirmed as general openccu-lite behaviour, not caused by the container. Planned upstream:
1. "Unassigned channels" will also show channels that never got a name or a room on the CCU (our second proposal); the import
   report will say how many devices still have their default name.
2. The Homematic Manager will pass a room assigned to a device on to its channels, as with the CCU.
Until then: in the Manager, select the channel rows (not the device row) and assign the room to them; they then appear in Control.
The maintainer reports back when it is done; then re-test (follow-up: a new openccu-lite and Manager release, picked up by the
release pipeline, Task 10).
