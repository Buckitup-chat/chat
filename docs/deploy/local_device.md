# Running a BuckitUp server on a local device

A small computer at a venue or an office (a Raspberry Pi 4 or 5, or any
arm64 / x86_64 box) runs the whole server: the web app at
`https://<domain>/app/`, sync, files and the TURN relay. It has its own domain
and a publicly trusted certificate. Clients reach it over the local network,
and after the build it keeps working without internet.

There are two ways to build it, both run on a Raspberry Pi
([reference runs](#reference-runs)):

- **Debian with nginx** (sections 3–10): the server is a release on a general
  purpose OS, behind nginx, as a systemd service.
- **Nerves firmware** from [`platform`](https://github.com/Buckitup-chat/platform):
  the whole device is one image on a microSD card, with its own PostgreSQL,
  Wi-Fi access point and DNS. See [Nerves firmware](#nerves-firmware-platform).

Sections 1 and 2 (name resolution, certificate) apply to both. The Debian
scheme:

```
client ──LAN / the device's Wi-Fi──► device
                                       nginx :443 (certificate of <domain>)
                                         └─► BuckitUp release :4000 (loopback only)
                                               ├─ PostgreSQL (loopback, logical replication)
                                               └─ CubDB files (working directory)
                                       TURN: udp 3478, relay udp 49152–50175
```

## Requirements

- **64-bit OS with OpenSSL 3.5 or newer** for the Debian scheme, e.g.
  Debian 13 (Trixie) or Raspberry Pi OS based on it. The Nerves system brings
  its own. The server signs with ML-DSA-87 and encapsulates
  with ML-KEM-1024 through Erlang's `crypto`, which only has them over
  OpenSSL 3.5+. Debian 12 (Bookworm) is too old.
- **4 GB RAM** for running the server. The web app's build needs more: RAM plus
  disk swap should reach about 8 GB while building. zram does not count, as it
  is compressed RAM and not extra memory.
- **32 GB storage or more, preferably an SSD.** On a microSD card, building,
  swapping and the database are slow and wear the card.
- **Internet during the build.**
- **A domain**, e.g. `chat.example.org`. **Choose it once.** The server's
  identity (`device_id` is `Server_<domain with dots as underscores>`) and every
  user's passkey are bound to it. Another domain means a new server from
  scratch.
- **Write access to the domain's DNS**, once, for the records below.

## 1. Name resolution

The domain points to the device's **local** address, e.g. `192.168.50.1`.

- **Public DNS:** an A record `<domain>` → the local address. A private
  address in public DNS is intentional: clients that use their own resolver
  still find the device.
- **Local DNS**, if the device runs the network's DHCP/DNS (an access point):
  answer the domain itself. With NetworkManager's shared mode, add
  `address=/<domain>/<address>` to a file in
  `/etc/NetworkManager/dnsmasq-shared.d/`.
- **The device itself:** add `<address> <domain>` to `/etc/hosts`.

Two cases where a client still does not get through:

- **A VPN on the phone.** The name resolves to the local address, but the
  traffic goes into the tunnel. Turning the VPN off fixes it. Tell users this
  wherever they first open the app.
- **Routers with DNS rebinding protection** drop public answers that point to
  private addresses. On such a network, local DNS is needed.

## 2. Certificate: Let's Encrypt over DNS-01

Let's Encrypt cannot reach a private address over HTTP, so ownership is
proven with a TXT record (DNS-01). The device must then renew the certificate
on its own: public certificates are short-lived, and their maximum lifetime
keeps shrinking. A certificate you bought also works, but you have to replace
it by hand before it expires.

### A delegated zone for the challenge

The device needs API access to some DNS zone to write the TXT record. It
should not have access to the main domain. Instead, a **subdomain of the main
domain is delegated to a DNS provider with an API**, and each server's
challenge name is a CNAME into that subdomain. This was tested with
[deSEC](https://desec.io), which is free.

1. At the provider, create the zone `acme.<main domain>`, e.g.
   `acme.example.org`, and an API token for it.
2. At the main domain's registrar:
   - **NS** records for host `acme`: the provider's name servers (for deSEC,
     `ns1.desec.io` and `ns2.desec.org`);
   - a **CNAME** for host `_acme-challenge.<server label>` (for
     `chat.example.org`, `_acme-challenge.chat`) pointing to
     `_acme-challenge.acme.example.org.`
3. Issue with acme.sh's challenge alias:
   `--dns dns_desec --challenge-alias acme.example.org`, with `DEDYN_TOKEN` in
   the environment.

The registrar's zone is touched once per server. Mail and other records stay
as they are. One `acme.` zone serves every server on subdomains of the main
domain.

deSEC limits that affect this setup:

- Registration under `dedyn.io` is suspended, so use your own subdomain as
  above.
- A new account may hold only one zone that is not delegated to deSEC. Do not
  use that slot on the main domain itself.
- The default token cannot delete zones. Delete them in the web interface.
- If acme.sh says `invalid domain`, the zone is not in the token's account.

### acme.sh settings

| Setting | Why |
|---|---|
| `--keylength ec-384` | acme.sh 3.1.8 refuses `ec-256` without `--force`. Never add `--force` to the real issue: every rerun would then issue a new certificate (rate limits), and exit code 2 ("still valid") would be lost. |
| `--dnssleep 120` | Let's Encrypt validates from several network perspectives. acme.sh's own check through a public resolver sees one node of an anycast DNS while others may not have the record yet, which fails intermittently with `During secondary validation: DNS problem: NXDOMAIN`. A fixed wait avoids that. It is saved per domain (`Le_DNSSleep`), so `acme.sh --cron` renewals wait too. |
| `--server letsencrypt_test` first, in its own `--config-home` | A test certificate from the staging CA proves the DNS access without spending the real limits. Run it before hours of building. Give it a separate config home and delete that afterwards: acme.sh saves the CA per domain, and in a shared home the real `--issue` would skip with exit 2 and leave the untrusted test certificate in place, renewed from staging too. |

Install the certificate with `--install-cert … --ecc` into files nginx reads,
with `--reloadcmd "systemctl reload nginx"`. A daily systemd timer running
`acme.sh --cron` renews it when due and reloads nginx without downtime.

### Rate limits

Let's Encrypt issues at most **50 new certificates per registered domain per
week**, shared by all its subdomains. Renewals do not count. If something else
issues many certificates under the same domain (hosting, preview deploys), a
new device has to compete for the same 50 slots each week. The error is
`rateLimited: too many certificates (50) already issued … retry after <time>`,
and the freed slot may be taken again within minutes.

- See who issues them in the Certificate Transparency log, e.g.
  [crt.sh](https://crt.sh).
- Put devices under a registered domain of their own, or ask Let's Encrypt to
  raise the limit.
- As a stopgap, retry right after the `retry after` time in the error.

## 3. Toolchain

Versions come from the repositories: Erlang and Elixir from `.tool-versions`
here, Node.js from `engines` in `chat-frontend/package.json` (22.14 or newer).

- **Erlang/OTP** built from source against the system OpenSSL. Build packages
  on Debian: `build-essential autoconf m4 libncurses-dev libssl-dev`. Configure
  with `--without-javac --without-wx --without-odbc`.
- **Elixir** and **Node.js** from their release archives.
- Verify every download against the publisher's SHA-256 list.

After building Erlang, check two things separately, so a broken `erl` is not
mistaken for an old OpenSSL:

```sh
erl -noshell -eval 'halt(0).'                       # 1. erl starts at all
erl -noshell -eval '
  S = crypto:supports(),
  true = lists:member(mldsa87, proplists:get_value(public_keys, S)),
  true = lists:member(mlkem1024, proplists:get_value(kems, S)),
  halt(0).'                                         # 2. the algorithms are there
```

**Run build commands from a directory the build user can read.** `erl`
started in an unreadable working directory crashes at boot with
`Kernel pid terminated (logger) ({badarg,[{persistent_term,get,[code_server]…`.
This happens easily with `runuser`/`sudo -u`, which keep the caller's working
directory, e.g. a home directory with mode `700`. `cd /` first. The same
applies to mix and npm.

## 4. PostgreSQL

Use PostgreSQL 18, as in CI (on Debian, from the PostgreSQL project's apt
repository), listening on loopback. Electric reads changes by logical
replication:

```ini
# /etc/postgresql/18/main/conf.d/buckitup.conf
wal_level = logical
max_replication_slots = 10
max_wal_senders = 10
# The replication slot keeps WAL while the server is down; cap it.
max_slot_wal_keep_size = 2GB
```

The server's role is a superuser, as in our own deployments, because it runs
migrations and creates the replication slot. Its database belongs to it.

## 5. Build

Run as an unprivileged user (e.g. `buckitup`), with the checkouts under e.g.
`/opt/buckitup/src/{chat,chat-frontend}`. Root starts the build and passes
the secrets into its environment, e.g.
`cd / && runuser -u buckitup -- env SECRET_KEY_BASE="$(cat /etc/buckitup/secret_key_base)" … bash build.sh`.

**Nothing named `cert/` next to the `chat` checkout.** `config/prod.exs`
looks for `<parent of chat>/cert/<domain>/`. If it is there, the server opens
ports 80 and 443 itself. In this scheme TLS belongs to nginx.

Generate the secrets once on the device and keep them, readable only by root
(e.g. `/etc/buckitup/secret_key_base` and `/etc/buckitup/db_password`, mode
`600`). A new `SECRET_KEY_BASE` signs everyone out.

```sh
# Web app: DOMAIN sets its API base (https://<domain>) and its path (/app/).
cd /opt/buckitup/src/chat-frontend
npm ci --legacy-peer-deps --no-audit --no-fund
DOMAIN=chat.example.org npm run build

# Server release. config/prod.exs is evaluated at build time and bakes in
# DOMAIN (URL host, check_origin, device_id), PORT and SECRET_KEY_BASE.
cd /opt/buckitup/src/chat
export MIX_ENV=prod DOMAIN=chat.example.org PORT=4000
# From root's environment (above). An empty value would be baked in silently.
: "${SECRET_KEY_BASE:?}" "${DATABASE_URL:?}"
mix local.hex --force --if-missing
mix local.rebar --force --if-missing
mix deps.get --only prod
mix compile
mix assets.setup
mix assets.deploy
rm -rf priv/static/app && cp -r ../chat-frontend/dist priv/static/app
mix release --overwrite
```

Copy `_build/prod/rel/chat` to a versioned directory, e.g.
`/opt/buckitup/releases/<vsn>`, and point a `current` symlink at it. The
release holds `SECRET_KEY_BASE` in `releases/<vsn>/sys.config`, so make it
unreadable to others (`chown -R root:buckitup`, `chmod -R o-rwx`).

## 6. Service

`config/runtime.exs` requires `DATABASE_URL` and `SECRET_KEY_BASE` at start.
The domain, the port and the endpoint's `SECRET_KEY_BASE` are the ones baked
in at build time: changing them means a rebuild.

```ini
# /etc/buckitup/chat.env (root:buckitup, 640)
DATABASE_URL=ecto://buckitup:<password>@127.0.0.1:5432/buckitup
SECRET_KEY_BASE=<the same value as in the build>
# Where the TURN relay is advertised: the device's local address.
TURN_PUBLIC_IP=192.168.50.1
# The release writes its boot-time config here; its own folder is read-only.
RELEASE_TMP=/var/lib/buckitup/tmp
```

```ini
# /etc/systemd/system/buckitup.service
[Unit]
Description=BuckitUp server
After=network-online.target postgresql.service
Wants=network-online.target postgresql.service

[Service]
User=buckitup
Group=buckitup
# CubDB files live under priv/ of this directory (paths are relative).
WorkingDirectory=/var/lib/buckitup/data
Environment=HOME=/var/lib/buckitup
EnvironmentFile=/etc/buckitup/chat.env
ExecStart=/opt/buckitup/current/bin/chat start
ExecStop=/opt/buckitup/current/bin/chat stop
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
```

The server listens on all interfaces, and so do Erlang's epmd (TCP 4369) and
the node's distribution port. Close everything inbound from the clients'
network except:

- TCP 443 (nginx);
- TCP and UDP 3478, and UDP 49152–50175 (TURN: the server advertises both
  transports);
- DHCP and DNS, if the device runs the network.

Port 4000 and 4369 in particular must not be reachable. Allow SSH only from
the administrator's side.

## 7. nginx

Only what clients use reaches the server. The server's debug and maintenance
pages (`/dashboard`, `/log`, `/db_log`, `/data_keys`, `/reset`,
`/naive_api_console` and others) stay inside the device.

```nginx
# /etc/nginx/sites-available/buckitup
map $http_upgrade $connection_upgrade {
	default upgrade;
	''      close;
}

server {
	listen 443 ssl default_server;
	http2 on;
	server_name chat.example.org;

	ssl_certificate     /etc/buckitup/tls/fullchain.pem;
	ssl_certificate_key /etc/buckitup/tls/key.pem;
	ssl_protocols TLSv1.2 TLSv1.3;

	# File chunks are up to 5 MB; ingest bodies carrying them about 5.5 MB.
	client_max_body_size 16m;

	proxy_http_version 1.1;
	proxy_set_header Host $host;
	proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
	proxy_set_header X-Forwarded-Proto https;

	location = / {
		return 302 /app/;
	}

	# The web app.
	location /app {
		proxy_pass http://127.0.0.1:4000;
	}

	# The web app's index.html loads this by the site root: the WebAuthn
	# library's Vite plugin ignores the /app/ base. It defines window.sodium;
	# without it the app stops at start with "sodium is not defined".
	location = /walc-external-bundle.js {
		proxy_pass http://127.0.0.1:4000;
	}

	# Sync long-polls (~20 s) and file chunks: no buffering, no cache.
	location /electric/v1/ {
		proxy_pass http://127.0.0.1:4000;
		proxy_buffering off;
		proxy_request_buffering off;
		proxy_cache off;
		proxy_read_timeout 120s;
		proxy_send_timeout 120s;
	}

	# Device-link relay (WebSocket).
	location /webrtc-socket/ {
		proxy_pass http://127.0.0.1:4000;
		proxy_set_header Upgrade $http_upgrade;
		proxy_set_header Connection "upgrade";
		proxy_read_timeout 3600s;
	}

	# The LiveView interface, where the device's admin pages are today
	# (/trusted), with the LiveView socket (/live) and its static files.
	location ~ ^/(trusted|live|assets|fonts|images|get/(file|image|zip)|upload_chunk)(/|$) {
		proxy_pass http://127.0.0.1:4000;
		proxy_set_header Upgrade $http_upgrade;
		proxy_set_header Connection $connection_upgrade;
		proxy_read_timeout 3600s;
	}

	# The table viewers (/electric/*) show every table without signing in:
	# the owner's password. /electric/v1/ above is a longer prefix and stays
	# open to the app.
	location /electric {
		auth_basic "BuckitUp admin";
		auth_basic_user_file /etc/nginx/buckitup-admin.htpasswd;
		proxy_pass http://127.0.0.1:4000;
	}

	location / {
		return 404;
	}
}
```

Notes:

- The regex is anchored at `/`, so the web app's own `/app/assets/` does not
  match it.
- `/live` is open, but joining the `/electric` LiveViews through it needs the
  signed session token from their HTML, which is behind the password. The
  token is signed with `SECRET_KEY_BASE`, which is why it must be the device's
  own secret.
- Until the password file exists, nginx answers `/electric` with 500, which
  keeps the pages closed.
- The owner sets the password, e.g. with `openssl passwd -apr1` (typed without
  echo), into a file owned `root:www-data` with mode `640`. Then reload nginx.
- Routes used by other features (`/r/`, `/recovery`, `/admin/firmware`, …)
  are not exposed here. Add them if the device serves those features.

## 8. Owner

**The first account created on the server becomes its owner, for good**
(`Chat.Pq.OwnerBootstrap`). Create it right after the first start, before
anyone else can reach the server:

```sh
curl -s http://127.0.0.1:4000/electric/v1/device_identity
# "admin" holds the owner's user_hash once there is one; null before.
```

## 9. Checks

On the device:

```sh
curl -s http://127.0.0.1:4000/electric/v1/status            # contains "ready"
curl -s http://127.0.0.1:4000/electric/v1/device_identity   # device_id: Server_chat_example_org
R="--resolve chat.example.org:443:127.0.0.1"
curl -s -o /dev/null -w '%{http_code}\n' $R https://chat.example.org/app/                    # 200
curl -s -o /dev/null -w '%{http_code}\n' $R https://chat.example.org/walc-external-bundle.js # 200
curl -s -o /dev/null -w '%{http_code}\n' $R https://chat.example.org/dashboard               # 404
nginx -t
systemctl list-timers | grep -i cert       # the renewal timer is scheduled
```

From a client on the local network: `https://<domain>/app/` shows the sign-in
screen, not just the background.

## 10. Updates and backups

To update, check out the new commits and rebuild: the web app, then the
release, then restart the service. Erlang is not rebuilt. Data, secrets and
the toolchain stay. Back up first:

```sh
sudo -u postgres pg_dump -Fc buckitup > buckitup-$(date +%F).dump
sudo tar -czf buckitup-files-$(date +%F).tgz -C /var/lib/buckitup data/priv
```

## Nerves firmware (`platform`)

`platform` builds a Nerves firmware for the `buckitup_rpi4` system
(Raspberry Pi 4). The image holds the OS, PostgreSQL, the chat release and the
web app. It boots from a microSD card and keeps its data on the card's data
partition, mounted at `/root`.

### What the device does

- **Wi-Fi (`wlan0`) is an access point** with DHCP for its clients. The
  defaults in `config/platform/target.exs` are SSID `BuckitUp.app`, WPA2
  password `buckitup` and address `192.168.25.1`. Change them there before
  building.
- **DNS.** The device answers `<domain>` with the access point's address and
  forwards other names to a public resolver. Clients on its Wi-Fi find the
  server without the public A record. Clients with their own resolver (Private
  DNS, DoH) still need it (section 1).
- **Ethernet (`eth0`)** connects to the local network. In the internet profile,
  the device passes its Wi-Fi clients through to that network with NAT.
- **chat listens on port 80, and on 443 if a certificate is built in**
  ([Certificate](#certificate)). There is no proxy in front of it, so every
  chat route is reachable from the clients' network: the table viewers
  (`/electric/*`), which show every table without signing in, and the debug
  pages ([#826](https://github.com/Buckitup-chat/chat/issues/826)).
- **TURN** as in the Debian scheme: udp and tcp 3478, relay udp 49152–50175.

### Build host

- Linux (arm64 or x86_64) or macOS. A Raspberry Pi under Raspberry Pi OS can
  build its own firmware: the Nerves toolchain has an aarch64 Linux build.
  Plan for about 8 GB of free disk.
- **Erlang/OTP of the same version as the Nerves system.** `buckitup_rpi4`
  v1.33.0-b1 ships OTP 28.3. Elixir as `platform/mix.exs` requires (1.19+).
  Node.js as in section 3.
- `fwup` and `squashfs-tools`, and the `nerves_bootstrap` archive:
  `mix archive.install hex nerves_bootstrap`.
- **An SSH public key** in `~/.ssh/id_{rsa,ecdsa,ed25519}.pub`.
  `config/target.exs` refuses to build without one. The key is built into the
  firmware and is the only way to log in to the device.

Run long builds in `tmux`, as in the Debian scheme.

### Checkouts

`platform/mix.exs` takes `chat` and `pg_query` by relative path, so the
checkouts sit side by side:

```
<dir>/platform
<dir>/chat
<dir>/chat-frontend
<dir>/pg_query        # pg_query_ex at the version chat's mix.lock pins, with submodules
<dir>/cert/<domain>/  # optional, see Certificate
```

For `pg_query`, clone `electric-sql/pg_query_ex` at the tag of the version in
chat's `mix.lock` (`v0.9.0` at the time of writing), then run
`git submodule update --init --recursive`.

### Settings in `config/platform/target.exs`

- **`secret_key_base`** is a fixed value in the public repository. A firmware
  built without changing it signs sessions with a key anyone can read. Put the
  device's own value there before building, generated once and kept as in
  section 5.
- **`DOMAIN`** comes from the environment at build time. Without it the
  firmware is built for `demo.buckitup.org`. The domain is chosen once, as
  stated in [Requirements](#requirements).
- The access point settings described above.

### Certificate

`config/platform/target.exs` looks in `../cert/<domain>/` for three files.
`<domain with dots as underscores>` is written `<name>` below.

| File | What it holds | acme.sh option that writes it |
|---|---|---|
| `<name>.crt` | the certificate | `--cert-file` |
| `<name>.ca-bundle` | the intermediate chain | `--ca-file` |
| `priv.key` | the private key | `--key-file` |

When all three are present, they are copied into the firmware and chat serves
HTTPS on 443 itself. Otherwise the firmware serves HTTP only. The web app
needs HTTPS for passkeys, so a device without a certificate is reachable but
nobody can sign in.

**The device does not renew the certificate.** A Let's Encrypt certificate
lasts 90 days, and that lifetime keeps shrinking. Renew it on the build host
with section 2's setup, then rebuild the firmware and update the device before
the certificate expires.

### Build

Build in this order: the firmware takes the web app and chat's compiled static
files from the `chat` checkout.

```sh
# 1. Web app into chat's static files.
cd <dir>/chat-frontend
npm ci --legacy-peer-deps --no-audit --no-fund
DOMAIN=chat.example.org npm run build
rm -rf ../chat/priv/static/app && cp -r dist ../chat/priv/static/app

# 2. chat's own static files (the LiveView pages), built on the host.
#    A throwaway key: this host build is never run as a server. Remove the
#    host's compiled chat first, so the build does not mix it with a different
#    key.
cd <dir>/chat
rm -rf _build/prod/lib/chat
env MIX_TARGET=host MIX_ENV=prod SECRET_KEY_BASE="$(head -c 48 /dev/urandom | base64)" \
  sh -c 'mix deps.get && mix compile && mix assets.setup && mix assets.deploy'

# 3. Firmware.
cd <dir>/platform
export MIX_TARGET=buckitup_rpi4 MIX_ENV=prod DOMAIN=chat.example.org
mix deps.get
mix firmware      # _build/buckitup_rpi4_prod/nerves/images/platform.fw
```

The first `mix deps.get` for the target downloads the Nerves system and
toolchain artifacts. Once those and the dependencies are in place, the whole
build on a Raspberry Pi 4 from a clean `_build` takes about 17 minutes.

### Flashing and updates

- **First install:** `fwup -a -i platform.fw -t complete -d /dev/mmcblk0`
  (or `mix burn`). It erases the whole card, including the data partition.
  Check the device name first: it must not be the disk the build host runs
  from.
- **Update a running device:** `mix upload <address>` sends the firmware over
  SSH. It writes the inactive firmware slot and keeps the data partition.
- A Raspberry Pi 4 tries the boot devices in its `BOOT_ORDER`, and USB often
  comes before the SD card. Take other bootable disks off before booting the
  card.

### Access

- `ssh <address>` on the Ethernet address, with the built-in key, opens an
  IEx shell on the device (the user name does not matter).
- Logs: `RingLogger.next`, or `RingLogger.grep(~r/…/)` to search.
- Readiness: `ChatWeb.Plugs.ElectricReadiness.check_readiness()` returns
  `:ready`. `/electric/v1/status` answers the same over HTTP.
- The [owner rule](#8-owner) is the same: create the first account right after
  the first start.

### USB drives

The database lives on the card (`/root/db`). USB drives change where the
server writes:

- **A blank drive becomes the main drive.** This follows the media settings in
  the admin room, where `main` is on by default. `platform` creates a role
  directory (`main_db/`) on the drive's first partition. It then copies the
  data both ways and makes the drive the database the server uses. From then
  on, the card is the drive's mirror. If a main drive is already attached, a
  second drive gets the backup role.
- **A drive is formatted only** when the media settings' `optimize` is on and
  the drive is empty.
- **Do not plug in a disk that holds another system.** Its first partition
  becomes the main database. On a Raspberry Pi OS disk, that is the FAT boot
  partition.
- **Pulling the main drive out without ejecting it** leaves the server on the
  drive that is gone: `/electric/v1/status` answers `db_initializing` and
  writes fail. The data is safe on the card, which was the drive's mirror.
  Reboot the device without drives ([#1053](https://github.com/Buckitup-chat/chat/issues/1053)).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Kernel pid terminated (logger) ({badarg,[{persistent_term,get,[code_server]…` while checking `erl` | `erl` was started in a working directory its user cannot read | `cd /` before running commands as the build user |
| `/app/` shows only the background; the browser console says `sodium is not defined` | `/walc-external-bundle.js` is not passed through | the `location = /walc-external-bundle.js` above |
| `--keylength ec-256 is no longer recommended` | acme.sh 3.1.8 | `--keylength ec-384` |
| `During secondary validation: DNS problem: NXDOMAIN looking up TXT` | Let's Encrypt checked from a perspective that did not have the record yet | `--dnssleep 120` |
| acme.sh: `invalid domain` | the challenge zone is not in the API token's account | create the zone with that account |
| `rateLimited: too many certificates (50)` | the registered domain's weekly limit | [Rate limits](#rate-limits) |
| The app does not open on one phone | a VPN on the phone | turn the VPN off |
| `perl: warning: Setting locale failed` over SSH | the SSH client sends a locale the device does not have (macOS sends `LC_CTYPE=UTF-8`) | harmless |
| Nerves: `No SSH public keys found in ~/.ssh` | the build host has no public key | create one; it becomes the device's login |
| Nerves: `sh: 1: vue-tsc: not found` during `mix assets.deploy` | chat's `assets/` has no `node_modules` | `mix assets.setup` before `mix assets.deploy` |
| Nerves: the host build of chat's static files fails on the endpoint's `secret_key_base` | the host's compiled chat was built with a different key | step 2 of [Build](#build): remove `_build/prod/lib/chat`, use a throwaway key |
| Nerves: `/electric/v1/status` answers `db_initializing` after a USB drive was pulled | the server is still on the removed main drive | reboot without drives ([USB drives](#usb-drives)) |

Practical notes:

- Run the build in `tmux` so it survives a dropped SSH session.
- On Raspberry Pi OS, the user created by Raspberry Pi Imager is asked for a
  password by `sudo`.
- Keep the project and its secrets in a directory on the device with mode
  `600` files, not on the FAT boot partition, which any computer can read.

## Reference runs

Both were built and run on a Raspberry Pi 4 Model B with 4 GB RAM and wired
Ethernet. In both, the device was also the Wi-Fi access point for clients.

- **Debian with nginx**, 2026-12-17: booting from a USB SSD with Raspberry
  Pi OS Lite 64-bit (Trixie) and OpenSSL 3.5.10. Building Erlang from source
  took about 12 minutes.
- **Nerves firmware**, 2026-12-19: built on the same Pi under that system,
  booting from a microSD card. `buckitup_rpi4` v1.33.0-b1 (OTP 28.3),
  pg_query_ex v0.9.0, and `platform` with the device's own settings.
