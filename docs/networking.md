# Networking
**Short version:** run the container on a normal bridge network and publish one port, the web port (8080). Do not publish the classic
RPC ports. For HTTPS put a reverse proxy in front of the web port. Clients on the same container network (ioBroker, for example) need
no published port at all.
The container needs no macvlan network, no host network and no multicast. Everything it offers is plain TCP on the web port, and the
radio module is reached over USB (a device node) or over the network (an HB-RF-ETH, outbound UDP).
## Ports
| Port | In the container | What it is | Publish it? |
| --- | --- | --- | --- |
| 8080 (`OPENCCU_HTTP_PORT`) | listens | Web UI, APIs (lite-rpc, XML-RPC, metadata), Homematic Manager at `/addons/hmm/`. Plain HTTP | Only to a trusted network, or behind a reverse proxy that adds TLS |
| 2001, 2010, 9292 | listens while `OPENCCU_CLASSIC_RPC=on` | Classic RPC: BidCos-RF (2001, shared mode only), HmIP (2010), virtual devices (9292). No login | **Never** |
| 3008 (UDP) | outbound | HB-RF-ETH radio module (`OPENCCU_RADIO=eth:HOST[:PORT]`) | n/a |
Everything else (`occulited`, the Homematic Manager, `rfd`, HMIPServer) listens on `127.0.0.1` inside the container and is not
reachable from outside.
The container also makes outbound connections: HTTPS for device firmware downloads and for an OpenID Connect provider if you use one, and
to eQ-3's servers for the HmIP key exchange where the local key mode is not used.
## Classic RPC
Classic RPC is the interface that existing `hm-rpc` instances (daemon type `rfd`, `HMIP` and so on) use. It has no login and no
encryption. That is why it is on a separate port set that you do not publish: only containers on the same container network can reach
it. Everyone who reaches it can control every device.
* Leave `OPENCCU_CLASSIC_RPC=on` while existing classic instances still run. Switch it off when all clients use the openccu-lite
  daemon type of `hm-rpc` (see [Migrating from OpenCCU](migrating-from-openccu.md#iobroker)). With `off`, only port 8080 is open.
* A classic client needs a callback: the container connects back to the client's address. Both must be able to reach each other, so
  put the client on the same container network. A client behind a firewall or a different subnet cannot use classic RPC. Use the
  openccu-lite daemon type there, which needs no callback.
## Client registration
A program that wants to use the APIs (ioBroker `hm-rpc`, the Homematic Manager on another host, your own scripts) registers itself: it
asks for an API token, gets a six-digit code, and an administrator approves that code on the **Status** page of the web UI. This is
**client registration**. It does not pair devices; pairing is only for Homematic devices.
Rules:
* The request must come from a local network. Without `OPENCCU_LOCAL_NETWORKS` that means the private ranges 10.0.0.0/8, 172.16.0.0/12,
  192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 and the container's own networks. A request from any other address gets 403.
* **Another subnet** (for example ioBroker in a DMZ or on another VLAN): if its address is in a private range, it works as it is. If
  it is a public range, set `OPENCCU_LOCAL_NETWORKS` to include it, for example `OPENCCU_LOCAL_NETWORKS=192.168.0.0/16,203.0.113.0/24`.
  The variable replaces the automatic list, so repeat the ranges you still need. Only the registration request is limited by it; once
  a client has a token, it can connect from anywhere that reaches the web port.
* The address that counts is the source address as the container sees it. Some engines replace it by the gateway address of the
  network when they forward a published port (rootless Podman with slirp4netns does, for example). If a registration from the right
  network is refused, check which address the container logs for the request, and add that network.
* The web UI's own login is separate. Only registration depends on the local networks.
On the openccu-lite side, registration must be allowed: **System, Remote access, Allow programs to ask for access** (on by default).
## Reverse proxy and TLS
The container does no TLS and holds no certificate. Put a reverse proxy in front of the web port and publish the proxy's HTTPS port
instead of 8080.
What the proxy has to do:
* Forward to `http://<container>:8080`, with WebSocket upgrade enabled. The web UI keeps a long-lived event stream.
* Not limit the size of request bodies and not time out slow uploads. A backup upload (restore or import) can be several gigabytes.
* Forward `X-Forwarded-For` as usual. The container ignores a forged one.
Example for nginx:
```nginx
location / {
    proxy_pass http://openccu:8080;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $connection_upgrade;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    client_max_body_size 0;
    proxy_read_timeout 1h;
    proxy_request_buffering off;
}
```
(`$connection_upgrade` comes from a `map` of `$http_upgrade`, as in the nginx documentation for WebSocket.)
What works behind the proxy:
* The web UI, the login with a password, API tokens, the Homematic Manager at `/addons/hmm/` and client registration.
* `hm-rpc` through the proxy: use the proxy's host name, port 443 and "Use https" on.
What does not:
* **Passkeys.** The container's lighttpd replaces the proxy's `X-Forwarded-Proto` with `http`, so the web UI marks the session cookie as
  not secure and checks the WebAuthn origin as `http://`. Use a password login. OpenID Connect is not affected by this.
* **Client registration is accepted from everyone who reaches the proxy** when the proxy is in a private range: the container sees the
  proxy's address, which counts as local. An administrator still has to approve every code, but you may not want requests from the whole
  network. Either block `/api/auth/v1/pairing/request` at the proxy and register clients directly on port 8080, or set
  `OPENCCU_LOCAL_NETWORKS` to a range that does not include the proxy.
Without a proxy, publish port 8080 only on a trusted network (`-p 192.168.1.10:8080:8080`). Never expose it to the internet.
## Bridge network, step by step
```sh
podman network create openccu
podman run -d --name openccu --network openccu ... -p 8080:8080 ghcr.io/<owner>/<repository>:<version>
# ioBroker on the same network reaches it as http://openccu:8080 without a published port
podman run -d --name iobroker --network openccu ...
```
Name resolution between containers needs a user-defined network (`podman network create`, a Compose network). The default Podman
network has no DNS. Complete files: [examples/](examples/README.md).
