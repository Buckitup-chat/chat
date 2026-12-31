# PQ Recovery Services

## Purpose

Community backup and recovery (`chat-frontend/docs/backup-recovery-overview.md`)
runs on a contract and three services:
- a **relayer** that pays gas for signed calls;
- an **indexer** with a read API and **notifications** that warn an owner of a
  recovery started on their secret;
- **custodian nodes** that hold the node half of each secret and release it
  only once the contract says the recovery is due.

Today these are TypeScript services in `Community-secret-sharing`:
- `backitup-recovery-backend`: NestJS on MongoDB, ~3,300 lines — the relayer,
  indexer, read API and notifications in one process;
- `backitup-node`: Express on a JSON file, ~900 lines.

They run on Railway. This requirement moves all but the relayer to Elixir:
- the relayer stays the TypeScript backend on Railway, as it is (§ Relayer);
- the indexer, read API and notifications inside the chat release on every
  server;
- the node as its own OTP application, shipped with chat and updated with
  it, run on a host only after its owner opted in (§ Nodes).

The split follows what each one may and may not share with its copies
elsewhere. The indexer and read API keep their request and response
formats; the node protocol gains four changes (§ Nodes).

---

## Placement

| Service | Runs | Shares with other servers |
|---|---|---|
| Relayer, with an indexer for its own dispatches | **One per chain**: the TypeScript backend on Railway, apart from the chat servers | Nothing |
| Indexer and read API | Every server with internet | Nothing — the chain is the shared state |
| Custodian node | Every server and device that opts in | **Nothing, ever** — § Nodes |
| Notifications | Every server with internet | Nothing in the first version — § Notifications |

### URLs

Every recovery endpoint chat serves lives under one prefix, `/recovery`,
routed before the router's catch-all `get "/*path"`: `/recovery/api/...` for
the read API and notifications, `/recovery/node/...` for a node. Nothing is
added under a bare `/api`. The relayer keeps the TypeScript backend's own
paths on its own host.

| Path | Service | Served by |
|---|---|---|
| `POST /api/relayer/{add-secret, revoke-secret, reshare, set-recovery-policy, initiate-recovery, approve-recovery, approve-recovery-batch, cancel-recovery, invalidate-nonce, register-keys}` | Relayer | The TypeScript backend (Railway) |
| `GET /api/relayer/dispatches` | Relayer | The TypeScript backend |
| `GET /recovery/api/secrets`, `/recovery/api/secrets/:id`, `…/:id/guardians`, `…/:id/shares/:stealthAddress`, `…/:id/can-decrypt`, `…/:id/round-state` | Read API | The chat release, every server |
| `GET /recovery/api/meta-address`, `/recovery/api/events` | Read API | The chat release |
| `GET /recovery/api/alerts` | Notifications, in the app | The chat release |
| `POST /recovery/api/notifications/subscriptions`, `GET …/subscriptions`, `DELETE …/subscriptions/:id`, `POST …/telegram/link` | Notifications, external channels | The chat release |
| `GET /recovery/api/health` | Health of the read API and notifications | The chat release |
| `GET /recovery/node/health`, `/recovery/node/info`, `/recovery/node/shares/:id`; `POST /recovery/node/shares`, `/recovery/node/shares/:id/release` | Node | The node application, reached through the chat endpoint (below) |
| `GET /recovery/tunnel` (WebSocket); `/recovery/via/:node_id/*` | Gateway to a node behind NAT | The chat release on a gateway server (`pq_recovery_node_gateway`) |

The chat endpoint routes `/recovery/node/*` to the node, before its
catch-all: forwarded to the node's localhost listener in the own-process mode,
dispatched in the VM in the chat-VM mode (§ Two ways to run). That holds
wherever the chat release runs: behind a reverse proxy on staging, or
terminating TLS itself on a device.

A client keeps a base URL per service — `https://<relay host>` for
the relayer, `https://<host>/recovery` for the read API, and a node as
`<id>@https://<host>/recovery/node`, or
`<id>@https://<gateway>/recovery/via/<id>` behind a gateway — and the SDK and harness, which call
`/api/...` and `/health`, `/shares` relative to a base, need no change of
paths. Configuration keeps the TypeScript services' variables and their
meaning, under a `RECOVERY_` prefix where a name is taken (`PORT`).

### Relayer — one, and it stays TypeScript

The relayer is not ported. It stays the TypeScript backend on Railway
(`backitup-recovery-backend`), with its own indexer for its dispatches, its
paths (`/api/relayer/...`) and its configuration. Nothing in chat or the
firmware depends on it: the client calls it, and every other service reads
the chain.

The relayer holds a hot wallet, the dispatcher, and is the only writer of its
nonce (`backitup-recovery-backend` README: one instance). Two relayers on one
key break each other's nonces. It needs no user data, and it is not a trust
anchor: the contract checks every signature.

**It is a single point of failure until the client can do without it.** The
fallback — the relayer URL as configuration, and a client that signs and pays
its own gas — is in the client plan (`chat-frontend` plan §7.0), not in the
client. Until it ships, a relayer outage stops every recovery action,
including the owner's veto (`cancel-recovery`) during a timelock.

- **What it must keep doing**, as the TypeScript relayer does with
  `backitup-recovery-backend` #4 (nonce and hourly gas budget):
  - one process owns the nonce: a local counter, nonce and fees read in one
    batch, up to three re-signs on a collision;
  - claim before send: an idempotency key per payload, so *N* parallel copies
    of one payload cost one transaction (audit R-H2), and a vote already cast
    answers `409`;
  - dispatches reach a final state: its indexer marks a dispatch processed,
    and a sweep fails one stuck past its deadline;
  - limits: `MAX_GAS_PER_CALL`, `GAS_BUDGET_PER_HOUR`,
    `CALLS_PER_CALLER_PER_HOUR` and `CALLS_PER_HOUR`.
- **Cold standby, not hot.** A second host may hold the key switched off. It
  is started by hand only after the first is confirmed down.
- **Later: an Elixir relayer.** A port would be its own release on its own
  machine, never in the chat release. Nothing here depends on it.

### Indexer and read API — on every server

Each server reads the contract's events itself and keeps them in its own
Postgres tables. Two servers that index the same blocks hold the same rows,
so nothing is replicated.

- **Endpoints**, with the TypeScript read API's bodies and responses:
  - the read paths of § URLs, under `/recovery/api/secrets`,
    `/recovery/api/meta-address`, `/recovery/api/events` and
    `/recovery/api/health`.
- **The tables are local:** not Electric shapes, not in peer sync, not in
  `user_storage`. Per deployment: `CHAIN_ID`, `RPC_URL`,
  `SECRET_RECOVERY_ADDRESS`, `KEY_REGISTRY_ADDRESS`, `START_BLOCK`.
- **A device indexes only while it has the internet** (§ On a device:
  started by connectivity).

---

## Nodes

A node holds one share of the node half of `S`. The node half alone reveals
nothing, and the friends' half alone reveals nothing. What the node plane
buys is a second, independent party that releases only to the recipient the
contract elected, after the timelock. That is worth exactly as much as the
nodes are independent of each other and of us.

### The rule: a node's shares never leave it

A share deposited with node A is stored by node A and by nothing else:
- not in an Electric shape;
- not in peer sync between devices;
- not in `user_storage`;
- not on a "backup" server.

A replicated node store turns every server into a holder of every node's
share, and the node threshold into a formality. Durability comes from the
threshold instead: a secret split *k*-of-*n* across nodes survives the loss of
*n − k* of them.

**Storage.**
- Shares go in a local Postgres table outside the Electric registry, each
  stored as it arrived: the deposit's ECIES to the node key (§ Endpoints,
  messages and gates). There is no separate share-encryption key; the node
  opens a share only to check a deposit and to answer a release.
- The node key and the node's id live in the node's
  **key store**, apart from the shares, so a Postgres dump alone yields
  nothing. The key store is AdminDB when the node runs in the chat VM, and the
  node's own CubDB file when it runs as its own process (§ Two ways to run).
- In the chat VM the share table and the spent nonces stay in the Postgres of
  the **internal** storage unit, whichever unit is the `Default`: on the
  device's internal storage, as AdminDB is. Attaching or pulling a main drive
  changes neither what the node holds nor which nonces it refuses.
- While main is the `Default`, the `main ~> internal` link can fill the
  internal storage (`pq_storage_units` § Internal overflow). A full internal
  disk then stops deposits and releases (each release spends a nonce), even
  with room on main. Handling a full disk is out of scope here and tracked in
  [#613](https://github.com/Buckitup-chat/chat/issues/613#issuecomment-7796827009).
- Neither the shares nor the key reach another drive: no `Link` plan carries
  the share table, and the key store is single-drive today (for AdminDB:
  `pq_access_gating`, Open question 3). Losing the internal storage is losing
  the node, and the threshold covers that.
- The share table (the internal unit's Postgres) and the key store (AdminDB)
  are separate databases on the same storage, and either can be lost alone:
  - If only Postgres is lost (platform runs `initdb` again when `PG_VERSION`
    is missing), the node keeps its id and endorsement and holds nothing:
    `/health` answers `secrets: 0`, and the holding check
    (`GET /recovery/node/shares/:id` answers `404`) shows the loss.
  - If only the key store is lost, the node gets a new key and id and needs a
    new endorsement, while the old shares stay in Postgres and no longer open.
    It must not count them or report them as held. So each share names the
    node id it was made for, and the node looks only at those of its present
    id: a new deposit of the same secret, whatever its version, goes beside
    the old share. The old shares are kept, and are held again if the lost key
    comes back. Shares stored before they named an id are tried with the node
    key when the node starts; those that do not open are not held.

**The node id is derived from the node key**: `n_` + lowercase hex of the first
16 bytes of `SHA3-256(node public key)`. The key is a secp256k1 key the node
generates and keeps in its key store. Nobody can
claim another node's id without its key, and a node that loses its key loses
its id together with its shares — the threshold covers both.

### Endpoints, messages and gates

The protocol is the TypeScript node's v2 with these changes, which make it v3:

- **`GET /recovery/node/info`** returns the node's descriptor (§ Choosing nodes).
- **`GET /recovery/node/shares/:id`** answers `{version}` while the node holds a promoted
  share for `id`, and `404` otherwise. Who holds a share of a public secret id
  is not secret, and the owner's client needs it to see a holding lost to a
  wipe (§ Choosing nodes).
- **A release is encrypted to the requester.** The node recovers the public
  key from the request's signature, checks that its address is the candidate
  for whom `canDecrypt` holds, and returns the share as ECIES to that key —
  the SDK's ECIES. A signed request relayed to the node by anyone else yields
  that relay nothing. Overview §4 already says it: nodes encrypt their share to
  the ephemeral key.
- **A deposit is encrypted to the node.** In v2 the share travels in the
  clear inside TLS, so whatever terminates TLS — chat, which proxies
  `/recovery/node/*`, or a reverse proxy in front of it — reads every share
  deposited through it, and the own-process mode would protect only shares
  already stored. In v3 the client encrypts the share with the SDK's ECIES to
  `node_pubkey` from the descriptor it has already verified (§ Choosing
  nodes). Whoever carries the deposit sees ciphertext only. The node key is
  used both to sign descriptors and to decrypt deposits; a separate deposit
  key would add a field and buy nothing here.
- **Messages name the key-derived id.** The SDK's
  `Backitup node share deposit v2` and `… request v2` become `… v3`, otherwise
  unchanged: the node id, a single-use nonce, a timestamp and, for a deposit,
  the share's digest.

**The wire forms of v3.** Every implementation — the node, the SDK, the
client — produces and checks exactly these:

- **The node key** is secp256k1. Its public key, where it is hashed or sent, is
  the 33-byte compressed SEC1 form; the id is `n_` + lowercase hex of the first
  16 bytes of `SHA3-256(that)`.
- **The descriptor** (`GET /recovery/node/info`) is JSON:

  ```json
  {"id": "n_…",
   "urls": ["https://<host>/recovery/node", "https://<gateway>/recovery/via/n_…"],
   "chain": "eip155:11155111", "contract": "0x…", "operator": "u_…",
   "issued_at": 1791200000,
   "node_pubkey": "0x02…", "node_sig": "0x…", "operator_sig": "<base64>"}
  ```

  - `urls` is a non-empty list of base URLs, each canonical as in `node_set`
    (`pq_recovery_shares` § Re-issuing), in the owner's order of preference:
    the node's direct URL, gateway URLs (`pq_recovery_node_gateway`), or
    both. In the signed bytes they are joined by a single space (a URL
    contains none). `chain` is the CAIP-2 id; `contract` is lowercase;
    `issued_at` is unix seconds, written in the signed bytes in decimal.
  - `node_sig` is ECDSA over secp256k1 of `SHA3-256(signed bytes)` (§ Choosing
    nodes), as `r || s`, 64 bytes, low-s, `0x` hex. A client checks it under
    `node_pubkey` and that `node_pubkey` hashes to `id`.
  - `operator_sig` is ML-DSA-87 over the signed bytes, padded base64, checked
    under the `sign_pkey` of the operator's verified card. A node that has no
    endorsement yet answers `null`, and is not offered.
- **Deposit and release** keep v2's routes under `/recovery/node` and v2's
  texts with `v3` and the key-derived id: `Backitup node share deposit v3`
  and `Backitup node share request v3`, each line as in v2, signed as an
  EIP-191 personal message.
- **A deposit** is `{"id", "version", "share_ecies", "ts", "nonce", "sig"}`.
  `share_ecies` is the SDK's ECIES of the share's UTF-8 to `node_pubkey`, in
  the same form as a release's below. The signed message still carries
  `sha256` of the **plaintext** share, as in v2. The node decrypts, recovers
  the signer from the text with the digest of the share it opened, and stores
  `share_ecies` unchanged. A deposit it cannot decrypt is `400`. A share other
  than the one signed recovers another address: on chain that is
  `401 owner_mismatch`, and before the chain it is filed under an address that
  is never promoted.
- **A release** answers `{"nodeId", "version", "share_ecies"}`. `share_ecies`
  is the SDK's ECIES (eccrypto) of the share's UTF-8 to the public key
  recovered from the request's signature, as lowercase hex of
  `iv(16) || ephemeral public key, compressed (33) || mac(32) || ciphertext`:
  - `Px` = the x coordinate of ECDH(ephemeral, recipient), **32 bytes,
    zero-padded** — eccrypto's JavaScript fallback strips leading zeros, which
    fails one release in 256 against any other implementation;
  - `SHA-512(Px)` splits into the AES-256-CBC key (first 32 bytes) and the
    HMAC-SHA-256 key (last 32);
  - the MAC covers `iv || ephemeral public key, uncompressed (65) || ciphertext`.
- **A holding** (`GET /recovery/node/shares/:id`) is `{"version"}` for a
  promoted share; a staged claim is not a holding and answers `404`.

**Every gate of the TypeScript node stays part of the contract:**
- a timestamp older than the window, or more than 30 s in the future, is
  refused;
- a nonce is used once;
- a deposit is accepted only while the secret's round state is `None` or
  `Expired`. The round state is read at one block before the write, so an
  `initiateRecovery` mined between that read and the write does not stop the
  deposit, as in the TypeScript node; using that window needs the owner's key.
  A deposit reads the chain at the head block; a load-balanced RPC whose
  backend lacks that block answers `503`, and the client retries;
- a deposit at a version below the stored one is `409`;
- a release only while `canDecrypt` holds for the requester, read from the
  chain at that moment;
- an unreachable chain is `503`, never "the secret does not exist";
- a pre-chain deposit is filed under its signer and promoted when the secret's
  real owner appears on chain.

The `backitup-node` tests port with it.

### Who runs nodes

Every BuckitUp device can run the node module, and a device belongs to its
owner. Our own servers run nodes too.

**A node needs the internet both ways.**
- **Inbound:** clients reach it at one of its `urls`: its own canonical
  `https://` name, or a gateway's (below). A node reachable at none is never
  offered (§ Choosing nodes).
- **Outbound:** it reads the chain. A deposit checks the round state and a
  release reads `canDecrypt`. Each answers `503` while the chain is
  unreachable.

A node on a device without the internet would never be offered and could
accept no deposit. On a device the node therefore runs only while the device
is online, and starts again each time the internet comes back (§ On a device:
started by connectivity).

A node that goes offline for a while keeps what it holds and serves again
once it is back. If it is offline during a recovery round, it is absent from
that round, and the threshold covers that (*n − k*).

**A device behind NAT** has the internet but no public name. It opens
outbound tunnels to one or more **gateways**, chat servers with a public name,
and each gives the node a URL `https://<gateway>/recovery/via/<id>`. Who may
use a gateway, the tunnel, and the rule that no gateway may cut a threshold
are in `pq_recovery_node_gateway`. A gateway learns no share and cannot
impersonate the node; it can cut the node off, and log who called it and
when. A device with a port forward or a public IPv6 address lists its own URL
instead, or beside its gateways.

Two different risks bound what a node set is worth, and they have different
answers.

**Who holds the disks.** Shares sit on the disks of whoever hosts the node. A
breach of that host, a compelled operator or a dishonest admin reads them
directly, at once, silently, and for every secret already deposited — no code
change needed. The answer is that no single operator holds a threshold of a
secret's nodes (§ Choosing nodes).

That answer counts operators, not hosting providers. Nodes of different
operators on one cloud provider share that provider's reach, and nothing a
node publishes proves where it runs. An owner choosing nodes should spread
them across providers.

**Who ships the code.** Every node runs code we release, and in v1 it is
updated with chat (or, on a device, with the firmware). A malicious release
reads everything its node holds, and reaches every node that updates. In v1
nothing but the threshold across operators limits that: a bad release is
caught only once enough nodes run it. § The trust ceiling says the same of
the host.

**Later: code approval.** A node could run only the code its owner approved:
the node code versioned and signed on its own, apart from chat, with
`code_version` and `code_hash` in the descriptor's signed bytes, a loader that
starts only the endorsed version, a published stop list and list of
reproducible builds, and staged rollouts. Then a chat or firmware update would
never change what a node runs. v1 leaves all of it out. The descriptor's
signed bytes carry a format line (`buckitup/recovery-node/v1`), so adding the
code fields is a new format, not a change of this one.

**Nothing opted in, nothing runs.** A node starts only once its owner has
endorsed it and vouched for the server's KeyWitnessBot (§ The owner's
endorsement). A fresh device, or one whose owner
never opted in, starts no node. The share store carries a format version; a
newer node migrates it forward only, and an older one refuses a store newer
than it knows.

### The owner's endorsement

The owner endorses a node from a **chat-frontend screen**, because the
owner's ML-DSA key lives in the browser. The LiveView admin has no access to
that key. The endorsement goes over HTTP:

```
1. GET  /recovery/node/endorsement/draft
        → {id, chain, contract, node_pubkey, url_candidates, current,
           device_id, key_witness_bot: {user_hash, sign_pkey}}
2. the owner picks the urls (direct, gateways) and confirms
3. the client builds the signed bytes itself and signs them with ML-DSA-87,
   and signs the vouches for the KeyWitnessBot
4. POST /electric/v1/ingest, the vouches
5. POST /recovery/node/endorsement
        {operator, urls, issued_at, operator_sig}
6. chat checks the vouches; the node checks, stores, and starts serving if it
   was not
7. GET  /recovery/node/info → the descriptor with both signatures
```

- **The client builds the bytes.** It builds the signed bytes (§ Choosing
  nodes) from the fields it shows. It never signs bytes the server prepared.
  Otherwise a compromised chat could get another node's id or a gateway the
  owner did not pick signed under the name of the one on screen.
- **The owner picks the URLs.** `url_candidates` offers the node's direct URL
  if it has one and the gateways it may use (`pq_recovery_node_gateway`
  § The descriptor names several URLs); the owner may add a gateway by URL.
  A change of gateways is a new endorsement.
- **The endorsement authenticates itself.** The POST needs no session and no
  proof of possession, because only the owner can produce a valid one. The
  node accepts it only when all of these hold:
  - `operator` is the device owner of `pq_access_gating`;
  - `operator_sig` verifies under the `sign_pkey` of that owner's card over
    bytes built from **the node's own** id, chain and contract and the
    posted `urls`;
  - every gateway URL in `urls` ends in the node's own id;
  - `issued_at` is newer than the stored endorsement's, and at most a day
    ahead of the node's clock.

  Anything else is refused and changes nothing. A replayed endorsement is
  never newer than the stored one.
- **The owner vouches for the KeyWitnessBot.** A node holds key shares, so its
  server must be able to alert their owners (§ KeyWitnessBot). The owner signs
  two vouch tokens for the bot, `device.<device_id>.storage.write.dialog_keys`
  and `device.<device_id>.storage.write.dialog_messages`, and nothing wider.
  They are sent first: `vouch_token` ingest is never chain-gated.
  - Without a live vouch from the owner for both, the endorsement is refused
    as `witness_not_vouched` and changes nothing. A wider vouch from the owner
    that covers both counts. The check reads the unit the vouches are written
    to, so an endorsement sent once their ingest has answered finds them.
  - It is required in every access mode, `open` included: a switch to
    `guarded` or `trust` must not silence the alerts.
  - It is a condition of running, not only of endorsing. Revoking it opts the
    node out, as a change of owner does: the node and its tunnels stop, it
    takes no deposits and **releases no shares**, even during a recovery. The
    key, shares and endorsement stay, and a new vouch starts it again. A node
    endorsed before this rule stays down until its owner vouches.
  - Chat checks it (`Chat.Recovery.Node`); `apps/custodian` knows nothing of
    vouches. In the own-process mode chat does not forward an endorsement, a
    deposit or a release without the vouch and answers for the node. It cannot
    stop the node's process, which is reachable only on localhost.
  - While the database cannot confirm the vouch, an endorsement, a deposit or a
    release is refused as `503 store_unavailable`: the last answer may be from
    before a revocation. A running node is not stopped for it, and the reads go
    by the last answer.
  - The vouch is checked again when one for the KeyWitnessBot is written, by
    ingest or by sync, when a drive is attached or ejected, as the vouches of
    the new Default unit count from then on, and every 5 min.
- **Only the device owner is the operator.** An endorsement by any other
  account is refused. On our servers, the owner is the account of our set
  that owns the server, and it endorses through the same screen.
- **In the own-process mode** chat proxies both routes to the node's local
  endpoint (§ Two ways to run). The endorsement authenticates itself, so the
  proxy cannot forge or change one.
- **Later:** an endorsed descriptor could also travel as a signed PQ record
  through Electric. Then a node could be endorsed while its host is offline,
  and clients could find nodes through a shape. Nothing in this flow depends
  on that.

### The facade

```
Custodian.Supervisor              started once the owner has endorsed the node
  ├─ Custodian.Store
  └─ Custodian.Api

ChatWeb recovery node controller → Chat.Recovery.Node.call/2 → Custodian.call/2 → the node
```

The node is a library of its own, `apps/custodian`, which knows nothing of
chat. The application that runs it tells it at boot what it runs on
(`Custodian.Host`: the repo, the key store, the deployment, the owner,
the clock, the connectivity); chat does so in
`Chat.Recovery.Node`, the node's own release in `CustodianNode.Supervisor`.

Controllers call `Chat.Recovery.Node.call/2`, which in the chat-VM mode is a function
call and in the own-process mode an HTTP call to the node's localhost
listener (§ Two ways to run). With no node running, it answers `503` for
deposits and releases, and `/info` says why: not endorsed, the KeyWitnessBot
not vouched for (`witness_not_vouched`), offline, or a share
store this version cannot use (`store_unusable`: another format, or shares made
for a key the node no longer has). A running node
answers `503` too when it cannot answer now: the chain does not answer
(`chain_unreachable`), or its store does not, a stopped Postgres or a full
disk (`store_unavailable`). The node's tree
starts when a valid endorsement is stored and, on a device, the device is
online. It starts again on every boot, and on a device on every return online
(§ On a device: started by connectivity).

### Two ways to run

The same node application runs in one of two modes, chosen per host. The
endorsement is the same in both.

| | **Own process** (our servers) | **In the chat VM** (devices) |
|---|---|---|
| Process | a separate BEAM running the node release, **not connected to chat by distributed Erlang** | the node's tree in the chat VM |
| Postgres | its own connection under **its own Postgres role**, granted only its share table; chat's role cannot read that table | `Chat.Repo` |
| Key store | the node's own CubDB file | AdminDB |
| Talks to chat | HTTP on localhost only: the `/recovery/node/*` proxy and a local endpoint that takes the owner's endorsement | function calls |
| What it protects | with its own OS user, a code execution in chat does not reach the shares or the key | nothing; no isolation from chat |

**No distributed Erlang between chat and the node.** Nodes that share a cookie
trust each other completely: either can run any code on the other
(`:erpc.call/4`, `:sys.get_state/1`), so a clustered node is isolated from
chat no more than one in the same VM, at the cost of a second VM.

#### Running the node in its own process

The node's release is an application of its own, `apps/custodian_node`: the
library `apps/custodian` with a repo, a key file and a listener, and nothing of
chat. On chat's side `RECOVERY_NODE_MODE` picks the mode: `vm` (the default,
devices) or `proxy` (a server). Chat as `proxy` runs neither the node nor its
tunnels, whatever endorsement its AdminDB still has.

**A server's mode is chosen before its first deposit.** The two modes keep the
node key in different places and nothing carries it over: shares made for the
key of one cannot be opened with the key of the other.

- **The release.** `MIX_ENV=prod mix release` in `apps/custodian_node` builds
  it, `bin/custodian_node start` runs it. It sets `RELEASE_DISTRIBUTION=none`
  and refuses to boot with distributed Erlang on. Its environment is listed in
  `CustodianNode.Config`: the deployment (`CHAIN_ID`, `RPC_URL`,
  `SECRET_RECOVERY_ADDRESS`), `RECOVERY_NODE_OWNER`, `RECOVERY_NODE_DIR`,
  `RECOVERY_NODE_PORT` and `DATABASE_URL`. A missing one fails the boot.
- **Its OS user and files.** It runs under its own OS user. Its key store is
  a CubDB file in `RECOVERY_NODE_DIR`, a directory made readable by that user
  only (`Custodian.KeyStore.CubDb`). The node makes no key while
  `recovery_node_shares` has rows: those were made for another key, of a node
  that ran in the chat VM or whose directory is lost. It stays down
  (`store_unusable`), and so does the endorsement draft.
- **Its Postgres role.** Its `DATABASE_URL` names its own role. Chat's
  migrations create the node's tables, so after them a superuser runs
  `CustodianNode.Isolation.run/2` once (its docs have the command, which
  takes the superuser's `DATABASE_URL`): the node's role owns
  `recovery_node_shares`, `recovery_node_nonces` and `recovery_node_meta`,
  and chat's role and `PUBLIC` have no grant on them. A later migration of
  these tables runs as a superuser. Do not run all of chat's pending
  migrations as one: the tables they create would belong to it and not to
  chat's role; the deploy step is defined in #1070. The node finds an
  older store by asking again with backoff: no `"storage"` message reaches
  its VM.
- **HTTP on localhost only.** The node listens on `127.0.0.1:RECOVERY_NODE_PORT`
  (`4401`), `POST /call` with `{op, args}` (`Custodian.Listener`). Chat as
  `proxy` sends every `Chat.Recovery.Node.call/2` there (`RECOVERY_NODE_URL`,
  `Custodian.Remote`), so `/recovery/node/*` and the endorsement routes are
  the same in both modes. A node that does not answer is `503`
  `not_running`, `unreachable`. The listener takes no credentials: a process
  on the host that calls it cannot make itself the owner (below), and
  everything else it runs is already public through `/recovery/node/*`. The
  node answers a slow chain itself, before the proxy gives up on it: a chain
  read takes up to 6 s, a deposit makes three, the proxy waits 30 s.
- **The owner.** The node cannot read chat's owner record, so
  `RECOVERY_NODE_OWNER` names its owner's `user_hash`; the node does not boot
  without it. Chat's proxy posts the owner's `sign_pkey` with each
  endorsement, overwriting whatever a client posted, and the node takes only
  the key that hashes to the configured owner, else `not_owner`
  (`Custodian.Owner`). So a chat that runs foreign code cannot hand the node
  to another operator, not even before its first endorsement.
- **Changing the owner.** Change the variable, restart the node, and have the
  new owner sign an endorsement. The old endorsement is no longer in
  force, so the node does not serve until then. The key and the shares stay. A new
  `sign_pkey` is a new `user_hash`, so it is a change of owner too.
- **The URL candidates** of the draft come from chat's endpoint and peers:
  chat adds them to the node's draft.
- **No tunnel.** A server is reachable: the node runs no tunnel client
  (`pq_recovery_node_gateway`).

**Why devices run it in the chat VM.** On Nerves everything runs as root, and
whoever controls the firmware controls the disk (§ The trust ceiling). A
separate process, Postgres role and file there protect nothing and cost a
second VM on a Raspberry Pi.

### The trust ceiling

The node is part of the chat release or the firmware, which we update. A
malicious chat release or firmware can change the node's code or read the
share table and the key store directly. Code approval (§ Who runs nodes,
Later) would protect against an honest release changing a node's code
without its owner; nothing protects against a malicious release of what
hosts the node.

- **On our servers** the own-process mode adds isolation from chat, so a chat
  compromise alone does not reach the shares.
- **On a device** there is no hardware root of trust: the ceiling is the
  firmware, whatever the mode.

The threshold across operators (§ Choosing nodes) is what bounds this: one
host's firmware reads one node's share, never a threshold of them.

### Choosing nodes

The owner chooses which nodes hold a secret's node half. The client offers a
default set and checks any choice.

**A node says who runs it.** `GET /recovery/node/info` returns a descriptor:
- the node id, its URLs, the chain and the contract it serves, its operator's
  `user_hash`, and an `issued_at`;
- the node's signature over all of these, by the node key. The id is derived
  from that key, so the descriptor — the operator included — is bound to the
  node, and nobody can re-endorse it;
- the operator's endorsement: an ML-DSA-87 signature over the same bytes by
  the device owner of `pq_access_gating`, made from the owner UI, which only
  that owner reaches. The client verifies it under the `sign_pkey` of the
  owner's verified card.

Encoding: the signed bytes are the UTF-8 of
`"buckitup/recovery-node/v1\n" || id || "\n" || join(urls, " ") || "\n" || chain || "\n" || contract || "\n" || operator_user_hash || "\n" || issued_at`.

A newer `issued_at` replaces an older descriptor, so a device that changes
hands gets its new owner's. Descriptors are public metadata: the client
gathers them from the nodes it knows — the servers it syncs with, the devices
it has met, a URL typed in — and they may sync like any public record. Shares
do not (§ The rule).

**An operator is an account or a set of accounts.** A person is one account.
An organisation is the set of accounts it publicly associates with its brand:
nodes whose owners are in the set are one operator's. BuckitUp is such an
organisation, under the same rules as anyone's: each of our servers is owned
by an account of our set. Where and how sets are published is open (Open
question 1). Until it is, the client build carries BuckitUp's set — the one
set we vouch for ourselves — and every other account counts as its own
operator.

**A node is offered only when** its descriptor verifies, it serves the
secret's chain and contract, every URL is a stable `https://` name (not a
`.local` name or a bare IP), and it answered `/recovery/node/health` recently
at one of them. A client calls the URLs in order and falls through to the
next, with a new nonce (`pq_recovery_node_gateway` § The client).

**The rules for any set:**
- **Count operators, not nodes.** Three nodes of one operator are one party.
  The client refuses a set in which one operator holds a threshold of the
  nodes — ours included.
- **No node of a guardian's operator.** One party holding both a guardian
  share and node shares collapses the two planes the scheme splits. The client
  refuses a node whose operator includes any guardian of the same secret: the
  `user_hash` behind each accepted invitation, checked against every account
  of the node's operator.
- **No gateway operator cuts the threshold.** Nodes reachable only through
  one operator's gateways count as that operator's for reachability
  (`pq_recovery_node_gateway` § Choosing gateways).
- **A threshold of at least 2 and a spare**, suggested as 3 of 5 rather than
  3 of 3.

**The default set** is built from the nodes the client knows, not from a
published list:
- the offered nodes, without those the rules exclude for this secret;
- **one node per operator**, so count-operators holds by construction and
  BuckitUp contributes at most one;
- up to five nodes, the threshold a majority (`⌊n/2⌋ + 1`), at least three
  nodes.

With fewer than three operators to draw on, the backup screen says how many
more are needed and asks the owner to add nodes: their contacts' devices, or a
URL. One node per operator limits a hosting provider's reach only as far as
operators use different providers; nothing a node publishes proves where it
runs.

**After the backup:**
- **Holdings are watched.** The client asks each node `GET /recovery/node/shares/:id`
  periodically, so a node that lost the share shows as lost even if it is up.
  When the losses eat into the spare, it prompts a reshare.
- **The set travels with the shares,** committed. `node_set` rides in
  `recovery_share` and comes back in `recovery_share_return`, and its hash is
  in `split_root` (`pq_recovery_shares` § Re-issuing). A recovering device
  verifies the set against the root before it contacts any node.

What the checks cannot see is one person behind two accounts. They stop honest
mistakes; whom to trust stays the owner's judgement.

---

## On a device: started by connectivity

On a server the indexer, notifications and node start with the release, by
configuration and, for the node, by its endorsement. On a device
configuration only allows them. The indexer, notifications and an endorsed
node run **while the device has the internet**. They start when the internet
appears and stop when it goes. A device that never gets the internet runs
none of them. The read API stays up regardless.

- **The signal.** `Platform.Network.InternetMonitor` checks the internet
  once per link, on `eth0` only (`wlan0` is the device's access point,
  without a gateway). When eth0's `lower_up` becomes true it waits about
  15 s, then tries well-known public hosts in turn with
  `VintageNet.Connectivity.TCPPing`. The first that answers or refuses means
  online. If none answers it retries a few times with backoff over the first
  couple of minutes, then checks again every 15 min while eth0 stays up, so
  a router whose uplink comes up later (after a power outage, the router and
  the device boot together) is still noticed. eth0 going down means offline
  at once and cancels any pending check. VintageNet's own `connection` is
  not used, because its checker probes every 30 s. The platform sends each
  change to chat over the chat bridge as
  `{:platform_response, {:internet, true | false}}` on `"platform->chat"`,
  and answers chat's `:internet_state` with the current state, so a chat
  restart does not miss it. If the router loses its uplink
  while the cable stays plugged in, the device stays online until the link
  drops (see below: being online only means the device may try).
- **Debounced.** The eth0 link can flap, for example on a loose cable. The
  services start once the device has been online for a short while
  (default 10 s) and stop once it has been offline as long (default 30 s).
  They never start and stop on every flap.
- **One switch.** `Chat.Recovery.Connectivity` holds the debounced state and
  starts or stops children under a `DynamicSupervisor`: at most one indexer
  with its notifications, at most one node, and one tunnel per gateway in
  the node's `urls` (`pq_recovery_node_gateway` § On the device). The node
  and its tunnels need a stored endorsement and the owner's vouch for the
  KeyWitnessBot as well: online without either starts no node, and an
  endorsement stored while offline takes effect once online. The vouch is
  watched while offline too, so one revoked over LAN starts no node later.
- **The RPC can fail while the interface is up.** Being online only means
  the device may try. An RPC error backs the indexer off (exponential, up
  to a few minutes), and the node answers `503` for deposits and releases
  (§ Endpoints, messages and gates). Neither stops, and neither counts the
  error as being offline.

### The indexer across offline periods

- **Resumes where it stopped.** The last indexed block is stored in
  Postgres with the events, in one transaction. Every restart goes back
  `REORG_DEPTH` blocks (default 64) from that point and re-reads them: after
  a reboot, after an offline period, or after a crash. Inserts are
  idempotent, keyed by the chain, transaction hash and log index. The first
  start reads from `START_BLOCK`.
- **Catching up alerts nothing.** A device back after days re-reads old
  events, and a round looks live until its cancellation is read too. No alert
  goes out until the index is up to the chain's head (§ Only live rounds
  alert).
- **The read API while offline or behind.** The read endpoints keep serving
  what is indexed, except the alerts (§ Only live rounds alert).
  `GET /recovery/api/health` reports `indexing` (true or
  false), `indexed_block` and `head_block` (the last seen), so a client can
  tell stale data from current data. Its `status` is `ok` only if the indexer
  read the chain in the last 60 seconds. Until something was indexed, the
  endpoints that read the index answer `503`, not an empty list. A client that needs the current round
  state reads the chain itself (§ In the app).

### The node across offline periods

- **Shares stay where they are.** Stopping the node stops its tree and
  nothing else. The share table and the key store are untouched, and the
  node serves them again once it is back online.
- **While offline the node is down, not gone.** `/recovery/node/*` answers
  `503`, the same as with no node running (§ The facade). A client's
  `/recovery/node/health` check fails, so the node is not offered for new
  backups. A holding check (`GET /recovery/node/shares/:id`) cannot reach
  it, and the client shows the holding as unknown, not as lost.
- **A recovery round while the device is offline** goes without this node,
  and the threshold covers that (*n − k*, § Who runs nodes).
- **Nonces across a stop.** Single-use nonces are stored in Postgres, not in
  memory, so a nonce seen before a stop is still refused after it. The
  timestamp window bounds how long they are kept.
- **The clock.** A device that booted offline may lag, and would refuse valid
  requests as being from the future. Once online it asks NTP and the chain's
  latest block, then again every hour, or every minute while NTP does not
  answer; the bigger time wins and the clock only moves forward.
  - NTP is real time. From then on a client cannot push the clock more than
    60 s past it.
  - A block may be long past, so its time is only a lower bound: clients can
    still correct the clock. One more than a year ahead of the clock is ignored.
  - TLS checks certificates against the system clock, which is set only at boot.
    So on a device whose system clock lags, HTTPS to a server with a newer
    certificate fails until a reboot, the block's time over an `https` `RPC_URL`
    included ([#1095](https://github.com/Buckitup-chat/chat/issues/1095)).

---

## Notifications

An owner must hear of a recovery on their secret within the timelock, or the
veto decorates nothing. With a copy of the service on every server, the
question is how they hear it once.

### One event, one id

Every server sees the same on-chain event and names it the same way:

```
event_id = chainId ":" contract ":" secretId ":" round ":" type
type ∈ { RECOVERY_STARTED, QUORUM_REACHED }
```

All values are lowercase hex or decimal, so the string is equal on every
server.

### Only live rounds alert

An event alerts only while its round is still live at sending time: state
`Voting`, `TimeLock` or `Window`. The window still counts: while it is open,
the owner's cancel still takes the recipient's decrypt right away (a share
already decrypted stays decrypted). An indexer catching up
from `START_BLOCK`, or a device back online after days, re-reads old events
and sends nothing for rounds that are over. A false alarm on the veto path
trains owners to ignore the real one.

So alerts wait for the index, on every channel and in the app:
- they go out while the indexer had every block up to the chain's head within
  the last 10 minutes. A shorter RPC failure holds nothing back. The 10 minutes
  end at once when the indexer finds more blocks missing than one pass reads:
  alerts then wait until it has caught up;
- there is no deadline: while the RPC is down for longer, alerts wait;
- a restart of the indexer, which every offline period of a device ends with,
  starts over: the head must be reached again;
- each unit's database has to be caught up itself, whatever was reached in
  another, and a drive plugged in anew starts over;
- a waiting alert is late, not lost. It spends no attempt, and goes out once
  the index has caught up if its round is still live. The log says when alerts
  start and stop waiting;
- the head is what the RPC node says it is. A node that itself lags behind the
  chain cannot be told from a current one, unless it is behind the index.

### In the app: one alert at any number of servers

Alerts for the app are derived from the index, not from subscriptions:
- `GET /recovery/api/alerts?wallet=&ts=&sig=` (proof by the owner key, as the current
  notifications read) returns one row per live `event_id` on secrets owned by
  `wallet`, with `eventId`, `chainId`, `contract`, `secretId`, `round`, `type`,
  `executeAfter` and `expiresAt`;
- every indexing server returns the same rows for the same blocks, whether or
  not the owner subscribed there, and `503` while its alerts wait for the index;
- the client keys them by `event_id` and shows each once;
- the client also reads its own secrets' round state from the chain, so the
  alert does not depend on any server being up.

This replaces today's `GET /api/notifications?wallet=` of the TypeScript backend for the app. That
endpoint returns one row per subscription and nothing on a server where the
owner has none.

### External channels: one sender per subscription

A subscription (Telegram, webhook; later e-mail, SMS) is held by the server
where the owner made it, and **only that server sends it**.

- Subscriptions are not replicated in this version. Another server never sees
  one, so it cannot send a duplicate.
- Telegram fixes this anyway: a bot token belongs to one server, and two
  servers cannot both poll one bot.
- The sent-log key is `event_id ":" subscription_id`, unique in Postgres, so
  neither a restart nor re-indexing repeats an alert logged as sent. Delivery
  is **at least once**: when the process or the database fails after the
  channel took the message, or the answer comes too late, the alert is sent
  again. For an alert a repeat is better than a loss.
- Subscriptions, the sent-log and Telegram link codes stay in the internal
  unit's Postgres, whichever unit is the Default, as the share table does. They
  are not copied to other drives.
- **Redundancy is the owner's choice.** An owner who wants an alert to survive
  one server going down subscribes on two servers and gets two messages — on
  purpose.

#### Subscribing and sending

The wire forms are the TypeScript backend's (`backitup-recovery-backend`
`README.md`, "Subscribing" and "The webhook contract", with the Telegram link of
`528a73e`), so the app and a webhook receiver work with either server.

- **Proofs.** Every request carries `wallet`, `ts` and `sig`: an EIP-191
  signature by the wallet over a text naming what it is for (`read`,
  `subscribe` bound to the channel and target, `unsubscribe` naming the id,
  `link`), at most 300 s old and 30 s ahead (§ In the app). A `link` proof
  names no server: it works on any server for whoever holds it, so the app
  sends it only to the server it is for.
- **Webhook** over HTTP: `POST …/subscriptions` `{wallet, kind: "webhook",
  target, ts, sig}` → `201 {id, kind, secret}`, the HMAC secret shown once.
  The target is an `https` URL naming a public host; a literal private or
  local address is refused. The name is resolved again at each delivery, and a
  host with any private address gets nothing. `503` while this server's
  notifications are off; listing and deleting still work.
- **Telegram** from the chat only. `POST …/telegram/link` `{wallet, ts, sig}` →
  `201 {url, expiresAt}`, `url` being `https://t.me/<bot>?start=<code>`; the
  private chat that presses Start is subscribed. A code is good for one chat,
  once, for ten minutes; one signed text buys one code; a wallet holds at most
  three unused. `503` without a bot (`TM_TOKEN`). `kind: telegram` is refused
  on `…/subscriptions`, or any wallet could point the bot at any chat.
- At most five subscriptions per wallet. `GET …/subscriptions` lists `{id,
  kind, createdAt}`; no answer carries a target, a chat id or a secret.
- **Sending.** Every 5 s the sender asks the live alerts of each subscribed
  wallet (§ In the app) and sends each to each of its subscriptions not yet in
  the sent-log. A failed delivery is retried after 30 s, doubling, five
  attempts in all; a round that closed meanwhile is not retried. A row is
  leased 60 s while delivered. Telegram subscriptions wait, attempts unspent,
  while the server has no bot token. Telegram and webhooks are sent apart, so a
  slow webhook does not hold up Telegram. A webhook has 5 s to answer, and a
  wallet gets at most two webhook deliveries per pass.
- **Webhook body**: `eventId`, `type`, `chainId`, `contract`, `secretId`,
  `owner`, `round`, and on `QUORUM_REACHED` `executeAfter` and `expiresAt` as
  decimal strings, plus `ts`; signed by `X-Backitup-Signature` (hex
  HMAC-SHA256 of the raw body) with `X-Backitup-Timestamp`. A redirect is not
  followed. A receiver drops repeats by `eventId`.

### A BuckitUp channel

A third kind, `buckitup`, delivers the alert as an end-to-end dialog message
from the server's KeyWitnessBot to the owner's `user_hash`.

- **Enrolment** binds the two halves of the owner. The wallet signs the
  subscription, as for any subscription. The chat identity makes the request,
  by the ingest PoP. The pair is stored with the subscription: `POST
  …/subscriptions` `{wallet, kind: "buckitup", target: <user_hash>, ts, sig,
  auth: {challenge_id, signature}}` → `201 {id, kind}`, `auth` as in
  `/electric/v1/ingest`.
- **Refused if the bot cannot write.** Notifications also run on servers with
  no node, where nobody may have vouched for the bot. If `Chat.Pq.WriteGate`
  would refuse its rows, enrolment is refused as `403` with `reason:
  "witness_not_vouched"`. If it starts refusing later, deliveries wait with
  their attempts unspent, as Telegram's do without a token.
- **One sender, as for any subscription.** The message is an ordinary signed
  dialog row, and dialog sync carries it everywhere as one message. Every
  retry has the same `message_id`, so a delivery stored but not marked sent is
  not repeated.
- **One message for owner and thief.** The server cannot tell who started a
  round, so the text is the same either way: the secret, `round`, `type` and
  `event_id`, then a line by type. `RECOVERY_STARTED` lists no times and
  ends with "If this is not you, veto now." `QUORUM_REACHED` also has
  `executeAfter` and `expiresAt`, and ends with "If this is not you, veto before
  executeAfter. Until expiresAt a veto still ends the access." It confirms the
  owner's own recovery and warns of anyone else's.

#### KeyWitnessBot

Every server has a second identity, `KeyWitnessBot_<device_id>`, that does
nothing but send these alerts. It is not the SyncBot
([pq_access_gating § Server User Card](pq_access_gating.done.md#server-user-card)):
the SyncBot syncs data between devices and holds vouch tokens on its peers,
and a key that writes to users must not be the key with sync access. An owner
reading "SyncBot" in a dialog about their keys would not know what it is
either.

- **Own keypair** in AdminDB, created on first start beside `ServerIdentity`'s
  and independent of it.
- **Own `user_card`** named `KeyWitnessBot_<device_id>`, stored into
  PostgreSQL after migrations as the SyncBot card is: a direct write that keeps
  the newer `owner_timestamp` and never triggers `OwnerBootstrap`. A failed
  write is retried, and an endorsement draft names the bot only once its card is
  stored (`503 store_unavailable` until then), because the vouches refer to it. Cards are
  read-exempt, so it reaches the owner's devices through sync.
- **Write access to dialogs on its own device only.** It passes the write gate
  like any user, with no exemption: in `guarded` and `trust` it needs the
  owner's vouches for `dialog_keys` and `dialog_messages`, given with the
  node's endorsement (§ The owner's endorsement). It needs none on other
  devices, because synced rows do not pass the write gate.
  `SyncBotCardPusher` never pushes it, and it opens no read session anywhere.
- **Discovery.** `GET /electric/v1/device_identity` adds `key_witness_bot`
  with its `user_hash` and `sign_pkey`. The client takes a message as this
  server's alert by that `user_hash`, never by the card's name: anyone can
  publish a card named `KeyWitnessBot_<anything>`.
- **Send only.** Messages to it are stored like any dialog row and never read
  or answered.

### Later: failover without the owner

A lease per subscription can be added on top of this:
- the sender renews it;
- when it lapses, the next server in a deterministic order over server ids
  takes over;
- a replicated sent-log marks what was sent.

During a network split two servers may both send. For an alarm that is the
right failure. This needs subscriptions replicated, which the first version
avoids.

---

## The Elixir port

- **The relayer** is not ported: the TypeScript backend stays (§ Relayer).
- **The indexer, read API and notifications** are supervised applications in
  the chat release. On a server, configuration starts them. On a device,
  configuration allows them, and the indexer and notifications run while the
  device has internet (§ On a device: started by connectivity).
- **The node** is its own OTP application, shipped with the chat release and
  the firmware and started once its owner endorsed it: as its own release on
  our servers, in the chat VM on devices (§ Two ways to run), and on a device
  only while it is online. A device that opts out of custody runs none.

- **Ethereum:**
  - OpenSSL, through `:crypto`, for every secp256k1 operation with a secret
    key: key generation, ECDH and signing. `curvy` (already a dependency) is
    pure Elixir and its timing depends on its input, so it gets public data
    only: it recovers the signer of a wallet's signature and parses points;
  - Keccak-256 and ABI encoding from `ex_abi` and `ex_keccak`, or the `ethers`
    package that bundles them. Before choosing, check that their native code
    builds for the Raspberry Pi target (aarch64), or keep to pure-Elixir
    implementations;
  - JSON-RPC over `req` (already a dependency).
- **Storage:** Postgres replaces MongoDB for what is ported. The
  indexer's events and projections, and the subscriptions and sent-log are
  local tables. The node store is as § Nodes says.

## Acceptance

- **Relayer and nodes: the SDK harness, 10/10.** The harness
  (`backitup-secret-recovery-sdk/harness/run.mjs`) drives only the relayer
  and the nodes; it reads the chain itself.
  - Run it against the OP Mainnet test deployment: `CHAIN_ID=10`, an OP
    `RPC_URL`, `SECRET_RECOVERY_ADDRESS=0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3`,
    `KEY_REGISTRY_ADDRESS=0x8364c4550CA2171A9bB2277B74C8B73ae2eBF21c`, start
    block 157813997.
  - `NODES` lists six nodes: scenarios 4 and 5 need six and are skipped
    otherwise.
  - With six Elixir nodes and the TypeScript relayer.
  - `make recovery-acceptance` runs it, the gateway run and the parity check below
    on a local chain with the deployment's own bytecode
    (`scripts/recovery_acceptance/README.md`).
- **Indexer and read API: parity.** After a harness run, every read endpoint
  returns the same JSON from the Elixir and the TypeScript indexer for every
  secret the run created.
- **The rest:**
  - on a device, `{:internet, true}` starts the indexer and, when endorsed,
    the node after the debounce, and `{:internet, false}` stops both. A flap
    shorter than the debounce changes nothing. Back online:
    - the indexer resumes from the stored block, with no duplicate and no
      missed event, and sends no alert for a round that closed while the
      device was offline;
    - the node serves the shares it held before going offline, and refuses
      a nonce it accepted before the stop;
  - while the device is offline, `/recovery/node/*` answers `503` and the
    read API keeps serving, with `indexing: false` in its health;
  - two Elixir servers indexing one contract return the same `/recovery/api/alerts`
    for an owner subscribed on neither;
  - one subscription on server A, A and B both running: one Telegram message
    per live event, and none for an event whose round has closed;
  - a node's share table appears in no Electric shape and no sync
    configuration (a test checks the registry and the sync setup);
  - each node gate of § Nodes refuses what it should (the ported tests);
  - a release request relayed by a third party yields it only ciphertext,
    which the candidate's key opens;
  - a deposit carries no plaintext share: what chat proxies and what the
    share table holds open only under the node key; a share other than the
    one signed is refused as `401 owner_mismatch` on chain, and before the
    chain is filed under an address that is never promoted;
  - an endorsement is refused, and the stored one kept, when it is signed by
    an account other than the device owner, signs another node's id, chain
    or contract, lists a gateway URL for another id, or is not newer than the stored one; an owner's valid
    endorsement is accepted without a session;
  - no node starts without an endorsement; deposits and releases answer
    `503`;
  - an endorsement without the owner's vouches for the KeyWitnessBot is refused
    in every access mode; revoking one stops the node and a new one starts it;
  - in `guarded` and `trust` the vouched KeyWitnessBot's alert is stored, and
    its write to any other gated shape is refused;
  - `/recovery/node/info` verifies under the node key and the operator's card, and a node
    serving another contract is not offered;
  - `GET /recovery/node/shares/:id` reports a wiped node as not holding;
  - in the own-process mode, chat's Postgres role cannot read the share table,
    and chat and the node are not connected by distributed Erlang.

## Migration

Node protocol v3 is a clean break. What the TypeScript nodes hold today are
test deposits on test deployments, and none of it is carried over: backups are
made again on v3.

1. **Names first.** Give every service a name under our domain (e.g.
   `node-a.buckitup.xyz`, `relay.buckitup.xyz`), pointed at its current host.
   Clients and node lists use these names from then on, so no later move
   changes a URL.
2. **The TypeScript backend stays on Railway as it is**, relayer, indexer and
   notifications together: it is one process with one key, and it is not
   split. It remains the relayer after the migration.
3. **Node protocol v3** in the SDK (messages, ECIES deposit and release,
   `/info` with the endorsed descriptor and its `urls`, falling through the
   URLs), the harness, and the Elixir node
   application. Elixir nodes go up on our servers and operators' devices, each
   started once its operator endorsed it; the TypeScript nodes are retired.
4. **Indexer, read API and notifications** in the chat release on every
   server. The TypeScript backend's notifications are switched off at the same
   moment: its Telegram token removed and its subscriptions deleted, so no
   event is sent twice. The backend keeps running as the relayer, with its
   dispatch indexer.

## Status

Proposed.

## Open questions

1. **Publishing an operator's set:** where an organisation, BuckitUp
   included, publishes the accounts it associates with its brand, and how a
   client fetches and checks that list. Until then BuckitUp's set is built into
   the client.
2. **Shares on a device that is wiped or sold:** the threshold covers loss,
   but the owner should be told which secrets lose a node. That needs the
   device to know its depositors, which today it knows only as wallet
   addresses.
3. **Which contract and chain.** The pinned contracts `main` lacks the open
   contracts v2 PR, the acceptance runs on OP Mainnet and the descriptor
   example names Sepolia. Open: the contract revision the services follow, and
   whether one server indexes and serves one chain and contract or several.

How a device behind NAT gets reached, once an open question here, is
answered by `pq_recovery_node_gateway`.

## References

- `chat-frontend/docs/backup-recovery-plan.md` — phases, and the client work
  these services serve.
- PQ TURN relay (`pq_turn_relay.done.md`) — the other service
  on the same host, behind the same PoP.
- [PQ access gating](pq_access_gating.done.md) — the server identity
  and AdminDB that the node module uses.
- [PQ Recovery Node Gateway](pq_recovery_node_gateway.proposed.md) — how a
  node behind NAT is reached through gateways, and who may use a gateway.

**The TypeScript services this port follows** (private,
`Community-secret-sharing`), pinned to the revisions this document was
written against:
- [`backitup-node` @ `7674e89`](https://github.com/Community-secret-sharing/backitup-node/tree/7674e894b8db31b8ea1817299beaadb0fd61bed7)
  — node protocol v3, its gates and their tests (§ Nodes). Open on top of it:
  [#3](https://github.com/Community-secret-sharing/backitup-node/pull/3)
  (`e962629`), review rounds 5–10 on v3.
- [`backitup-recovery-backend` @ `9ba2ab0`](https://github.com/Community-secret-sharing/backitup-recovery-backend/tree/9ba2ab0ffb96381c476c1bb891effffa3c4d0871)
  — relayer, indexer, read API and notifications: request and response
  bodies, configuration variables, `test/relayer.test.ts`. Open on top of it:
  [#4](https://github.com/Community-secret-sharing/backitup-recovery-backend/pull/4)
  (`d8bfe03`), relayer nonce and hourly gas budget;
  [#3](https://github.com/Community-secret-sharing/backitup-recovery-backend/pull/3)
  (`528a73e`), Telegram link from the app.
- [`backitup-secret-recovery-sdk` @ `3900a8f`](https://github.com/Community-secret-sharing/backitup-secret-recovery-sdk/tree/3900a8fceb3c5e66a1ef3267f25f90dc148c3197)
  — v3 messages, ECIES, and the acceptance
  [harness](https://github.com/Community-secret-sharing/backitup-secret-recovery-sdk/blob/3900a8fceb3c5e66a1ef3267f25f90dc148c3197/harness/run.mjs).
- [`backitup-smart-contracts` @ `209f13a`](https://github.com/Community-secret-sharing/backitup-smart-contracts/tree/209f13a1f729b0e7c43f9f5d35c326e1e01a9653)
  — `SecretRecovery` and `KeyRegistry`, whose ABI and events the relayer and
  indexer encode and decode.
