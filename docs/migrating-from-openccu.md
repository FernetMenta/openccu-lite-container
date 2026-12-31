# Migrating from OpenCCU
**Short version:** the move from an OpenCCU, RaspberryMatic or CCU3 follows openccu-lite's own guide. This page lists only what is
different when openccu-lite runs in this container.
openccu-lite's guides (they describe the backup, the import, what is taken over and what is not, the key handling and the way back):
* [Switching between OpenCCU (or a CCU3) and openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite/src/branch/main/docs/switching.md)
* [ioBroker: moving from a CCU3 or OpenCCU to openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite/src/branch/main/docs/iobroker.md)
Read them first. Where they say "update over the existing system", the container always takes the other way that they describe: a new
installation with an import of the old system's backup.
## Order of work
1. Make a backup (`.sbk`) on the old system, and keep it. Find the BidCos security passphrase if you set one.
2. Start the container with an empty `/data` volume, without a radio module (`OPENCCU_RADIO=none`), and import the backup.
   Check that the devices and names are there. Nothing touches the old system yet.
3. Stop the old system, free the radio module, start the container with the module.
## Free the radio module
One radio module serves one system. On the old host, stop OpenCCU, piVCCU or whatever uses the module, and make sure that no kernel driver
holds the device. The bridge in the container detaches a driver that holds the module (and logs it), but the driver binds again
at every re-plug.
The kernel modules of OpenCCU and piVCCU (`hb_rf_usb_2`, and `eq3_char_loop` behind it) and the serial driver `cp210x` bind the
HB-RF-USB-2. Look at which driver has it, and unbind the interface:
```sh
lsusb -d 10c4:8c07                              # bus and device number of the module
ls /sys/bus/usb/drivers/hb_rf_usb_2/            # bound interfaces, for example 3-1.4:1.0
echo 3-1.4:1.0 | sudo tee /sys/bus/usb/drivers/hb_rf_usb_2/unbind
```
To keep the driver away after a re-plug or a reboot, remove the module (`sudo modprobe -r hb_rf_usb_2`) and keep it from loading
(`blacklist hb_rf_usb_2` in a file in `/etc/modprobe.d/`). Do the same for `cp210x` only if no other device on the host needs it. A radio
module on the GPIO pin header (RPI-RF-MOD without the USB board) is not supported. The HB-RF-ETH needs none of this: the container
connects to it over the network, and the old system must stop using it (let only one system use the box).
## Pass the device
The container needs the module's USB node and read and write access for its uid. Install the udev rule from [USB module](radio.md#the-udev-rule)
once, pass its symlink and set `OPENCCU_RADIO=usb:10c4:8c07`:
```sh
--device /dev/openccu-radio:/dev/bus/usb/099/001 -e OPENCCU_RADIO=usb:10c4:8c07
```
The symlink follows the module when it is plugged in again; [After a re-plug](radio.md#after-a-re-plug) says how the container follows it.
## Import the backup
Import the `.sbk` of the old system into an empty system, as in [Backup, restore and import](restore-backup.md#import-a-backup-of-an-openccu-raspberrymatic-or-ccu3).
The container takes the paired devices, the keys, the radio identity, and the names, rooms and functions. Programs and system variables of
the ReGa are not taken (the `Logic` add-on is not available in the container). Check
[After importing an OpenCCU backup](container-mode-scope.md#after-importing-an-openccu-backup) for names and rooms.
## Keep the old system as the way back
Do not delete the old system or its backup. Stop it, or stop the container and give the radio module back:
1. Stop the container (`podman stop openccu`).
2. On the old host, bind the driver again (`echo 3-1.4:1.0 | sudo tee /sys/bus/usb/drivers/hb_rf_usb_2/bind`, or `sudo modprobe hb_rf_usb_2`
   and remove the blacklist) and start the old system.
3. The devices stay paired to the module, so they work again with the old system. Changes made while the container ran (new devices, new
   keys) are not in the old system.
Never run both systems on the same module at once.
## ioBroker
The `hm-rpc` instances can reach the container in two ways. Convert the existing instances; do not create new ones, because a new instance
number changes every object id.
**Classic RPC (no change for the instance).** `OPENCCU_CLASSIC_RPC` is `off` by default; set it to `on` for this. The instance keeps its daemon type and connects to
the ports 2001 (BidCos-RF), 2010 (HmIP) and 9292 (virtual devices) of the container. This works only for an ioBroker on the same
container network, because the ports are never published and the container calls back to the instance. Classic RPC carries no names:
on a CCU they come from its ReGa (through the `hm-rega` adapter), and openccu-lite has no ReGa. Devices and channels therefore get no
names in ioBroker, and `hm-rega` does not work with the container. Use the openccu-lite daemon type instead.
**The openccu-lite daemon type (recommended).** Set the daemon of each instance to *openccu-lite* (`hm-rpc` 4.3.0 or later), as in
openccu-lite's [ioBroker guide](https://git.openccu-lite.de/openccu-lite/openccu-lite/src/branch/main/docs/iobroker.md). Differences for
the container:
* **Use https** stays off: the container serves plain HTTP. If you use a reverse proxy with TLS, use the proxy's host and port instead and
  switch it on.
* **Port:** the web port of the container (default 8080), or the published port. The guide's default of 443 does not apply.
* **Address:** the container's name on the shared network, or the host's address with the published port. There is no callback, so
  ioBroker may be on another subnet or behind a firewall.
* Client registration (the **Pair** button of the instance) must come from a local network, see
  [Networking](networking.md#client-registration). For ioBroker in another subnet with a public range, set `OPENCCU_LOCAL_NETWORKS`.
