# PQ Partner Venue Messaging

A partner platform runs its own BuckitUp server and lets its users write
privately to the venues it lists. YourTake is the first partner; nothing here
is specific to it.

Status: proposed. Every statement about current behaviour was checked against
the backend at 28157924, the frontend at b687fa6 and `@buckitup/pq-client`
1.0.1; code references are given where a reader might doubt it.

---

## Decisions

| # | Decision |
|---|---|
| D1 | The partner runs an **unmodified** BuckitUp server release on a domain of its own. No fork, no partner-specific server code. |
| D2 | The partner's servers sync only with each other. Sync with BuckitUp's servers is out of scope. |
| D3 | The partner owns venues as a product: listings, screens, one-time codes, visit checks, public reviews, its web UI for guests and for venue owners. |
| D4 | BuckitUp owns identities and the encrypted messages: the protocol, the server, and a client library the partner's web UI is built on. |
| D5 | Guests and venue owners use the partner's UI on the partner's domain. Their keys live in a vault on that domain. |
| D6 | Signing in on the partner's site with a key (R-7) uses that same-domain identity. Signing in with a key held by BuckitUp's own app on another domain is a separate project and needs PoP v1 (`pq_pop_binding.proposed.md`, branch `docs/pop-binding`); it is out of scope here. |

---

## Roles and identities

Every identity below is a `user_cards` row with its own ML-DSA-87, ML-KEM-1024
and secp256k1 keys ([pq_user.done.md](pq_user.done.md)).

| Role | What it is | Where its secret keys live |
|---|---|---|
| **Server owner** (O) | The partner's administrator account. Root of the server's trust chain. | The administrator's vault, partner domain |
| **Venue owner** (VO) | A person who manages one or more venues | VO's vault, partner domain |
| **Venue** (V) | An origin: a separate identity per venue ([reviews/pq_origin.done.md](reviews/pq_origin.done.md)). Guests write to it; it replies. | VO's User Storage, readable on every device of VO (§ Venue keys) |
| **Partner bot** (B) | The partner backend's identity. Admits guests by vouching for them. | The partner's backend |
| **Guest** (G) | A visitor who scanned a code | G's vault, partner domain |

---

## Server operation

### Device id

Scopes name the server as `device.<id>`. On a server `<id>` is
`Server_<host>`, with dots replaced by `_` (`lib/chat/device_id/default.ex`):
`Server_chat_partner_example` for `chat.partner.example`. A client reads it
from `GET /electric/v1/device_identity`, together with the owner (`admin`)
and the SyncBot.

### First owner

The first card the server takes makes its user the server owner, and until
then it starts no peer sync for its configured sources and other servers
do not sync with it
([pq_access_gating.done.md § Bootstrap and Owner](pq_access_gating.done.md#bootstrap-and-owner)).
Nothing resets it short of deleting `:pq_admin` from AdminDb on the server.

Procedure for a new server:
1. Deploy with the HTTP port reachable only by the administrator (firewall or
   bind address).
2. The administrator signs in to the partner's UI pointed at this server; the
   card it publishes makes them the owner.
3. Check `GET /electric/v1/device_identity`: `admin.user_hash` is theirs.
4. Open the server to the public.

### Access mode

| Mode | Writes | Reads |
|---|---|---|
| `open` (default) | Anyone | Anyone |
| `guarded` | Need a vouch chain from O for `device.<id>.storage.write.<shape>` | Anyone |
| `trust` | As `guarded` | Need a read session per shape: a vouch chain for `device.<id>.storage.read.<shape>` (`user_cards`, `vouch_tokens` stay open) |

The mode is changed on `/electric/admin_sandbox` by O or an identity vouched
for `device.<id>.admin` or `device.*.admin`, or from a console with
`Chat.AdminDb.put(:pq_gate_mode, :guarded)`. No HTTP API reports the mode.

**Production runs `guarded`.** `open` lets anyone write any row and is for a
closed pilot only. `trust` adds per-shape read sessions; it hides metadata from
anonymous readers, and notifications (§ Notifications) then need a vouched
reader.

Every release serves development and admin pages to anyone who reaches the
server: the LiveViews under `/electric`, the sandboxes among them,
`/dashboard`, `/log`, `/db_log`, `/data_keys`, `/naive_api_console`. A
partner's reverse proxy passes only `/electric/v1/` and what its own UI
needs, and the mode is then set from the console.

### Cross-origin access

CORS is `origin: "*"` on `/electric/v1/*` and exposes the `electric-*` headers,
so a browser on another domain talks to the server directly over HTTPS.
`x-challenge*` response headers are not exposed: a client gets each challenge
from `GET /electric/v1/challenge`. The comment in `router.ex` saying web
clients must proxy predates commit a6fe199d and no longer holds.

---

## Access model

Checked against `lib/chat/pq/write_gate.ex`, `lib/chat/data/vouch_token.ex`
and `test/chat/data/vouch_token/chain_distance_test.exs`.

### Scopes each role needs in `guarded`

| Identity | Scopes | For |
|---|---|---|
| B | `device.<id>.storage.write.dialog_keys`, `device.<id>.storage.write.dialog_messages` | passing them on to guests |
| V | `device.<id>.storage.write.origin`, `.dialog_keys`, `.dialog_messages` | creating the venue, replying |
| VO | `device.<id>.storage.write.user_storage` | keeping venue keys (§ Venue keys) |
| G | `device.<id>.storage.write.dialog_keys`, `.dialog_messages` | writing to a venue |

`user_cards` and `vouch_tokens` writes are not gated. Versions of a message
are written with it and need no scope of their own. Reactions and receipts
need `.dialog_message_reactions` / `.dialog_message_receipts` if the UI uses
them; a vouch for `device.<id>.storage.write` covers every shape.

O vouches for B, V and VO. B vouches for G.

### What a vouch grants, exactly

- **Anyone can issue a vouch.** Writing a `vouch_tokens` row needs only the
  issuer's key proof; authority is checked when a write is evaluated, by
  walking the chain from O (depth ≤ 7 by default).
- **A suffix does not narrow a grant.** A vouch for
  `device.<id>.storage.write.dialog_messages.<code>` satisfies
  `device.<id>.storage.write.dialog_messages`. A suffix only makes each row
  distinct, so a guest's grant can carry the code it came from.
- **A grant covers every dialog on the server.** Neither scopes nor dialog
  validation tie a writer to a peer: a guest admitted for venue V can also
  write to any other user of the server.
- **Retraction** is a row with `deleted_flag = true` from the same issuer at
  an equal or wider scope, with a newer `owner_timestamp`. It takes effect on
  the subject's next write.
  - B retracts B → G; O retracting O → B cuts off every guest B admitted.
  - A tombstone from O to G at the scope blocks G on every path.
  - A read session already issued lasts its 5 minutes.

The partner's server serves only the partner's users, so the wide grant is
accepted: the partner moderates and retracts. Restricting a guest to one
venue needs a peer-scoped grant in the backend; that is not part of this
requirement.

---

## Flows

### 1. Venue creation (venue owner, partner UI)

1. Generate the venue's keys: ML-DSA-87, ML-KEM-1024 and a secp256k1 contact
   key.
2. Ingest V's `user_cards` row, signed by V, key proof by V.
3. Ingest the `origins` row:
   - `origin_hash` = V's `user_hash`, `owner_hash` = VO's;
   - `owner_cert` = ML-DSA-87 by VO over the raw bytes of V's `sign_pkey`;
   - `name`, `moderation_mode`, `deleted_flag = false`, `owner_timestamp`;
   - `sign_b64` by V; `sign_hash` = `"ors_" + hex(SHA3-512(sign_b64))`, sent by the client;
   - key proof by V; V must hold `storage.write.origin` in `guarded`.
4. Store V's secret keys in VO's User Storage (§ Venue keys).

Later `origins` updates are signed by VO or V, with a key proof by VO, and
are refused while reviews await moderation.

The partner records `venue ↔ origin_hash` on its side.

### 2. A guest is admitted (scan of a one-time code)

1. G opens the partner's page from the code. The page creates G's identity
   or opens the existing one from G's vault, and ingests G's `user_cards` row
   if the server lacks it.
2. The page proves G's key to the partner backend: it signs a challenge the
   backend issued, under a purpose the partner defines, and the backend
   verifies it against G's `sign_pkey`.
3. The partner backend checks and spends the code, then B writes two
   `vouch_tokens` rows for G:
   `device.<id>.storage.write.dialog_keys.<code-id>` and
   `device.<id>.storage.write.dialog_messages.<code-id>`.
4. The partner records `code ↔ user_hash` and never vouches twice for one code.

B's rows are canonical BuckitUp rows: the partner backend signs them with
ML-DSA-87 (pure, empty context), builds the payload per
[02_integrity.md](../invariants/02_integrity.md), and proves B's key on
ingest. A backend in Go can use `cloudflare/circl`; the conformance vectors in
`test/fixtures/pq_conformance_vectors.json` check it.

### 3. Guest writes to the venue

A dialog between G and V ([pq_dialogs.done.md](pq_dialogs.done.md)):
1. `dialog_hash` from the two `user_hash` values.
2. G's `dialog_keys` row: G's `sender_msg_key` wrapped to V's `crypt_pkey`.
3. `dialog_messages` rows encrypted under G's `sender_msg_key`.

Nothing is venue-specific on the server: `to_origin` is a dialog whose peer is
V.

### 4. The venue owner reads and replies (partner UI)

1. VO signs in; the UI loads V's keys from VO's User Storage.
2. The UI reads `dialog_keys` where `peer_hash = V`, unwraps each guest's
   key with V's `crypt_skey`, and reads `dialog_messages` by `dialog_hash`.
3. Replies are written as V: V's own `dialog_keys` row to G, then messages,
   with key proofs by V.

The UI holds two identities at once, VO and V, and signs each request with
the identity the rows belong to.

### 5. Notifications

No server change. The partner backend subscribes, live, to
- `dialog_keys` where `peer_hash = '<V>'`: a new dialog with V;
- `dialog_messages` where `dialog_hash IN (...)`: a new message in one.

Both are readable anonymously in `open` and `guarded`. It learns sender,
dialog, size and time (`message_id` is a UUIDv7), never content. In `trust`
it reads as B, with read sessions renewed every 5 minutes, and B needs
`device.<id>.storage.read.dialog_keys` and `.dialog_messages`.

### 6. Removing a guest

B retracts its vouches for G; G can no longer write. Existing rows stay.

### 7. Erasure on request

Done by the operator on the partner's database:
- deleting a `user_cards` row removes the rows that reference it through
  `ON DELETE CASCADE`;
- message content is ciphertext under keys only the participants hold;
- an erased venue's dialogs become unreadable once its keys are deleted from
  VO's User Storage.

`origin_bots` and `review_write_tokens` reference `user_cards` and `origins`
without `ON DELETE CASCADE`: delete a venue's rows there first, or deleting
its card fails. A guest's `user_hash` in `review_write_tokens` has no foreign
key; those rows are deleted by hand. Whether a `REVOKE DELETE`
on the application role blocks a cascade is to be checked on a test server
before this is relied on.

---

## Feedback modes

A guest writes to a venue in one of two modes. Proposed 2026-12-19; the
points marked *open* wait for the product owner.

| | Anonymous | Mystery shopper |
|---|---|---|
| Partner account | Not linked, also when G is signed in to the partner's site | Linked: the partner records `account ↔ user_hash` after a proof of G's key (Flow 2, step 2) |
| What the owner learns | The name on G's card, and the notes | Also that G is a guest the partner knows, under the partner's per-venue pseudonym, never the account itself |
| Attachments | Photos re-encoded inside the message, file name and metadata dropped (*open*: or text only) | Original files through the server's file storage, metadata kept |
| Reward | None | The owner may reward a useful note in the partner's loyalty programme, designed by the partner separately |

1. **A mode belongs to the conversation, not to a note** (*open*). The notes
   of a dialog share one `dialog_hash` and one sender: linking G reveals
   every note G wrote in it. Leaving anonymity is a new conversation under a
   new identity; a linked conversation cannot become anonymous.
2. **An anonymous identity is used at one venue only** (*open*). The venue
   sees G's `user_hash`; one hash at several venues lets their owners match
   the guest. The vault keeps several identities per session already.
3. **Files are refused by the server, not only hidden.** In `guarded`, B
   vouches for `device.<id>.storage.write.file` and `.file_chunk` only after
   the link; `PUT /file_chunk` checks the uploader's chain
   (`file_chunk_controller.ex`). In `open` anyone uploads (§ Access mode).
4. **Files in the library.** `@buckitup/pq-client` uploads (`uploadFileChunks`,
   `fileCrypto`); download, decryption and display are in BuckitUp's
   frontend (`src/lib/data/fileTransfer.ts`, `src/sw.js`). The owner's UI
   needs the download side, so it moves into the library.

---

## Venue keys

V's secret keys live in VO's User Storage, so every device VO signs in on
can act as V. A venue is an owned subaccount of its owner
([pq_subaccounts.proposed.md](pq_subaccounts.proposed.md)); a partner's client
keeps the venues its users own and nothing more of that model.

- **Slot:** a named JSON slot `origins` in VO's User Storage, one top-level
  key per venue so that two devices adding venues at once merge:
  ```json
  { "<origin_hash>": { "name": "…", "sign_skey": "<b64>", "crypt_skey": "<b64>",
                       "contact_skey": "<hex>",
                       "sign_pkey": "<b64>", "crypt_pkey": "<b64>" } }
  ```
- **Encryption and addressing:** as every User Storage slot
  (`@buckitup/pq-client/storage`, `slotId`): the root record at a uuid
  derived from VO's `crypt_skey` maps slot names to random uuids; values are
  AES-256-GCM under a key derived from VO's `crypt_skey`.
- **Removing a venue:** drop its key from the slot. User Storage keeps
  versions, so erasure also needs the operator step of Flow 7.

A device that has VO's keys (device link, backup, recovery) has V's.

---

## Dialog key derivation

`sender_msg_key` is derived as [pq_dialogs.done.md § Key derivation](pq_dialogs.done.md)
gives it: `IKM = sign_skey || crypt_skey || peer_user_hash`, salt
`buckitup/dialog-mk/v1`. `@buckitup/pq-client/dialogs` implements it, and
BuckitUp's frontend derives through it, so one identity used from both clients
derives the same keys.

---

## Client library

`@buckitup/pq-client`: the protocol without Vue, Pinia or TanStack. BuckitUp's
frontend is built on it.

- **Where:** its own repository, `Buckitup-chat/pq-library`, with its protocol
  tests, golden vectors and release workflow.
- **npm:** `@buckitup/pq-client` on the public registry, published by
  pq-library's GitHub Actions with a provenance attestation; 1.0.1 is current.
- **Licence:** GPL-3.0-only, as the repository. On the usual reading of GPLv3, a web
  UI that bundles the library and is served to users is released under GPLv3
  as well. The partner has confirmed this suits it.

Each module is an entry point of its own (`@buckitup/pq-client/<module>`).
The table is what the library covers for a partner by Phase 2. 1.0 has all
eight modules; where it departs from this document is listed in pq-library
`docs/protocol.md` § Initial requirements and acceptance.

| Module | Contents |
|---|---|
| `identity` | key generation; `user_cards` row; certificates; `user_hash` |
| `vault` | secret keys at rest under a passkey's WebAuthn PRF output; several identities per session |
| `rows` | canonical payload, signing, verification, base64 padding rules |
| `transport` | challenge; `ingest` / `ingest_each` with key proof; shape reads, live; read sessions; error mapping |
| `dialogs` | `dialog_hash`; `sender_msg_key`; key wrap and unwrap; content encryption; messages, versions, `sign_hash`; row verification |
| `origins` | venue creation and update; `origin_settings` |
| `vouch` | issue and retract |
| `storage` | User Storage slots, JSON merge, venue keys |

- Server base URL is a parameter.
- Errors are typed: a refused gate, a stale `owner_timestamp`, a missing
  parent row and a transport failure are distinct.
- Golden vectors from the backend's conformance file are part of its tests.
- Semver; a protocol change is a major version and is announced to partners.
- The vault needs a passkey with the WebAuthn PRF extension. Which devices
  have it is measured with BuckitUp's PRF probe page (chat-frontend branch
  `feat/prf-probe`); the same table holds for the partner's users.

---

## Out of scope

- Restricting a guest to one venue (needs peer-scoped grants in the backend).
- Staff access to a venue. Delegating a venue hands its full keys to a staff
  member and happens in BuckitUp's own client
  ([pq_subaccounts.proposed.md](pq_subaccounts.proposed.md) § Delegation); a
  partner's client does not delegate.
- Signing in on a partner site with a key held by BuckitUp's own app (D6).
- Sync between a partner's servers and BuckitUp's.
- The partner's screens, codes and their protocol: `pq_review_mvp_qr_flow`
  Phases 1–2 do not apply to a partner deployment.

---

## Phases

| Phase | BuckitUp | Partner | Done when |
|---|---|---|---|
| **0. Ground** | Backend: an older `vouch_tokens` row from a peer never replaces a newer one; sandboxes are not exposed on production servers; the `router.ex` CORS comment. Frontend: `sender_msg_key` per `pq_dialogs` (no `evm_skey`) — done. | Deploy a server on its domain; first owner per § First owner; `guarded`. | Partner's test client ingests a signed `user_cards` row and reads it back from a shape |
| **1. Library** | Publish `@buckitup/pq-client`; multi-identity vault | Build its UI on pre-releases | Library passes the conformance vectors; frontend tests green on it |
| **2. Venue messaging** | Venue creation, venue keys slot in the library; support | B, guest admission, guest and owner UI, notifications by shape | On the partner's test server: VO creates V; G scans a code, is vouched, writes; VO reads and replies from a second device; the partner backend is notified without content; retracting B → G stops G |
| **2b. Mystery shopper** | File download and decryption in the library | Mode choice; account link; file vouches for linked guests; files in the owner's UI; the loyalty reward | An anonymous guest's upload is refused; a linked guest sends an original photo, the owner opens it with its metadata |
| **3. Sign-in by key (R-7)** | Support | Sign-in on its site with the same-domain identity | A guest signs in with the key alone |

---

## Open questions

1. Erasure: confirm cascade behaviour on a test server (Flow 7).
2. Feedback modes: a mode per conversation or per note; one anonymous
   identity per venue; photos or text only when anonymous; the loyalty
   reward (§ Feedback modes).
