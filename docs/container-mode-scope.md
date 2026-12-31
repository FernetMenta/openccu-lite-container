# What the container does and does not do
openccu-lite is a self-contained system: it manages its host, its network, its clock and its updates. This container turns it into
a component that does what a CCU does as a radio and API service, plus its own web UI. The host and the container engine own
everything else, so the container hides and disables the features that manage a host or an appliance. [ADR 0004](adr/0004-container-mode.md)
records the reasons for each choice.
A disabled feature is switched off at start (no background work, no log noise), its API routes answer `501 not available in a
container`, and the web UI does not show its page.
> Terms: **client registration** is how an API client such as ioBroker `hm-rpc` gets its token: it asks, shows a six-digit code, and an
> administrator approves the code on the Status page. **Pairing** is only for Homematic devices.
## How it is reached
* **ioBroker and other clients** talk to it on the container network: plain HTTP to the web port (default 8080,
  `OPENCCU_HTTP_PORT`), and XML-RPC where classic RPC is switched on. No proxy and no TLS are needed. Clients on the same container network
  need no published port.
* **The web UI** is for people. To reach it from outside the container network, put a reverse proxy in front of it. The proxy
  can add TLS. The container itself never does TLS.
## What works
| Area | Behaviour in the container |
| --- | --- |
| Web UI, users with password, OIDC, API tokens, local key mode (HmIP) | As in openccu-lite. |
| Passkeys | Not usable in practice: browsers allow them only on HTTPS (or `localhost`), and behind a TLS proxy the container checks the origin as `http://` (see "Consequences of plain HTTP only"). |
| lite-rpc, XML-RPC, system and metadata APIs | As in openccu-lite. |
| Homematic Manager | Part of the image, at `/addons/hmm/`, and listed in the web UI's Addons tab as on an appliance (name, version, icon, pin as a tab, session hand-over), read-only. Device pairing, device configuration and direct links. See [architecture](architecture.md#homematic-manager). |
| Radio module connection | HB-RF-USB-2 and HB-RF-ETH through the radio bridge, selected with `OPENCCU_RADIO` ([Radio module](radio.md)). The radio connection plan and the restart of `hmipserver` work through s6 (`s6-svc`) instead of systemd. |
| Backup: create, download, upload, restore, import of an OpenCCU `.sbk` | Directory and SFTP targets. A restore or an import ends with an internal restart: the container exits and the engine's restart policy starts it again. Use `--restart=always` (or `Restart=always`). See [Backup, restore and import](restore-backup.md). |
| Firmware of HmIP **devices** (over-the-air updates) | Works. It runs inside `HMIPServer.jar` and is driven from Homematic Manager or the system's own firmware pages. Downloads need outbound HTTPS. Files are deployed to `/data/etc/config/firmware`, the directory HMIPServer reads. |
| Classic RPC (ports 2001, 2010, 9292, no login) | Off by default. Turn it on with `OPENCCU_CLASSIC_RPC=on` for classic `hm-rpc` instances; they get no device names. It has no login, so never publish its ports ([Networking](networking.md#classic-rpc)). |
| Login | On by default. `OPENCCU_AUTH=off` removes the login for the web UI and the APIs together; use it only on a trusted network. The variable decides at every start, in both directions (see "No login" below). All variables: [Environment variables](environment-variables.md). |
## After importing an OpenCCU backup

The import takes the radio data (paired devices, keys, the radio module's identity) and, from the backup's ReGa database, the
names, rooms and functions of devices and channels. Two things follow from how openccu-lite handles them (the same on the
appliance, and subject to change in a later openccu-lite version):

* A device or channel that still has the CCU's default name (type and address) and is in no room or function is not imported
  into openccu-lite's metadata. It works, and the Homematic Manager lists and configures it, but it does not appear on the
  Control tab, not even under unassigned channels, until it gets a name or an assignment.
* Control shows channels. Assign rooms and functions to a device's channels, not to the device itself: in the Homematic
  Manager select the channel rows, or use the assignment dialog on a tile in Control. A room set on the device row in the
  Manager is stored on the device and does not show in Control.

Devices are configured (parameters, direct links, device pairing, firmware) in the Homematic Manager, not on the Control tab. Open it
at `/addons/hmm/` or from the web UI's Addons tab.

## What is disabled
| Area | Why |
| --- | --- |
| Firewall manager (iptables) | The host and the engine's published ports are the firewall. |
| Network settings: IPv4/IPv6, DHCP, DNS, host name, Wi-Fi | The engine owns the network. Reading stays available. |
| Backup targets over NFS, CIFS/SMB and network shares | Mounting needs root. Use a volume or bind mount. Directory and SFTP targets work. The cloud sync add-on is not available. |
| Clock and NTP settings, time zone | The host owns the clock. |
| SSH server settings, root password, authorized keys | There is no sshd. Use `podman exec` or `docker exec`. |
| Hardware pages: LED, buttons, HDMI, bootloader and EEPROM, voltage, throttling, S.M.A.R.T., kernel log | The container has no such hardware or privileges. |
| USB storage mount, format, eject | Use volumes. |
| System update of the appliance (a new openccu-lite version through the UI, recovery system) | The image is replaced, not updated in place. |
| Firmware of the **radio module** (coprocessor flashing, `radio/firmware/*`, LED module) | Not done by the container. The radio bridge only passes bytes between the module and HMIPServer; flashing needs the module's bootloader and its own protocol, and a failed flash can leave the module unusable. The module keeps the firmware it has. To update it, attach the module to OpenCCU or openccu-lite on a host (bare metal or the OpenCCU container), update it there, and move it back. |
| Journal and boot timeline pages | Logs go to stdout and stderr. |
| Add-on manager, add-on users and profiles | Not supported. It needs root for users and confinement. Homematic Manager is the only add-on, bundled in the image and listed read-only in the Addons tab. Install, update, uninstall, switch off and on, restart through the add-on manager, the catalogue and the upload answer 501 "not available in a container", and the web UI's Manage addons page and catalogue are not offered. |
| Status LED controller, watchdog, irqbalance, psplash, Wi-Fi, chrony, syslog forwarder | Appliance services, not started. |
| Tcl scripts and `tclsh` (ReGa, `triggerAlarm.tcl`, `updateAddonConfig.tcl`) | Not in the image. openccu-lite dropped ReGa, and the two scripts belong to ReGa and the add-on manager. |
| Reboot and halt buttons and routes | The engine's restart policy and `stop` do this. |
| Factory reset | Delete the `/data` volume and start again. An OpenCCU import needs a system without paired devices, and an empty volume is that. |
| HTTPS: certificates (self-signed, upload, CSR, ACME), HTTPS redirect, HSTS, the TLS port | A reverse proxy terminates TLS. The container serves plain HTTP on one port. `OPENCCU_HTTPS_PORT` is ignored. |
| BidCos-Wired, GPIO radio modules | Not supported. `hs485d` is in the image but not started. |
| BidCos-RF | Only on a module shared with HmIP (`OPENCCU_RADIO_MODE=shared`, one interface, see [radio](radio.md#sharing-the-module-between-bidcos-rf-and-hmip)). By default the container runs HmIP only and `rfd` stays down. |
## Two kinds of firmware
| | Radio module (coprocessor) | Devices (HmIP) |
| --- | --- | --- |
| What | The firmware inside the HB-RF-USB-2 or RPI-RF-MOD. | The firmware of thermostats, switches and sensors. |
| In the container | Not updated (see above). | Works. |
| Where it lives | `/firmware/RPI-RF-MOD`, `/firmware/HmIP-RFUSB`, `coprocessor_update.eq3` in the image; the container does not flash it. | Inside `HMIPServer.jar`. No device `.eq3` files are in the image; they are downloaded or uploaded. |
The `/firmware` directory of the image is complete. It also holds the `rftypes` and `hs485types` device description trees and the
firmware of the LAN gateways and Wired devices.
## Consequences of plain HTTP only
* **ioBroker `hm-rpc`** connects over the container network with "Use https" off, so the token travels unencrypted on that
  private network.
* **Client registration** requires the request to come from the system's local networks. The container network's range is
  accepted without a setting. `OPENCCU_LOCAL_NETWORKS` replaces the list; a request from another range gets 403. Behind a reverse
  proxy the address that registration sees is the proxy's, so every client of the proxy counts as local. Do not proxy the
  registration path, or set `OPENCCU_LOCAL_NETWORKS`. Details: [Networking](networking.md#client-registration).
* **No login** (`OPENCCU_AUTH=off`): requests without credentials are the administrator, and existing tokens keep working. Anyone
  who reaches the web port controls the system. In the web UI you are the administrator without signing in, and the
  Homematic Manager at `/addons/hmm/` works with full access. A script that calls lite-rpc methods needs either a token or the
  header `X-Occulite-Request: 1`; a call with neither is still refused (protection against other websites).
  * **The variable decides at every start.** `OPENCCU_AUTH` unset or `on` means the login is on, `off` means it is off, whatever an
    earlier start did. Switching is a start of the container (recreate it with the other value).
  * **Switching off** changes nothing on `/data`: accounts, passwords, passkeys and API tokens stay and are not used while the
    login is off (a token still works, as the administrator). The setup page does not appear, so no account is created.
  * **Switching back on** restores the login with the accounts that exist. A setting `auth.mode: off` in `occulited.json`
    (made on the Security page, or by an earlier image) is replaced by `local` at that start and the file is saved. With no
    account yet, the page asks for the first administrator as on a new system. The Manager waits for that account and then
    gets its own token.
* **Web UI behind a proxy**: login works through a proxy, and a forged `X-Forwarded-For` is ignored. The session cookie is not
  marked `Secure` and the WebAuthn origin is checked as `http://`, because the image's lighttpd replaces the proxy's
  `X-Forwarded-Proto`. Passkeys behind a TLS proxy therefore fail. `auth.trusted_proxies` applies to the login throttle only.
* Do not expose the HTTP port beyond a trusted network without a proxy that adds TLS and access control. The classic RPC ports
  have no login and must not be published.
