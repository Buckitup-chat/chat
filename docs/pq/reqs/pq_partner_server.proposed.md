# Partner server with its own interface

**Status:** proposed.
**Checked against:** `chat` `main` @ bc6bbac2, `@buckitup/pq-client` 1.3.1
(`pq-library` `main` @ 1d12b3e).
**Builds on:** `pq_partner_venue_messaging.proposed.md` (roles, access model,
guest admission, venues, phases) and `../external_client.md` (wire contract).
Everything there still applies; this document covers where the BuckitUp server
runs for a partner, how it is reached, and how it is set up and kept up to date.
How to run it today, before W1 and W2: `../partner_server_operator.md`.

## Goal

The partner runs an unmodified BuckitUp server (`chat` release) on its own
cloud host, next to its own server. The partner's server, or a reverse proxy in
front of it, serves the partner's web interface and its API, and passes the
BuckitUp paths to the BuckitUp server. For the browser everything is one origin:
the partner's domain.

```
browser ── https://partner.example ──► reverse proxy (TLS)
                                          ├─ /electric/v1/*  ─► chat (Elixir) ─► Postgres
                                          ├─ /webrtc-socket  ─► chat (Elixir)
                                          └─ everything else ─► partner (interface, API)
```

Why this layout:
- One origin: no CORS, the partner's cookies work as they do today, and
  passkeys and vaults belong to the partner's domain.
- BuckitUp's development and debug pages are not reachable: the proxy does not
  pass them.
- BuckitUp does not host or update the partner's interface.

A BuckitUp device serving the partner's interface without internet (firmware
image) is a later step, not covered here.

## Out of scope

- Protocol, access model and guest admission: see the messaging requirement.
- Narrowing a guest's write right to one venue: the backend cannot
  (`write_gate.ex`, `vouch_token.ex`); accepted there.
- Syncing the partner's server with BuckitUp's: servers sync only within one
  organisation.

## What works today

| Piece | State |
|---|---|
| Wire contract | `/electric/v1/*`: `challenge`, `ingest`, `ingest_each`, `shapes`, `read_session`, `device_identity`, `file_chunk`; CORS open (`router.ex`) |
| Device link relay | WebSocket `/webrtc-socket`, any origin (`endpoint.ex`, `check_origin: false`) |
| Running behind a proxy | Without a certificate in `../cert/<DOMAIN>/` the release listens on plain HTTP on `PORT` and generates `https` URLs for `DOMAIN` (`config/prod.exs`), as our staging does |
| Passkeys | The relying party is the page's host name: the domain is permanent for a deployment, a vault made on one domain does not open on another |

### SDK coverage (1.3.1)

| Feature | SDK | Note |
|---|---|---|
| Row signing, request proof, transport with the server URL as a parameter | yes | `rows`, `challengeProof`, `transport` |
| User card, PRF vault with keys only in memory | yes | `identity.publishUserCard`, `vault` |
| Dialogs: keys, messages, revisions; files | yes | `dialogs`, `fileUpload` |
| Guest admission and revocation by vouch | yes | `vouch.issueVouch` / `retractVouch` |
| Venue creation, venue keys in the owner's User Storage | yes | `origins`, slot `origins` |
| Owner and venues in one session | yes | `identity.createIdentitySession` |
| Device link protocol (offer, six digits, sealed payload) | yes | `deviceLink` |
| Owner on a second device | **W3** | Backup format, its password encryption and the relay room are in `chat-frontend` only |
| Notifications to the venue owner | partner | `subscribeShape` on `dialog_keys` / `dialog_messages`; the partner's service by design |
| Key-only sign-in (R-7) | partner | `identityKeysFromSecrets`; inside the partner's app by design |

`origins`, `vouch` and `createIdentitySession` are covered by the SDK's tests
against a fake server; no application uses them yet. Phase 2 acceptance of the
messaging requirement first runs on the partner's server.

## Who does what

- **The partner** runs the host: the `chat` release, its Postgres, the reverse
  proxy and TLS. It builds its interface with the SDK version it chooses.
- **BuckitUp** ships `chat` releases and SDK releases. Security and protocol
  fixes reach the partner as a new `chat` release, installed by the partner.

## Deployment

### Proxy

Pass to the BuckitUp server, unchanged:
- `/electric/v1/` — HTTP, including `PUT` and request bodies of file chunks;
  responses of `/electric/v1/shapes` are long-polls and must not be buffered or
  cut short by the proxy's read timeout;
- `/webrtc-socket` — WebSocket upgrade.

Nothing else. In particular `/`, `/live`, `/trusted`, the Electric sandbox
pages, `/dashboard`, `/log`, `/db_log`, `/data_keys`, `/reset`, `/naive_api*`,
`/proxy-api`, `/storage-api`, `/upload_chunk` and `/get/*` stay unreachable
from outside.

### BuckitUp server

- The `chat` release, built and started as `.github/workflows/deploy-staging.yml`
  does, with `DOMAIN` = the partner's domain, `PORT` = the internal port the proxy
  targets, `DATABASE_URL`, `SECRET_KEY_BASE` (W1) and `OWNER_USER_HASH` (W2).
- Postgres with `wal_level = logical`: the server's Electric reads changes by
  logical replication.
- The server's port is reachable only from the proxy.

### First owner and access mode

With W2 done. Until then: `../partner_server_operator.md` § 2.5 (the BuckitUp
paths open only to the administrator's IP until their card is in).

1. Create the partner's administrator account in the partner's interface; note its
   `user_hash` (known from its keys before any server sees it).
2. Start the server with `OWNER_USER_HASH` set to it (W2).
3. Sign in as the administrator; check `GET /electric/v1/device_identity`
   returns it as `admin`.
4. Set the access mode (messaging requirement § Access mode). The settings page
   is not passed by the proxy: the host operator reaches it on the internal
   port (for example through an SSH tunnel).

## Required work

### W1. Secret key per deployment — chat

`secret_key_base` signs and encrypts Phoenix cookies, CSRF tokens and LiveView
sessions. A release takes it from `SECRET_KEY_BASE` at build time and falls back
to a literal in the repository when it is unset (`config/prod.exs`);
`config/runtime.exs` requires the variable at start but applies it only on
Gigalixir (`APP_NAME`). Every deployment built without the variable shares the
public literal. Today the session holds only browser details, so nothing is
exposed yet; any future session or token would be forgeable.

- Required: in `prod`, the endpoint always uses `SECRET_KEY_BASE` read at
  start; the release refuses to start without it. No literal fallback.

### W2. First owner — chat

The first user card written to a fresh server becomes its owner
(`owner_bootstrap.ex`). A cloud server is reachable as soon as it starts, so
"first" is a race.

- Required: an optional `OWNER_USER_HASH` (env / `:chat, :owner_user_hash`).
  When set, only a card with that `user_hash` can become the owner; other cards
  are stored as usual and never become the owner. When unset, today's rule.

### W3. Owner on a second device — SDK

Move into `@buckitup/pq-client`: the backup format (`backupContents.ts`), its
password encryption (`backupCrypto.ts`) and the device-link relay room
(`deviceLink/room.ts`). `chat-frontend` consumes them from the SDK. Subaccounts
across domains use the same.

## Acceptance

- [ ] A release in `prod` without `SECRET_KEY_BASE` does not start; with it, the
      endpoint signs with that value whatever the build environment was.
- [ ] With `OWNER_USER_HASH` set, a card from another account written first does
      not become the owner; the administrator's card does.
- [ ] Through a proxy configured as above, the paths outside `/electric/v1/` and
      `/webrtc-socket` do not reach the BuckitUp server.
- [ ] The SDK exports backup export/import and the device-link relay;
      `chat-frontend` uses them; the owner's account moves to a second device by
      either, in the partner's interface.
- [ ] Phase 2 of the messaging requirement passes on the partner's server.
