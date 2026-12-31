# BuckitUp server behind a partner's proxy: operator guide

For: the partner's DevOps. From: BuckitUp.
Requirement: `reqs/pq_partner_server.proposed.md` (roles and required work);
this guide is how to run the server today.
Checked against `Buckitup-chat/chat` `main` @ `ce9900d8` (2026-12-17).
File references are `path:line` in `Buckitup-chat/chat` at that commit, docs
in their revision next to this guide, unless another repository is named.
Markers: **[unverified]** = we did not verify it in this repo or on a running
server; **[estimate]** = our estimate, not taken from code; **[upstream]** = taken
from a dependency's source or docs, not from our repo.

---

## 1. What you run and what you provide

### Components

| Component | Version | Source |
|---|---|---|
| `chat` OTP release (Elixir/Phoenix), one OS process | version string = `<commit date>_<short hash>` | `mix.exs:82-87`, `mix.exs:177-182` |
| Phoenix | 1.8.3 | `mix.lock:77` |
| Electric sync engine, **embedded** in the same process (via `phoenix_sync`) | electric 1.1.10, phoenix_sync 0.6.1 | `mix.lock:26`, `mix.lock:85`, `config/config.exs:107-110` |
| PostgreSQL (yours) | CI tests on 18 | `.github/workflows/ci.yml:146-156` |
| Build toolchain | Erlang 28.3, Elixir 1.20.1-otp-28, Node.js 22.12.0 | `.tool-versions`, used by CI with `version-type: strict` (`.github/workflows/ci.yml:68-71`) |

`elixir_buildpack.config` (Elixir 1.18 / OTP 26) is a leftover from an old
Gigalixir setup; ignore it.

You do **not** need our web frontend (`priv/static/app/`, the chat-frontend build):
the proxy never passes `/app` (see § 2.6).

### What you must provide

| Item | Requirement |
|---|---|
| Host | Linux x86_64 or arm64; build host = same OS and CPU architecture as the run host (an Elixir release bundles the Erlang runtime) **[upstream: Elixir release docs]**. Size: 2 vCPU, 4 GB RAM, 40 GB disk to start **[estimate]**; the same software runs on a 4 GB Raspberry Pi 4 with Postgres on the same board (`docs/pq/reqs/pg_constraints.md:64-65`). File chunks are stored on the local disk, not in Postgres (§ 3.2); uploads are refused when free disk drops below 50 MB (`lib/chat_web/controllers/file_chunk_controller.ex:19`, `:150`). |
| PostgreSQL | `wal_level = logical` (Electric reads changes by logical replication: spec `reqs/pq_partner_server.proposed.md`, § BuckitUp server; CI runs with it, `ci.yml:151`). CI also sets `max_replication_slots=10`, `max_wal_senders=10` (`ci.yml:151`). The server creates the replication slot `electric_slot_default` itself (`lib/chat/storage/default/electric.ex:22-23`, `:96-112`; `lib/chat/storage/pg/logical_replicator.ex:172-184`); the publication `electric_publication_default` is created by a migration (`priv/repo/migrations/20251122153803_setup_electric_replication.exs:6-19`). |
| Postgres role | Our deployments connect as the `postgres` superuser (`config/dev.exs:94`, `priv/repo/migrations/20260718100008_revoke_delete_on_review_tables.exs:10-15`). A non-superuser role needs: owner of the database (migrations create tables and a publication), and the `REPLICATION` attribute (slot creation, Electric's replication stream) **[unverified: we have not run with a limited role]**. |
| Postgres TLS | Electric's replication connection is built from host, port, database, user and password only; SSL options from `DATABASE_URL` are not passed on (`lib/chat/storage/default/electric.ex:120-132`). Use a Postgres reachable without TLS on a private network or localhost. **[unverified: whether a TLS-only Postgres fails]** |
| Domain | The public domain browsers use (one origin with your UI). It is **permanent** for the deployment: the server's scope id is derived from it (`lib/chat/device_id/default.ex:14-27`, e.g. `Server_partner_example`), every vouch scope names that id, and passkeys/vaults are bound to the domain (`reqs/pq_partner_server.proposed.md`, § What works today). |
| TLS | Terminated on your proxy. The release has no TLS listener as long as no certificate directory `<parent of the checkout>/cert/<DOMAIN>/` exists on the build host (`config/prod.exs:24-38`, `:66-85`). Make sure it does not exist. |
| Reverse proxy | Passes exactly two path prefixes to the chat port (§ 2.6). |
| Firewall | The chat HTTP port reachable only from the proxy (`reqs/pq_partner_server.proposed.md`, § BuckitUp server): every page we do not want public (`/dashboard`, `/log`, `/electric/*` sandboxes, `/naive_api*`, …) is served on that port with no auth (`lib/chat_web/router.ex:80-126`, `:149-155`, `:232-241`; `lib/chat_web/router/recovery_routes.ex:24-46`; `lib/chat_web/router/electric_live_routes.ex:13-55`). The port binds all interfaces; there is no env var to bind it to localhost (`config/prod.exs:70`) **[unverified: Phoenix/Cowboy default bind]**. Also block EPMD (4369) and the Erlang distribution port from outside **[upstream: Elixir release default]**. TURN ports: § 5, item 4. |
| Build access | Public GitHub and hex.pm. Git dependencies (`mix.exs:110`, `:143`, `:152-159`) are public repositories (checked 2026-12-11). |

---

## 2. Step by step

### 2.1 Get the release: build it (no image exists)

There is **no published image and no Dockerfile**: the repository has no
Dockerfile or compose file, no git tags, no GitHub releases (checked
2026-12-11), and no workflow that builds an image. We deploy our staging
by building on the host (`.github/workflows/deploy-staging.yml:32-51`). Build the same way.

**Build-time variables (today).** `config/prod.exs` is evaluated when the
release is built and frozen into it **[upstream: Elixir config semantics]**.
It reads `DOMAIN`, `PORT` and `SECRET_KEY_BASE` (`config/prod.exs:13-18`, `:70`,
`:72-77`); `config/runtime.exs` applies them at start only on Gigalixir
(`APP_NAME`, `config/runtime.exs:72-84`). So today:
- set `DOMAIN`, `PORT`, `SECRET_KEY_BASE` **identically at build and at run**;
- a different domain or port means a new build;
- the built release contains `SECRET_KEY_BASE` (in `releases/<vsn>/sys.config`): keep the artifact private;
- if `SECRET_KEY_BASE` is missing at build, a literal from the repository is used silently (`config/prod.exs:72-77`): always set it (§ 5, item 1).

```sh
# Build host: Erlang 28.3, Elixir 1.20.1-otp-28, Node.js 22.12.0 (asdf: `asdf install` reads .tool-versions)
git clone https://github.com/Buckitup-chat/chat.git && cd chat
git checkout <commit we name>              # we give you a commit hash per release
test ! -e ../cert || echo 'STOP: remove ../cert'   # no cert dir → plain HTTP listener (config/prod.exs:24-38)

export MIX_ENV=prod
export DOMAIN=partner.example             # public domain, permanent
export PORT=4000                           # internal port the proxy targets
export SECRET_KEY_BASE="$(cat /etc/chat/secret_key_base)"   # 64+ chars, see 2.2
export DATABASE_URL="ecto://chat:...@127.0.0.1:5432/chat"   # in case a mix task loads runtime.exs

mix local.hex --force && mix local.rebar --force
mix deps.get --only prod
mix compile
mix assets.setup                           # npm install in assets/ (mix.exs:166)
mix assets.deploy                          # vite build + phx.digest (mix.exs:170-173)
mix release --overwrite                    # → _build/prod/rel/chat
tar -C _build/prod/rel -czf chat-$(git rev-parse --short HEAD).tar.gz chat
```

**Build once, run anywhere alike.** The tarball is self-contained: it
includes the Erlang runtime (`mix.exs` releases do not set `include_erts: false`)
and the compiled code and assets. The servers that run it need **no** Erlang,
Elixir or Node.js. They need only:
- the same OS family and CPU architecture as the build host, with a compatible glibc
  (e.g. build and run on Ubuntu 26.04);
- OpenSSL **3.5 or newer** for Erlang's crypto: the server verifies every
  signed row with ML-DSA-87 (`:crypto.sign(:mldsa87, …)`), which OpenSSL has
  only from 3.5 (`.github/workflows/ci.yml:128`). On Ubuntu 26.04 the system
  OpenSSL is 3.5; on **Ubuntu 24.04 it is 3.0**, so build as in § 2.1a.

So you can keep one build host and copy only the tarball to the servers. A
new domain, port or secret means a new build there, but it does not change
what the servers need.

### 2.1a Ubuntu 24.04

24.04 ships OpenSSL 3.0, without ML-DSA / ML-KEM. Do not replace the system
OpenSSL. Build OpenSSL 3.5 into a separate directory on the **build host**
(also 24.04) and link it into Erlang statically. The release then carries
OpenSSL 3.5 inside its crypto library, and the servers need nothing beyond
stock 24.04. **[unverified: we have not built on 24.04 ourselves]**

```sh
# Build host, Ubuntu 24.04, once
sudo apt install build-essential autoconf m4 libncurses-dev perl curl git
# OpenSSL 3.5 LTS (take the latest 3.5.x from openssl.org), static only
curl -LO https://github.com/openssl/openssl/releases/download/openssl-3.5.X/openssl-3.5.X.tar.gz
tar xzf openssl-3.5.X.tar.gz && cd openssl-3.5.X
./Configure --prefix=/opt/openssl-3.5 --libdir=lib no-shared
make -j"$(nproc)" && sudo make install_sw && cd ..

# Erlang 28.3 against it, crypto linked statically (asdf passes these to kerl)
export KERL_CONFIGURE_OPTIONS="--with-ssl=/opt/openssl-3.5 --disable-dynamic-ssl-lib --without-javac --without-wx"
asdf install                                  # in the chat checkout: Erlang, Elixir, Node from .tool-versions

# Must print OpenSSL 3.5.x and exit 0 (the same check as our CI)
erl -noshell -eval '
  io:format("~s~n", [element(3, hd(crypto:info_lib()))]),
  Need = [{public_keys, mldsa87}, {kems, mlkem1024}],
  Missing = [A || {K, A} <- Need, not lists:member(A, proplists:get_value(K, crypto:supports(), []))],
  case Missing of [] -> halt(0); _ -> io:format("missing: ~p~n", [Missing]), halt(1) end.'
```

Then build the release as above. On each server, after unpacking:

```sh
# eval runs config/runtime.exs, which needs the env file of § 2.2
sudo sh -c 'set -a; . /etc/chat/chat.env; exec /opt/chat/current/bin/chat eval "IO.inspect(:crypto.info_lib())"'   # must show OpenSSL 3.5.x
```

If it shows 3.0, Erlang was built against the system OpenSSL: rebuild it
(`asdf uninstall erlang 28.3`, then install again with the options above).

Alternatives: upgrade the hosts to Ubuntu 26.04 (system OpenSSL 3.5, the
plain build of § 2.1 works), or run the release in a container based on
26.04.

PostgreSQL on 24.04 is 16. Electric needs 14 or newer **[upstream]**; our CI
runs 18 (`ci.yml:150`), so 16 is **[unverified]** with chat. If you want
what we test, install 18 from the PostgreSQL apt repository (apt.postgresql.org).

Our staging also runs `mix phx.gen.release` and `mix ecto.create, ecto.migrate`
(`deploy-staging.yml:45-46`); you do not need them: `rel/overlays/bin/server` is
already in the repo, and migrations run at every start (§ 2.4).

### 2.2 Configure environment variables

| Name | Required | When read | Example | Meaning / source |
|---|---|---|---|---|
| `DOMAIN` | yes | **build** | `partner.example` | Endpoint host → scope id `Server_<domain>`, LiveView origin check, TURN realm. Unset → `demo.buckitup.org` (`config/prod.exs:13-18`, `:71`, `:81`; `lib/chat/device_id/default.ex:14-27`; `lib/chat/turn/config.ex:16-21`) |
| `PORT` | yes | **build** | `4000` | HTTP listen port (`config/prod.exs:70`). Also read at run, but applied only with `APP_NAME` (`config/runtime.exs:59`, `:72-84`) |
| `SECRET_KEY_BASE` | yes | **build and run** | `openssl rand -base64 48` or `mix phx.gen.secret` | Signs Phoenix cookies/sessions. Build value is the one used (`config/prod.exs:72-77`); at start the release refuses to boot without it but does not apply it (`config/runtime.exs:45-50`). Never log it. |
| `DATABASE_URL` | yes | run | `ecto://chat:PASS@127.0.0.1:5432/chat` | Postgres (`config/runtime.exs:61-70`) |
| `POOL_SIZE` | no | run | `10` (default) | Ecto pool (`config/runtime.exs:70`). Electric opens its own connections on top **[unverified: how many]** |
| `TURN_PUBLIC_IP` | no | run | `203.0.113.10` | Public IP of the built-in TURN relay. Unset → `DOMAIN` is resolved via DNS (`lib/chat/turn/config.ex:33-43`). Does not change the URIs given to clients: set `TURN_URIS` too. See § 5, item 4 |
| `TURN_URIS` | no | run | `turn:203.0.113.10:3478?transport=udp,turn:203.0.113.10:3478?transport=tcp` | Comma-separated TURN URIs given to clients; default `turn:<DOMAIN>:3478` udp+tcp, `TURN_PUBLIC_IP` only when `DOMAIN` is unset (`lib/chat/turn/config.ex:100-119`) |
| `TURN_TTL_SECONDS`, `TURN_RATE_PER_IP_HOUR` | no | run | `600`, `60` (defaults) | TURN credential TTL and per-IP rate (`lib/chat/turn/config.ex:6-7`, `:22-23`) |
| `CHAT_GIT_COMMIT` | not used | — | — | The log's version line takes `RELEASE_SYS_CONFIG` first, which a release always sets (`lib/chat/application.ex:155-167`); see § 3.3 |
| `BUCKITUP_FW_KEYS` | **leave unset** | run | — | Firmware keys for BuckitUp devices; invalid value stops boot (`config/runtime.exs:15-20`, `README.md:19`) |
| `RPC_URL`, `CHAIN_ID`, `SECRET_RECOVERY_ADDRESS`, `KEY_REGISTRY_ADDRESS`, `START_BLOCK`, `REORG_DEPTH`, `RECOVERY_GATEWAY`, `INDEXER_ENABLED`, `NOTIFICATIONS_ENABLED`, `NODE_ALLOWED` | **leave unset** | run | — | Our recovery services. Without `RPC_URL` and both contract addresses they are all off; a malformed value stops boot (`lib/chat/recovery/config.ex:6-17`). Names are generic: make sure the service's environment does not inherit them from elsewhere |
| `APP_NAME`, `PHX_HOST` | **leave unset** | build/run | — | Gigalixir only; `APP_NAME` switches host, bind address and secret handling (`config/prod.exs:16`, `config/runtime.exs:52-57`, `:72-84`) |
| `PHX_SERVER` | not needed | — | — | Not read; `server: true` is set in `config/prod.exs:84` (`config/runtime.exs:10-13` is commented out) |

Put the run-time ones in a root-readable env file, e.g. `/etc/chat/chat.env`, mode 0600.

### 2.3 Database

```sql
-- postgresql.conf (restart required): wal_level = logical
--   max_replication_slots >= 10, max_wal_senders >= 10   (as in ci.yml:151)
--   max_slot_wal_keep_size = 10GB   -- recommended cap, see § 3.2 [estimate]
CREATE ROLE chat LOGIN PASSWORD '...' REPLICATION;   -- or use a superuser, as we do
CREATE DATABASE chat OWNER chat;
```
Check: `psql -tAc 'SHOW wal_level'` → `logical` (same check as `ci.yml:156`).

The release does **not** create the database; it runs all pending migrations
itself at start (`lib/chat/db/boot/repo_ready.ex:20-25`, `:45-59`). The
replication slot is created at start as well (`lib/chat/storage/default/electric.ex:91-112`).
The note in `priv/repo/migrations/20251122153803_setup_electric_replication.exs:22-35`
about creating the slot by hand is outdated: no manual step.

### 2.4 First start

Data paths are **relative to the process working directory**: AdminDb at
`priv/admin_db_v2` (`lib/chat/admin_db.ex:10`, `:82-83`), storage root `priv/data`
(`config/config.exs:82-85`; layout in `lib/chat/storage/unit.ex:10-17`). Run
`bin/chat start` from a persistent data directory. Do **not** use `bin/server`:
it `cd`s into the release's `bin/` (`rel/overlays/bin/server:4-5`), so data would
land inside the release directory and be lost when the release is replaced.

```ini
# /etc/systemd/system/chat.service
[Unit]
After=network-online.target postgresql.service
[Service]
User=chat
WorkingDirectory=/var/lib/chat          # data lives in /var/lib/chat/priv/...
EnvironmentFile=/etc/chat/chat.env
ExecStart=/opt/chat/current/bin/chat start
ExecStop=/opt/chat/current/bin/chat stop
Restart=on-failure
LimitNOFILE=65536
[Install]
WantedBy=multi-user.target
```
`/opt/chat/current` → a symlink to the unpacked tarball of § 2.1.

Boot order: Repo + migrations → Electric → file-chunk pipeline
(`lib/chat/db_boot_supervisor.ex:38-54`). Until Electric is up, the API answers
`503` with `{"status":"db_initializing"|"electric_starting"}`
(`lib/chat_web/plugs/electric_readiness.ex:38-53`).

Internal check on the host:
```sh
curl -s http://127.0.0.1:4000/electric/v1/status      # {"status":"ready","message":"System ready"} (electric_status_controller.ex:8-14)
curl -s http://127.0.0.1:4000/electric/v1/device_identity
#   device_id must be "Server_<your domain, dots→_>". "Server_demo_buckitup_org" = DOMAIN was not set at build.
```

### 2.5 First owner and access mode

The first `user_cards` row ingested by the
server makes its user the owner, permanently
(`lib/chat/pq/owner_bootstrap.ex:10-18`, called from
`lib/chat_web/controllers/electric_controller.ex:153-161`). Anyone who reaches
`/electric/v1/ingest` first wins. Procedure (`docs/pq/reqs/pq_partner_venue_messaging.proposed.md:58-64`):

1. Before opening the proxy routes to the public, restrict `/electric/v1/` and
   `/webrtc-socket/` to the administrator's IP (e.g. nginx `allow <ip>; deny all;`).
2. The administrator signs in to your UI on the real domain; the card it
   publishes makes them the owner.
3. Check: `curl -s https://partner.example/electric/v1/device_identity` →
   `admin.user_hash` is the administrator's (`lib/chat_web/controllers/device_identity_controller.ex:10-40`).
   Until then `admin` is `null` and `/electric/v1/system_identifier` answers
   `503 {"error":"device not activated"}` (`lib/chat_web/controllers/system_identifier_controller.ex:11-17`).
4. Set the access mode to `guarded` (production runs `guarded`,
   `pq_partner_venue_messaging.proposed.md:78-81`). The setting lives in AdminDb;
   default `open` (`lib/chat/pq/server_identity.ex:43`, `lib/chat/pq/write_gate.ex:44`).
   From the console:
   ```sh
   sudo -u chat /opt/chat/current/bin/chat rpc 'Chat.AdminDb.put(:pq_gate_mode, :guarded)'
   sudo -u chat /opt/chat/current/bin/chat rpc 'IO.inspect(Chat.AdminDb.get(:pq_gate_mode))'
   ```
   (`rpc` must run with the same `RELEASE_NAME`/`RELEASE_COOKIE` as the running node **[upstream]**.)
   The web page for this (`/electric/admin_sandbox`, `lib/chat_web/live/electric_live/admin_sandbox_live/index.ex:75`)
   is not passed by the proxy; over an SSH tunnel to the internal port its
   LiveView socket would be refused by the origin check (`config/prod.exs:78-82`)
   **[unverified]**. Use the console.
5. Lift the IP restriction.

Wrong owner? There is no reset short of deleting `:pq_admin` from AdminDb
(`pq_partner_venue_messaging.proposed.md:56`); AdminDb has no delete function
(`lib/chat/admin_db.ex:43-84`). Contact us before doing that.

### 2.6 Proxy routes

Pass to `http://<chat host>:<PORT>`, path and query **unchanged**, nothing else
(`reqs/pq_partner_server.proposed.md`, § Proxy):

| Prefix | What | Notes |
|---|---|---|
| `/electric/v1/` (with the trailing slash) | HTTP API: `GET`, `POST`, `PUT`, `OPTIONS` (`lib/chat_web/router.ex:166-220`) | Do not match `/electric` alone: `/electric/*` without `v1` are admin/debug LiveViews (`electric_live_routes.ex:13-55`). `/electric/v1/shapes` are Electric long-polls held ~20 s by default **[upstream: electric 1.1.10 `config.ex:55`]**, and the pipeline also accepts `text/event-stream` (`router.ex:51`): no response buffering, no caching, read timeout ≥ 60 s. File chunks: `PUT /electric/v1/file_chunk/…` up to 5 MB body (`file_chunk_controller.ex:18`), ingest bodies carrying chunk data ~5.5 MB (`config/config.exs:59-64`): body limit ≥ 16 MB. Response headers `electric-*`, `retry-after`, `x-chunk-size` must pass through (`router.ex:36-44`, `:70-72`). CORS is answered by the server (`origin: "*"`), the proxy should not add its own. |
| `/webrtc-socket/` | WebSocket (device-link relay), `check_origin: false` (`lib/chat_web/endpoint.ex:17-20`) | Phoenix serves it at `/webrtc-socket/websocket` **[upstream: Phoenix socket path]**; long-poll is off (`endpoint.ex:20`). Needs `Upgrade`/`Connection` headers, HTTP/1.1 to the upstream, read timeout ≥ 120 s **[estimate; Phoenix clients heartbeat every 30 s]**. |

Everything else (`/`, `/app`, `/live`, `/trusted`, `/dashboard`, `/log`, `/db_log`,
`/data_keys`, `/reset`, `/naive_api*`, `/proxy-api`, `/storage-api`,
`/upload_chunk`, `/get/*`, `/r/*`, `/admin/*`, `/recovery/*`, `/proxy-socket`) must **not**
reach the chat server (`router.ex:80-272`, `endpoint.ex:13-15`).

nginx example:
```nginx
location /electric/v1/ {
    proxy_pass http://10.0.0.5:4000;          # no URI part: path passed as is
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_buffering off;
    proxy_cache off;
    proxy_read_timeout 120s;
    proxy_send_timeout 120s;
    client_max_body_size 16m;
}
location /webrtc-socket/ {
    proxy_pass http://10.0.0.5:4000;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_read_timeout 3600s;
}
```
The server does not read `X-Forwarded-For` (no remote-IP plug in `lib/`): see § 5, item 3.

### 2.7 Verification (through the proxy)

```sh
D=https://partner.example
curl -s $D/electric/v1/status                       # 200 {"status":"ready",...}
curl -s $D/electric/v1/device_identity              # device_id "Server_partner_example"; admin = your admin after 2.5
curl -s $D/electric/v1/challenge                    # {"challenge_id":..,"challenge":..,"expires_in":..}  (docs/pq/external_client.md:14)
curl -si "$D/electric/v1/shapes?table=user_cards&offset=-1" | grep -i '^electric-handle'   # header present
curl -s -o /dev/null -w '%{http_code}\n' -X OPTIONS $D/electric/v1/ingest -H 'Origin: https://example.org' -H 'Access-Control-Request-Method: POST'   # 200/204
curl -si --http1.1 "$D/webrtc-socket/websocket?vsn=2.0.0" \
  -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
  -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' --max-time 5 | head -1            # HTTP/1.1 101
# Must NOT be answered by the chat server (expect your own 404/UI):
for p in /dashboard /log /electric /electric/admin_sandbox /naive_api_console /live/websocket /proxy-api/select /recovery/node/info; do
  printf '%s ' $p; curl -s -o /dev/null -w '%{http_code}\n' $D$p; done
```
Then the Phase 0 check of the messaging spec: your test client ingests a signed
`user_cards` row and reads it back from a shape
(`pq_partner_venue_messaging.proposed.md:333`).

---

## 3. Upgrades, backups, logs

### 3.1 Upgrades
- We announce a release as a commit hash (there are no tags, § 2.1). Security
  and protocol fixes reach you only this way (`reqs/pq_partner_server.proposed.md`, § Who does what).
- Back up (§ 3.2) → build as § 2.1 with the **same** `DOMAIN`, `PORT`,
  `SECRET_KEY_BASE` → unpack to `/opt/chat/<vsn>` (`tar -C /opt/chat/<vsn> --strip-components=1 -xzf chat-<hash>.tar.gz`) → `systemctl stop chat` →
  switch the `current` symlink → `systemctl start chat` → § 2.7.
- Migrations run automatically at start. A failed migration is **logged and
  the server keeps running** (`lib/chat/db/boot/repo_ready.ex:55-58`): after
  every upgrade grep the log for `Migration on Elixir.Chat.Repo failed` and
  `Successfully ran N migrations` (`repo_ready.ex:50-52`, `:57`).
- Rollback: there is no automatic down-migration; roll back = previous release
  + restore of the backup taken before the upgrade.
- Never change `DOMAIN` on an existing deployment (§ 1, Domain).

### 3.2 Backups
| What | Where | Why |
|---|---|---|
| Postgres database | `pg_dump -Fc chat` | All rows (cards, dialogs, vouches, file manifests) |
| AdminDb | `/var/lib/chat/priv/admin_db_v2/` | Server owner (`owner_bootstrap.ex:20-22`), the server's own signing identity (`server_identity.ex:36-43`), access mode. Losing it means a new server identity and a new first-owner race |
| File chunks | `/var/lib/chat/priv/data/pq_files/` | Encrypted file bytes are on disk, not in Postgres (`lib/chat/data/file/chunk_store.ex:1-6`, `:52`; `docs/pq/reqs/files/pq_files.done.md:306`) |
| Legacy CubDB | `/var/lib/chat/priv/data/v.10.1*/` | Older data store (`lib/chat/storage/unit.ex:12-13`) |
| Not needed | `/var/lib/chat/priv/data/electric/` | Electric shape cache (`unit.ex:16`); delete it when restoring Postgres from a dump **[unverified, our recommendation]** |

Take the Postgres dump and the `priv/` copy close together (or stop the
service / use a filesystem snapshot) so file manifests and chunk files match
**[estimate]**.

The replication slot `electric_slot_default` keeps WAL while the chat server is
down; `pg_wal` grows until it reconnects (`docs/pq/reqs/pg_constraints.md:51-58`, `:91`).
Monitor `pg_wal` size and set `max_slot_wal_keep_size`. To decommission, drop
the slot and the publication (`lib/chat/storage/default/electric.ex:70-89`).

### 3.3 Logs
- Console logger, level `info` (`config/config.exs:52-54`, `config/prod.exs:105`):
  with systemd → `journalctl -u chat`. Request params `password` and `data_b64`
  are filtered (`config/config.exs:64`).
- The running version is in `/opt/chat/current/releases/start_erl.data`. The
  log's first `[chat]` line is meant to show it, but it takes the 4th segment of
  the release path (`lib/chat/application.ex:151-167`), which under `/opt/chat/<vsn>`
  is `releases`.
- A copy is kept in AdminDb (`application.ex:122`) and served at `/log` on the
  internal port only (`router.ex:95`).

---

## 4. What we need back from you

1. The final public domain (= `DOMAIN`) for test and for production; they are
   two separate deployments with separate identities.
2. The commit you built and the output of `GET /electric/v1/device_identity`
   and `GET /electric/v1/status` through the proxy.
3. The output of the § 2.7 checks, including the "must not be answered" list.
4. The administrator's `user_hash` (after § 2.5) and the partner bot's (B)
   `user_hash`.
5. Access to your test UI where we can create our own guest and venue-owner
   identities, to run Phase 2 acceptance with you (`pq_partner_venue_messaging.proposed.md:335`).
6. Postgres version and whether the chat role is a superuser.
7. Whether you need the TURN relay (§ 5, item 4) and, if yes, the chat host's public IP.
8. A contact for release announcements and incidents, and whether you can send
   us log excerpts on request.

---

## 5. Open items on our side

1. **`SECRET_KEY_BASE` is fixed at build.** The value is frozen into the
   release, with a repository literal as fallback (`config/prod.exs:56-61`,
   `:72-77`), and checked but not applied at start (`config/runtime.exs:45-50`,
   `:72-84`). This stays so for this delivery: always set it at build, keep
   the artifact private, and rotate it by rebuilding.
2. **The first card becomes the owner.** There is no setting that names the
   owner in advance (`owner_bootstrap.ex:10-18` takes the first card), and
   none is planned for this delivery. The § 2.5 procedure (IP restriction
   until the administrator's card is in) is the protection.
3. **Client IP behind the proxy.** The server does not read `X-Forwarded-For`;
   per-IP limits see the proxy's address: TURN credentials 60/hour shared by all
   users (`lib/chat_web/controllers/turn_credentials_controller.ex:40`,
   `lib/chat/turn/config.ex:7`), review-token binding
   (`lib/chat_web/controllers/review_token_controller.ex:96`), peer IP on
   `/webrtc-socket` (`lib/chat_web/channels/webrtc_socket.ex:11-19`). Not in
   the spec yet.
4. **TURN relay starts by default.** On a host build it is enabled whenever
   `TURN_PUBLIC_IP` is set or `DOMAIN` resolves (`lib/chat/turn/config.ex:33-43`,
   `:46-50`), and listens on `0.0.0.0:3478` udp+tcp with relay ports
   49152–50175 (`lib/chat/turn/supervisor.ex:11`, `:30-39`;
   `lib/chat/turn/listener.ex:9-12`). Behind your proxy `DOMAIN` resolves to the
   proxy, so the relay is wrong unless you set `TURN_PUBLIC_IP` (the address
   it allocates on) and `TURN_URIS` (the address given to clients, which
   otherwise stays `DOMAIN`, `lib/chat/turn/config.ex:100-113`), and open those
   ports to the chat host. There is no switch
   to turn it off. If you do not need it, firewall those ports. Whether your
   client needs TURN at all (it is used by the optical handshake,
   `docs/pq/external_client.md:24`) is open.
5. **`DOMAIN` and `PORT` are build-time** (`config/prod.exs:13-18`, `:70`). One build per domain until we move them to
   `config/runtime.exs`. Not planned yet.
6. **No published image or versioned releases.** You build from a commit (§ 2.1).
7. **Admin/debug pages are served on the internal port without auth** (§ 1,
   Firewall). The requirement relies on the proxy passing only two prefixes
   (`reqs/pq_partner_server.proposed.md`, § Proxy).
8. **W3 (owner on a second device, in the SDK)** is pending in `pq-library`;
   it concerns your UI, not this server (`reqs/pq_partner_server.proposed.md`, W3).
9. Unverified here: limited (non-superuser) Postgres role; Postgres requiring
    TLS; host sizing; behaviour of `rpc`/`--overwrite` beyond standard Elixir
    releases. We have not yet run a deployment exactly as described; the closest
    is our staging (`deploy-staging.yml`).
