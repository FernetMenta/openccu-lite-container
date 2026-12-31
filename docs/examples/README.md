# Examples
Ready-to-use deployment files. Each one runs the container with the settings the [documentation](../README.md) recommends: user 1000, all capabilities dropped,
named volumes for `/data` and `/log`, port 8080 published, classic RPC (2001, 2010, 9292) never published, and a restart policy
(a restore, import or USB re-plug ends the container on purpose, see [Restoring a backup](../restore-backup.md)).

| File | For |
| --- | --- |
| [`podman-quadlet-rootful.kube`](podman-quadlet-rootful.kube) with [`pod.yaml`](pod.yaml) | Rootful Podman under systemd, a Quadlet `.kube` unit that plays a plain Kubernetes pod |
| [`podman-quadlet-rootless.container`](podman-quadlet-rootless.container) | Rootless Podman, a Quadlet `.container` unit in your user session |
| [`docker-compose.yml`](docker-compose.yml) | Docker Compose, or Podman with a compose provider |

All files start without a radio module (`OPENCCU_RADIO=none`). The lines for a module are commented out and explained in the file.
Every file uses `ghcr.io/fernetmenta/openccu-lite-container:3.1.0`. Change the tag to the release you want; the immutable `<version>-r<n>` tag pins one exact build ([image tags](../upgrading.md#the-image-tags)). The first log line of the container names the tag.

## Rootful Podman, Quadlet `.kube` and pod YAML
Copy both files to `/etc/containers/systemd/` (the pod YAML as `openccu-pod.yaml`), create the network once, then start the unit. The commands are at
the top of the `.kube` file.

* The pod YAML is plain Kubernetes: `runAsUser`/`runAsGroup` 1000, `capabilities: drop: [ALL]`, two PersistentVolumeClaims (named Podman volumes) for `/data` and `/log`, and the web port.
* The real-time limits are in the `[Service]` section of the `.kube` file: `LimitRTPRIO=10` and `LimitNICE=40`. The container inherits them, see [Process priority](../priority.md).
  `OPENCCU_RADIO_MODE=shared` needs them.
* `Network=openccu` puts the pod on a user-defined network. The default Podman network has no name resolution, see [Networking](../networking.md#bridge-network-step-by-step).
  An ioBroker on the same network reaches the CCU as `http://openccu:8080`.
* Radio module: uncomment the `OPENCCU_RADIO` value, the `radio` volume mount and the `radio` volume (a `hostPath` of type `CharDevice` on `/dev/openccu-radio`), and set `supplementalGroups` to the numeric group of the udev rule. See [Radio module](../radio.md#usb-module).
* Without systemd you can run `sudo podman kube play pod.yaml`. The pod then has no real-time limits.

## Rootless Podman, Quadlet `.container`
Copy the file to `~/.config/containers/systemd/openccu.container`, run `systemctl --user daemon-reload` and start `openccu.service`. Run `loginctl enable-linger` to keep it running without a login.

* Open the web UI with the host's address or `http://127.0.0.1:8080`. With rootless Podman (pasta networking) `http://localhost:8080` may resolve to the IPv6 loopback address and get a connection reset.
* Rootless Podman maps uid 1000 in the container to a subordinate uid on the host. Named volumes work as they are. For bind mounts see [Volumes](../volumes.md#the-user).
* Real-time limits are `Ulimit=` lines in a `.container` unit. They fail if the hard limit of your user is below 10, see [Process priority](../priority.md).
* Radio module: `AddDevice=/dev/openccu-radio:/dev/bus/usb/099/001`, and `GroupAdd=keep-groups` with your user in the group of the udev rule.

## Docker Compose
`docker compose up -d` starts it. The file uses a named network, so other services in the same file reach the CCU as `http://openccu:8080`.
For a radio module uncomment `devices`, `group_add` and, for the shared mode, `ulimits`.

## After a USB re-plug
The container ends and the engine creates it again with the new node, see [Radio module](../radio.md#after-a-re-plug). That needs the restart policy of these files.
