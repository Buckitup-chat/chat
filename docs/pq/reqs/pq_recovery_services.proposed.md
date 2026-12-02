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

They run on Railway. This requirement moves them to Elixir:
- the relayer as its own release on its own machine;
- the indexer, read API and notifications inside the chat release on every
  server;
- the node as its own versioned package beside it, started only in the
  version its operator approved (§ Versions and approval).

The split follows what each one may and may not share with its copies
elsewhere. The relayer, indexer and read API keep their request and response
formats; the node protocol gains four changes (§ Nodes).

---

## Placement

| Service | Runs | Shares with other servers |
|---|---|---|
| Relayer, with an indexer for its own dispatches | **One per chain**, on its own machine (Railway), apart from the chat servers | Nothing |
| Indexer and read API | Every server with internet | Nothing — the chain is the shared state |
| Custodian node | Every server and device that opts in | **Nothing, ever** — § Nodes |
| Notifications | Every server with internet | Nothing in the first version — § Notifications |

### URLs

Every recovery endpoint lives under one prefix, `/recovery`, routed before the
router's catch-all `get "/*path"`: `/recovery/api/...` for the relayer, the
read API and notifications, `/recovery/node/...` for a node. Nothing is added
under a bare `/api`.

| Path | Service | Served by |
|---|---|---|
| `POST /recovery/api/relayer/{add-secret, revoke-secret, reshare, set-recovery-policy, initiate-recovery, approve-recovery, approve-recovery-batch, cancel-recovery, invalidate-nonce, register-keys}` | Relayer | The relayer release, on its own machine (Railway) |
| `GET /recovery/api/relayer/dispatches` | Relayer | The relayer release |
| `GET /recovery/api/secrets`, `/recovery/api/secrets/:id`, `…/:id/guardians`, `…/:id/shares/:stealthAddress`, `…/:id/can-decrypt`, `…/:id/round-state` | Read API | The chat release, every server |
| `GET /recovery/api/meta-address`, `/recovery/api/events` | Read API | The chat release |
| `GET /recovery/api/alerts` | Notifications, in the app | The chat release |
| `POST /recovery/api/notifications/subscriptions`, `GET …/subscriptions`, `DELETE …/subscriptions/:id` | Notifications, external channels | The chat release |
| `GET /recovery/api/health` | Health of the relayer, or of the read API and notifications | The relayer release; the chat release |
| `GET /recovery/node/health`, `/recovery/node/info`, `/recovery/node/shares/:id`; `POST /recovery/node/shares`, `/recovery/node/shares/:id/release` | Node | The node package, reached through the chat endpoint (below) |

The chat endpoint routes `/recovery/node/*` to the node, before its
catch-all: forwarded to the node's localhost listener in the own-process mode,
dispatched in the VM in the chat-VM mode (§ Two ways to run). That holds
wherever the chat release runs: behind a reverse proxy on staging, or
terminating TLS itself on a device.

A client keeps a base URL per service — `https://<relay host>/recovery` for
the relayer, `https://<host>/recovery` for the read API, and a node as
`<id>@https://<host>/recovery/node` — and the SDK and harness, which call
`/api/...` and `/health`, `/shares` relative to a base, need no change of
paths. Configuration keeps the TypeScript services' variables and their
meaning, under a `RECOVERY_` prefix where a name is taken (`PORT`).

### Relayer — one, and why

The relayer holds a hot wallet, the dispatcher, and is the only writer of its
nonce (`backitup-recovery-backend` README: one instance). Two relayers on one
key break each other's nonces. It needs no user data, and it is not a trust
anchor: the contract checks every signature.

**It is a single point of failure until the client can do without it.** The
fallback — the relayer URL as configuration, and a client that signs and pays
its own gas — is in the client plan (`chat-frontend` plan §7.0), not in the
client. Until it ships, a relayer outage stops every recovery action,
including the owner's veto (`cancel-recovery`) during a timelock. That path
ships before this relayer is the only one.

- **Endpoints**, with the TypeScript relayer's bodies and responses:
  - `POST /recovery/api/relayer/{add-secret, revoke-secret, reshare, set-recovery-policy,
    initiate-recovery, approve-recovery, approve-recovery-batch,
    cancel-recovery, invalidate-nonce, register-keys}`;
  - `GET /recovery/api/relayer/dispatches`.
- **What the port keeps.** Each item closes a defect the TypeScript relayer
  already had; the TypeScript tests (`test/relayer.test.ts`) port with it:
  - **One process owns the nonce.** A GenServer per dispatcher serializes
    submissions:
    - a local counter that tracks every nonce the chain has not yet seen;
    - nonce and fees read in one batch;
    - `eth_sendRawTransaction`, with a failure counted only when the node
      answers with a JSON-RPC error;
    - up to three re-signs on a collision.
  - **Claim before send.** An idempotency key per payload is claimed in a
    unique index before preflight and send. *N* parallel copies of one payload
    cost one transaction (audit R-H2); a vote already cast answers `409`.
  - **Dispatches reach a final state.** The relayer host's own indexer marks a
    dispatch processed when its event lands. A sweep fails a dispatch stuck
    past its deadline.
  - **Limits:** `MAX_GAS_PER_CALL` (default 6,500,000),
    `GAS_BUDGET_PER_HOUR`, `CALLS_PER_CALLER_PER_HOUR` and `CALLS_PER_HOUR`.
- **Restarts.** Claims and dispatches live in Postgres. The nonce is read from
  the chain's pending count at start. Hourly counters may reset, since they
  are abuse limits, not accounting.
- **Cold standby, not hot.** A second host may hold the key switched off. It
  is started by hand only after the first is confirmed down.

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
- **A device with no internet runs no indexer.** It has nothing to read.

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
- The key store is single-drive today (for AdminDB: `pq_access_gating`, Open
  question 3), while Postgres replicates to the device's backup drive. A node
  restored from that drive has its shares but not the key, which is the node
  lost. The threshold covers that. Copying the key and id with the drive is
  part of the key-store backup question, not a reason to put the key beside
  the shares.

**The node id is derived from the node key**: `n_` + lowercase hex of the first
16 bytes of `SHA3-256(node public key)`. The key is a secp256k1 key the node
generates and keeps in its key store. Nobody can
claim another node's id without its key, and a node that loses its key loses
its id together with its shares — the threshold covers both.

### Endpoints, messages and gates

The protocol is the TypeScript node's v2 with five changes, which make it v3:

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
  {"id": "n_…", "url": "https://<host>/recovery/node", "chain": "eip155:11155111",
   "contract": "0x…", "operator": "u_…", "code_version": "112",
   "code_hash": "…", "issued_at": 1791200000,
   "node_pubkey": "0x02…", "node_sig": "0x…", "operator_sig": "<base64>"}
  ```

  - `url` is canonical as in `node_set` (`pq_recovery_shares` § Re-issuing);
    `chain` is the CAIP-2 id; `contract` is lowercase; `issued_at` is unix
    seconds, written in the signed bytes in decimal.
  - `code_version` and `code_hash` name the node code the operator approved
    and the node is running (§ Versions and approval); `code_hash` is
    lowercase hex.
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
  `sha256` of the **plaintext** share, as in v2. The node decrypts,
  checks the digest, and stores `share_ecies` unchanged. A deposit it cannot
  decrypt, or whose digest does not match, is `400`.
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
- a timestamp older than the window, or in the future, is refused;
- a nonce is used once;
- a deposit is accepted only while the secret's round state is `None` or
  `Expired`;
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
- **Inbound:** clients reach it at its canonical `https://` name. A node
  with no such name is never offered (§ Choosing nodes).
- **Outbound:** it reads the chain. A deposit checks the round state and a
  release reads `canDecrypt`. Each answers `503` while the chain is
  unreachable.

A device with no internet therefore runs no node. It would never be offered
and could accept no deposit.

A node that goes offline for a while keeps what it holds and serves again
once it is back. If it is offline during a recovery round, it is absent from
that round, and the threshold covers that (*n − k*).

**A device behind NAT** has the internet but no public name. How it gets one
is open (Open question 6). The candidates:
- a reverse tunnel the device opens to our servers, under a name such as
  `<id>.nodes.buckitup.xyz`;
- a port forward with dynamic DNS and an ACME certificate, set up by the
  owner.

A tunnel through our servers learns no share and cannot impersonate the node:
- a deposit is ECIES to the node key, and a release is ECIES to the
  requester;
- `node_pubkey` hashes to the `id` that the descriptor's signatures bind.

What it can do is cut the node off, and log who called it and when.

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

**Who ships the code.** Every node runs code we release. A malicious release,
once accepted, reads everything its node holds. What limits that:
- **The node code is versioned on its own, never as part of a chat update.**
  It is a separate package with its own version, signed and reproducible, so
  an operator can check what they run.
- **A node runs only the version its operator approved** (§ Versions and
  approval). Our own servers included: no automatic switch to a new version.
- **Rollouts are staged**, so a release reaches nodes over days, not at once.

With every node on our code, this is the remaining trust in us: a compromised
signing key, and enough operators approving a bad release before it is caught.
Staging and reproducibility make that slow and visible. They do not make it
impossible. § The trust ceiling says what approval does not cover.

### Versions and approval

The chat release (and, on a device, the firmware) carries **several versions
of the node code** — the current one and the few before it — and updates as
often as chat does. Carrying a version does not run it. A node starts **only
the version whose hash its owner signed**, so a chat or firmware update never
changes what a node runs.

- **The code hash** is `SHA3-256` of the version's manifest: one line
  `<path> NUL <lowercase hex SHA3-256 of the file>` per file of the node
  package, sorted by path, joined with `\n`. The package is every file the
  node loads: `.beam` files, NIF shared objects (secp256k1, Keccak), `.app`
  and configuration files, and ERTS when the package bundles it. A NIF left out
  of the manifest is native code nobody approved.
- **The approval is the operator's endorsement.** `code_version` and
  `code_hash` are part of the descriptor's signed bytes (§ Choosing nodes), so
  the one ML-DSA-87 signature the owner makes from the owner UI says both
  "I run this node" and "it runs this code". There is no separate approval
  record. A vouch token is not used: it is a delegable trust edge between
  identities, and approving code is neither.
- **The loader** (§ The loader) checks, before starting a node: the endorsement verifies under
  the owner's card; the endorsement's `code_hash` equals the computed hash of a
  carried version; that version is not on the stop list. Otherwise the node
  does not start, and `/recovery/node/info` answers that no version is approved.
- **Nothing approved, nothing runs.** A fresh device, or one whose owner never
  opted in, starts no node.
- **The newest endorsement wins.** A newer `issued_at` replaces an older
  endorsement, as for any descriptor. An older endorsement of an older version
  never restarts it, so a version once replaced cannot be rolled back to by
  replaying its approval.
- **The stop list** is a signed list of version hashes we publish as bad. It
  can only stop a version, never start one, so it gives us no way to run code
  an owner did not approve.
- **One version runs at a time.** The share store carries a format version;
  a newer node version migrates it forward only, and an older version refuses
  a store newer than it knows.
- **The owner UI** lists the carried versions with their hashes and marks the
  ones in our published list of reproducible builds (Open question 3). How
  the owner signs and how the signature reaches the node: § The owner's
  endorsement.

### The owner's endorsement

The owner endorses a node from a **chat-frontend screen**, because the
owner's ML-DSA key lives in the browser. The LiveView admin has no access to
that key. The endorsement goes over HTTP:

```
1. GET  /recovery/node/endorsement/draft
        → {id, url, chain, contract, node_pubkey,
           versions: [{code_version, code_hash, stopped}], current}
2. the owner picks a version on the screen
3. the client builds the signed bytes itself and signs them with ML-DSA-87
4. POST /recovery/node/endorsement
        {operator, code_version, code_hash, issued_at, operator_sig}
5. the loader checks, stores, switches (§ The loader)
6. GET  /recovery/node/info → the descriptor with both signatures
```

- **The owner picks the version.** The screen lists the carried versions
  with their hashes. It marks which versions are in our list of reproducible
  builds, which are on the stop list, and which one is running. The owner
  chooses one explicitly. There is no "approve the latest" button, so an
  update cannot pass through a click the owner did not think about.
- **The client builds the bytes.** It builds the signed bytes (§ Choosing
  nodes) from the fields it shows. It never signs bytes the server prepared.
  Otherwise a compromised chat could get a different `code_hash` signed under
  the name of the one on screen.
- **The endorsement authenticates itself.** The POST needs no session and no
  proof of possession, because only the owner can produce a valid one. The
  loader accepts it only when all of these hold:
  - `operator` is the device owner of `pq_access_gating`;
  - `operator_sig` verifies under the `sign_pkey` of that owner's card over
    bytes built from **the node's own** id, url, chain and contract;
  - `code_hash` is a carried version and not on the stop list;
  - `issued_at` is newer than the stored endorsement's.

  Anything else is refused and changes nothing. A replayed endorsement is
  never newer than the stored one.
- **Only the device owner is the operator.** An endorsement by any other
  account is refused. On our servers, the owner is the account of our set
  that owns the server, and it endorses through the same screen.
- **A new version waits for the owner.** When a chat or firmware update
  brings a version the owner has not approved, the owner gets an in-app
  notice. The node keeps running the approved version until the owner picks
  another.
- **In the own-process mode** chat proxies both routes to the node's local
  endpoint (§ Two ways to run). The endorsement authenticates itself, so the
  proxy cannot forge or change one.
- **Later:** an endorsed descriptor could also travel as a signed PQ record
  through Electric. Then a node could be approved while its host is offline,
  and clients could find nodes through a shape. Nothing in this flow depends
  on that.

### The loader

Every version's modules carry the version in their name, so several versions
can be loaded side by side and one of them runs:

```
Custodian.Loader                  GenServer: checks, loads, switches
Custodian.Slot                    DynamicSupervisor: at most one child
  └─ Custodian.V112.Supervisor    the approved version's tree
       ├─ Custodian.V112.Store
       └─ Custodian.V112.Api      registered as the active node

ChatWeb recovery node controller → Custodian.call/2 → the active node
```

- **The prefix covers everything the node runs**, its dependencies included.
  A version that calls a module it does not carry — chat's `Curvy`, say — runs
  code its hash does not cover. Cryptographic dependencies (secp256k1,
  Keccak-256, ECIES, SHA3) are vendored under the version's prefix
  (`Custodian.V112.Secp256k1`), NIFs included: each version loads its own
  shared object into its own prefixed module. Only OTP and ERTS are shared.
- **Loading.** The loader reads each file of the version once, computes the
  manifest hash from those bytes, and, if it matches the endorsement, loads the
  same bytes with `:code.load_binary/3`. A file is never hashed and then loaded
  again from disk, which would let it change in between. A version's files live
  in a directory of the chat release (or of the firmware), outside the code
  path, so nothing loads them except the loader.
- **The active node** is registered under one local name, through a
  `Registry` (`{:via, Registry, {Custodian.Registry, :active}}`). Not
  `:global`: that belongs to distributed Erlang, which chat and the node do
  not share (§ Two ways to run).
- **The facade.** Controllers call `Custodian.call/2` and never name a version.
  Each version implements the `Custodian.Api` behaviour with the same messages;
  that behaviour is the contract between chat and the node, and it changes only
  compatibly. With no active node, `Custodian.call/2` answers `503` for
  deposits and releases, and `/info` says no version is approved.
- **Switching.** On a newer endorsement the loader stops the running child,
  migrates the store forward with the new version's migration, starts the new
  tree under `Custodian.Slot` and registers it. A failed migration or start
  leaves no node running, never the old one: the owner approved the new
  version and the old one is replaced. The old version's modules may be
  purged (`:code.purge/1`, `:code.delete/1`) or left loaded; their prefix keeps
  them out of the way.
- **Restarts.** The loader re-runs the checks on every boot from the stored
  endorsement and the files on disk, so a change of either while the host was
  down is caught before anything starts.

In the chat-VM mode the loader runs in chat. In the own-process mode the same
loader runs in the node's own BEAM and receives the endorsement over the local
endpoint.

The scheme gives versioning and a checked hash, not isolation: in the chat VM,
chat can still call `Custodian.V112.Store` directly. § The trust ceiling holds
as it is.

### Two ways to run

The same node package runs in one of two modes, chosen per host. The approval
and the loader are the same in both.

| | **Own process** (our servers) | **In the chat VM** (devices) |
|---|---|---|
| Process | a separate BEAM running the loader, **not connected to chat by distributed Erlang** | the loader and the active version's tree in the chat VM |
| Postgres | its own connection under **its own Postgres role**, granted only its share table; chat's role cannot read that table | `Chat.Repo` |
| Key store | the node's own CubDB file | AdminDB |
| Talks to chat | HTTP on localhost only: the `/recovery/node/*` proxy and a local endpoint that takes the owner's endorsement | function calls |
| What it protects | with its own OS user, a code execution in chat does not reach the shares or the key | the version and the owner's approval; no isolation from chat |

**No distributed Erlang between chat and the node.** Nodes that share a cookie
trust each other completely: either can run any code on the other
(`:erpc.call/4`, `:sys.get_state/1`), so a clustered node is isolated from
chat no more than one in the same VM, at the cost of a second VM.

**Why devices run it in the chat VM.** On Nerves everything runs as root, and
whoever controls the firmware controls the disk (§ The trust ceiling). A
separate process, Postgres role and file there protect nothing and cost a
second VM on a Raspberry Pi.

### The trust ceiling

The loader is part of the chat release or the firmware, which we update. A
malicious chat release or firmware can skip the check, start unapproved code,
or read the share table and the key store directly. Approval protects against
an honest release changing a node's code without its owner; it does not
protect against a malicious release of what hosts the node.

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
- the node id, its URL, the chain and the contract it serves, its operator's
  `user_hash`, the version and hash of the code it runs, and an `issued_at`;
- the node's signature over all of these, by the node key. The id is derived
  from that key, so the descriptor — the operator included — is bound to the
  node, and nobody can re-endorse it;
- the operator's endorsement: an ML-DSA-87 signature over the same bytes by
  the device owner of `pq_access_gating`, made from the owner UI, which only
  that owner reaches. The client verifies it under the `sign_pkey` of the
  owner's verified card.

Encoding: the signed bytes are the UTF-8 of
`"buckitup/recovery-node/v1\n" || id || "\n" || url || "\n" || chain || "\n" || contract || "\n" || operator_user_hash || "\n" || code_version || "\n" || code_hash || "\n" || issued_at`.

The descriptor makes the code a node runs public. The client can refuse a node
whose `code_hash` is not in our published list of reproducible builds, or is on
the stop list (§ Versions and approval).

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
secret's chain and contract, its URL is a stable `https://` name (not a
`.local` name or a bare IP), and it answered `/recovery/node/health` recently.

**The rules for any set:**
- **Count operators, not nodes.** Three nodes of one operator are one party.
  The client refuses a set in which one operator holds a threshold of the
  nodes — ours included.
- **No node of a guardian's operator.** One party holding both a guardian
  share and node shares collapses the two planes the scheme splits. The client
  refuses a node whose operator includes any guardian of the same secret: the
  `user_hash` behind each accepted invitation, checked against every account
  of the node's operator.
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
`Voting` or `TimeLock`, and `expiresAt` not passed. An indexer catching up
from `START_BLOCK`, or a device back online after days, re-reads old events
and sends nothing for rounds that are over. A false alarm on the veto path
trains owners to ignore the real one.

### In the app: one alert at any number of servers

Alerts for the app are derived from the index, not from subscriptions:
- `GET /recovery/api/alerts?wallet=&ts=&sig=` (proof by the owner key, as the current
  notifications read) returns one row per live `event_id` on secrets owned by
  `wallet`, with `chainId`, `contract`, `secretId`, `round`, `type`,
  `executeAfter` and `expiresAt`;
- every indexing server returns the same rows for the same blocks, whether or
  not the owner subscribed there;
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
  one server never sends one event twice across restarts and re-indexing.
- **Redundancy is the owner's choice.** An owner who wants an alert to survive
  one server going down subscribes on two servers and gets two messages — on
  purpose.

### A BuckitUp channel

A third kind, `buckitup`, delivers the alert as an end-to-end dialog message
from the server's identity (the `SyncBot_<device_id>` card) to the owner's
`user_hash`.

- **Enrolment** binds the two halves of the owner. The wallet signs the
  subscription, as for any subscription. The chat identity makes the request,
  by the ingest PoP. The pair is stored with the subscription.
- **One sender, as for any subscription.** The message is an ordinary signed
  dialog row, and dialog sync carries it everywhere as one message.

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

- **The relayer** is its own release, with its dispatch indexer, deployed on
  its own machine.
- **The indexer, read API and notifications** are supervised applications in
  the chat release, started by configuration.
- **The node** is its own package with its own version, carried in several
  versions by the chat release and the firmware, and started by a loader only
  in the version its operator approved (§ Versions and approval): as its own
  process on our servers, in the chat VM on devices (§ Two ways to run). A
  device that opts out of custody runs none.

- **Ethereum:**
  - `curvy` (already a dependency) for secp256k1 signing and recovery;
  - Keccak-256 and ABI encoding from `ex_abi` and `ex_keccak`, or the `ethers`
    package that bundles them. Before choosing, check that their native code
    builds for the Raspberry Pi target (aarch64), or keep to pure-Elixir
    implementations;
  - JSON-RPC over `req` (already a dependency).
- **Storage:** Postgres replaces MongoDB. The relayer's claims and dispatches,
  the indexer's events and projections, and the subscriptions and sent-log are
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
  - First with six Elixir nodes and the TypeScript relayer, then with the
    Elixir relayer.
- **Indexer and read API: parity.** After a harness run, every read endpoint
  returns the same JSON from the Elixir and the TypeScript indexer for every
  secret the run created.
- **The rest:**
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
    share table holds open only under the node key; a deposit whose digest
    does not match its decrypted share is refused;
  - an endorsement is refused, and the running version kept, when it is
    signed by an account other than the device owner, signs another node's
    id, url, chain or contract, names a hash that is not carried or is
    stopped, or is not newer than the stored one; an owner's valid
    endorsement is accepted without a session;
  - `/recovery/node/info` verifies under the node key and the operator's card, and a node
    serving another contract is not offered;
  - `GET /recovery/node/shares/:id` reports a wiped node as not holding;
  - the loader starts no node with no endorsement, with an endorsement whose
    `code_hash` matches no carried version, or with a version on the stop
    list; a file of the package changed by one byte changes the hash;
  - an older endorsement replayed after a newer one does not bring its
    version back;
  - two versions load side by side and only the endorsed one is registered as
    active; a version that references a module outside its prefix, other than
    OTP and ERTS, fails a build check;
  - a failed migration on a switch leaves no node active, not the old version;
  - in the own-process mode, chat's Postgres role cannot read the share table,
    and chat and the node are not connected by distributed Erlang;
  - a relayer restart in the middle of a batch leaves no nonce gap and no
    duplicate transaction.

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
   split.
3. **Node protocol v3** in the SDK (messages, ECIES deposit and release, `/info` with
   `code_version` and `code_hash` in its signed bytes), the harness, and the
   Elixir node package with its loader. Elixir nodes go up on our servers and
   operators' devices, each started in the version its operator approved; the
   TypeScript nodes are retired.
4. **Indexer, read API and notifications** in the chat release on every
   server. The TypeScript backend's notifications are switched off at the same
   moment: its Telegram token removed and its subscriptions deleted, so no
   event is sent twice.
5. **The relayer, on Railway.** Stop the TypeScript backend, then start the
   Elixir relayer release in its place.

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
3. **The list of reproducible builds and the stop list:** where we publish
   them, who signs them, and how the client and the owner UI fetch and check
   them.
4. **The share table and storage units.** In the chat-VM mode the node writes
   through `Chat.Repo`, the `Default` unit. Open: what happens to the share
   table on `Default.switch_to/1` and when a drive is pulled, and which `Link`
   plans carry it — main and backup only, never cargo or onliners — or none.
5. **Which contract and chain.** The pinned contracts `main` lacks the open
   contracts v2 PR, the acceptance runs on OP Mainnet and the descriptor
   example names Sepolia. Open: the contract revision the services follow, and
   whether one server indexes and serves one chain and contract or several.
6. **How a device behind NAT gets a canonical name.** Open:
   - a reverse tunnel through our servers or the owner's own port forward,
     or both;
   - how the device obtains and renews the name and the certificate;
   - whether the client counts nodes reached through one tunnel provider as
     sharing a point of failure. Those nodes have different operators, so
     the provider cannot read their shares, but it can take them all offline
     at once. The operator rules (§ Choosing nodes) do not see that.

## References

- `chat-frontend/docs/backup-recovery-plan.md` — phases, and the client work
  these services serve.
- PQ TURN relay (`pq_turn_relay.done.md`) — the other service
  on the same host, behind the same PoP.
- [PQ access gating](pq_access_gating.done.md) — the server identity
  and AdminDB that the node module uses.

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
