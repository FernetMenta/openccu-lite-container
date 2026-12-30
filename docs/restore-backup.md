# Backup, restore and import
**Short version:** make backups on the web UI's **Backup** page and keep the `.sbk` file outside the container. A backup of this
container is restored on the same page. A backup of an OpenCCU, RaspberryMatic or CCU3 is imported on a system that has no paired
devices yet, which is what a new, empty `/data` volume is. Restore and import end with a restart of the container, so the container
needs `--restart=always` (Quadlet: `Restart=always`).
## Backup
* **Download:** on the Backup page, prepare a backup and download it. The file is a standard `.sbk`, like the one of a CCU.
* **Targets:** the page can also write backups on a schedule to a target directory or an SFTP server. Mount a volume or a host
  directory for a directory target, and keep it outside `/data/tmp`. NFS, CIFS/SMB and other network shares need mounts that the
  container cannot make; mount them on the host and bind the directory in.
* **What it holds:** all of `/data` except `/data/tmp`, see [Volumes](volumes.md#what-the-backup-holds). Logs are not in it.
* The file contains the keys of your devices and your accounts. Store it like a password file.
`/data/tmp` is emptied at every start, so a file you left there is gone after the next restart.
## Restore a backup of this container
1. Start a container with an empty `/data` volume (or use the one you want to overwrite). Sign in, or create the first administrator.
2. On the Backup page choose *Restore or import a backup* and select the `.sbk`. The page checks the file and tells you what it is.
3. Choose *Restore onto this system*, then *Restore and reboot*.
4. The container exits and the engine starts it again. At the start, before anything else, the container replaces the content of `/data`
   with the backup (log line `restore: done` in `/log/init`). The administrators and API tokens are those of the backup, so sign in
   again.
The restore replaces everything in `/data` except `/data/tmp`. The logs in `/log` are not touched. The file is limited by the free space
of the volume: the container refuses a backup that is larger than the free space.
To move to another host, restore the backup in a new container there. For a new image on the same host, [Upgrading](upgrading.md) needs
no restore.
## Import a backup of an OpenCCU, RaspberryMatic or CCU3
An import takes the radio data from a CCU backup. It is not a restore: the page says *Import into this system*.
**What it takes**
* The paired devices of the radio interfaces, with the radio identity and the keys.
* The names, rooms and functions from the backup's ReGa database.
* Options the page offers under *Also take from the backup*, for example the HB-RF-ETH's address. Settings that the container decides at
  every start do not depend on them: classic RPC follows `OPENCCU_CLASSIC_RPC`, the web port `OPENCCU_HTTP_PORT`.
**What it leaves behind**
* Programs, system variables and Homematic scripts of the ReGa. openccu-lite has no ReGa, and its add-on `Logic`, which imports them,
  needs the add-on manager that the container does not have.
* Add-ons (CUxD and others), the old web UI's users, the network, firewall, time and SSH settings, the certificate.
**Before you start**
1. **The system must have no paired devices.** The import takes over the radio identity, and devices paired earlier would be orphaned.
   A fresh `/data` volume is such a system. On a system with devices the page refuses the import. To start over, stop the container,
   delete the `/data` volume (this is the factory reset in a container; the `.sbk` and `/log` are not affected) and start again.
2. **Stop the old system.** One HmIP network can run on one system only. Free the radio module on the old host as well, see
   [Migrating from OpenCCU](migrating-from-openccu.md#free-the-radio-module).
3. **Use the same radio module if you can.** The HmIP identity is bound to the module. On another module HMIPServer moves it across at
   start (the adapter exchange), which needs the internet and eQ-3's key server unless the system uses the local key mode.
   [The openccu-lite guide](https://git.openccu-lite.de/openccu-lite/openccu-lite/src/branch/main/docs/switching.md) describes it.
4. **Find the BidCos security passphrase** while the old system is at hand, if the backup uses a non-default one. The import carries the
   key over; you need the passphrase later to change it.
**Steps**
1. Start the container with the radio module (`OPENCCU_RADIO`) and an empty `/data` volume, and create the first administrator.
2. Backup page, *Restore or import a backup*, select the `.sbk`. The panel *This file* says it is a backup of another system.
3. *Import into this system*, tick what you want under *Also take from the backup*, then *Import and reboot*.
4. The container exits and the engine starts it again. Check the devices in the Homematic Manager and in the web UI.
BidCos-RF devices of the backup are imported, but only run when the module serves BidCos-RF: `OPENCCU_RADIO_MODE=shared` and a module with
the DualCoPro firmware ([Radio module](radio.md#sharing-the-module-between-bidcos-rf-and-hmip)). Wired devices and GPIO modules are not
supported.
## After the import
Names and rooms come from the ReGa database, and openccu-lite treats them in a way that surprises users of a CCU: devices that still have
their default name and no room or function do not appear on the Control tab, and a room set on a device row does not show there. How
to see and assign them: [After importing an OpenCCU backup](container-mode-scope.md#after-importing-an-openccu-backup).
## The way back
* To undo an import, stop the container, delete the `/data` volume and start again, or restore the `.sbk` of the container that you made
  before. Keep the old system and its backup until the container has run for a while.
* Make a backup right after the first successful start, before you change much.
