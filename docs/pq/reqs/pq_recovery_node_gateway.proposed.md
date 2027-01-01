# PQ Recovery Node Gateway

## Purpose

A custodian node (`pq_recovery_services` § Nodes) must be reachable at a
public `https://` address. Two kinds of client call it, and neither is on any
network of ours:
- the owner's browser, to deposit a share;
- the recovering person's new phone, to request a release.

A BuckitUp device at home is usually behind NAT, often carrier-grade NAT. It
has the internet but no public address and no certificate, so its node is
never offered, and the operator diversity that nodes on devices exist for is
lost.

This requirement makes such a node reachable through **gateways**. A gateway
is any chat server with a public name. The device opens an outbound tunnel to
it, and the gateway forwards `/recovery/node/*` requests into that tunnel. A
device keeps tunnels to several gateways, each giving the node one more
address. It also says who may use a gateway: the **gating**.

It answers Open question 6 of `pq_recovery_services` as it was. The options
weighed (port forward, IPv6, WireGuard, overlay networks, frp, third-party
tunnels, a mailbox, WebRTC, Tor) are in the *Node Reachability Options* page.
The application-level tunnel won because:
- it is Elixir only, with no new daemon or interface in the firmware;
- the node protocol, the SDK and the harness stay as they are, apart from
  `url` becoming `urls`;
- any chat server can be a gateway, not only ours.

A device that is reachable directly, by a port forward or a public IPv6
address, needs no gateway: its own URL is simply one of its `urls`.

---

## What a gateway sees, and what it cannot do

- **It cannot read a share.** A deposit is ECIES to the node key; a release
  answers ECIES to the requester's key (`pq_recovery_services` § Endpoints,
  messages and gates).
- **It cannot impersonate the node.** The node id is the hash of the node
  key, the tunnel is registered by a signature of that key (§ Registration),
  and the descriptor is signed by the node and its operator. A gateway that
  answers for a node it does not carry produces nothing a client accepts.
- **It cannot add itself.** `urls` is part of the descriptor's signed bytes.
- **It can refuse to forward, and it logs metadata:** which node was called,
  from which address, and when.

So a gateway needs availability, not trust. The risk it brings is withholding
access, and § Choosing gateways bounds that.

---

## Placement

| Part | Runs in | Where |
|---|---|---|
| Gateway | the chat release | any server with a public `https://` name and the gateway enabled |
| Tunnel client | the chat release | any device whose node is endorsed and has a gateway in its `urls` |

### URLs

| Path | Side | Purpose |
|---|---|---|
| `GET /recovery/tunnel` (WebSocket upgrade) | gateway | the device opens its tunnel here |
| `/recovery/via/:node_id/*` (any method) | gateway | a client's request for the node, forwarded as `/recovery/node/*` |

Both are routed before the router's catch-all `get "/*path"`, under the same
`/recovery` prefix as the rest (`pq_recovery_services` § URLs). A node behind
a gateway is the base URL `https://<gateway host>/recovery/via/<node_id>`; the
SDK appends `/health`, `/info`, `/shares` to it as to any node URL.

- **A path, not a subdomain.** The gateway serves under its own name and
  certificate. No DNS record and no new certificate is needed per node.
- **CORS.** A browser calls the gateway's domain, so `/recovery/via/*`
  answers CORS for any origin, as the other public recovery paths do.

---

## The descriptor names several URLs

`pq_recovery_services` § The wire forms of v3 changes `url` to **`urls`**: a
non-empty list of canonical `https://` base URLs, in the owner's order of
preference. Each is a direct URL of the node or a gateway URL
`https://<host>/recovery/via/<id>`, and every gateway URL ends in the node's
own id.

- **Signed.** The list is in the descriptor's signed bytes, so neither a
  gateway nor anyone else can add, drop or reorder a URL.
- **The owner chooses the gateways.** The endorsement screen
  (`pq_recovery_services` § The owner's endorsement) lists the candidates:
  - the servers the device syncs with that run a gateway;
  - a gateway URL typed in;
  - the device's own direct URL, if it has one.

  The owner picks, and the client builds `urls` into the signed bytes. A
  change of gateways is a new endorsement with a newer `issued_at`.
- **The order is a preference, not a rule.** A client tries the URLs in order
  and moves on when one does not answer (§ The client).

---

## The tunnel

### Registration

```
device                                gateway
  │ 1. WSS GET /recovery/tunnel          │
  │────────────────────────────────────▶ │
  │ 2. {challenge: 32 random bytes}      │
  │ ◀──────────────────────────────────── │
  │ 3. {descriptor, sig}                 │
  │────────────────────────────────────▶ │
  │                                      │ 4. checks; maps node_id → this socket
  │ 5. {ok} | {error, reason}            │
  │ ◀──────────────────────────────────── │
```

- `sig` is the node key's ECDSA, in the descriptor's form (`r || s`, low-s),
  over `SHA3-256("buckitup/recovery-tunnel/v1\n" || gateway host || "\n" || challenge)`.
  The host binds the proof to this gateway, so another gateway cannot replay it.
- **The gateway accepts the registration only when all of these hold:**
  - `node_pubkey` hashes to the descriptor's `id`, and `node_sig` verifies;
  - `sig` verifies under `node_pubkey` over this challenge;
  - one of the descriptor's `urls` is this gateway's own
    `https://<host>/recovery/via/<id>`;
  - the operator may use this gateway (§ Gating).
- **One socket per node id.** A newer registration for the same id replaces
  the older socket, which is closed. Only the node key can register, so this
  is the node reconnecting, not a takeover.
- **A newer descriptor** is sent over the open tunnel as `{descriptor}`. The
  gateway re-runs the checks and drops the tunnel if they now fail, for
  example once the owner has removed this gateway from `urls`.

### Forwarding

A client's request to `/recovery/via/<id>/<rest>` becomes a frame to the
device:

```
gateway → device   {req_id, method, path: "/<rest>", query, body}
device  → gateway  {req_id, status, body}
```

- On the device, the frame goes to `Chat.Recovery.Node.call/2` exactly as a direct
  request to `/recovery/node/<rest>` would. The node does not know or care
  that it came through a tunnel.
- **Nothing else crosses.** Only the node's public routes are forwarded:
  `GET /health`, `GET /info`, `POST /shares`, `GET /shares/:id` and
  `POST /shares/:id/release`. The endorsement routes are the device owner's
  and stay on the device, as do its chat, its other APIs and its LAN. Headers
  are not forwarded: the node protocol carries everything in the body and the
  query.
- **The gateway answers:**
  - `503` when no tunnel for `<id>` is open here;
  - `504` when the device does not answer in time (default 20 s);
  - `413` when a body exceeds the limit (default 64 KiB);
  - `429` when a limit of § Limits is hit, with `retry-after` in seconds;
  - otherwise the device's status and body.
- **Frames are JSON text frames.** Bodies are the node protocol's JSON, small
  (shares and signatures), so nothing is streamed.

### Liveness

- The device pings every 25 s. A tunnel silent for 60 s is closed by
  either side. NAT mappings and proxies drop idle connections, and a closed
  tunnel must be noticed before a client is.
- **Reconnects back off**: exponential from 1 s up to 5 min, with jitter, and
  each attempt registers again from step 1. The backoff starts over once a
  registered tunnel has stayed up for 5 min. A registration not accepted in
  15 s counts as a failed attempt.
- The device serves at most 16 forwarded requests at once, over all its
  tunnels; one more is answered `429` with `busy`.
- Gateways are independent. Each tunnel reconnects on its own; one gateway
  down leaves the others serving.

### On the device: started by connectivity

The tunnels run under the same switch as the node
(`pq_recovery_services` § On a device: started by connectivity): opened when
the device comes online and its node runs, closed when it goes offline. There
is one tunnel process per gateway in `urls`, all in one service of the switch
under the node's condition. A new endorsement re-reads `urls` and opens or
closes tunnels to match; a tunnel that stays sends the newer descriptor.

For a device whose `urls` are all gateway URLs, the node is reachable only
while at least one tunnel is registered. The owner's Custodian screen shows
each tunnel's state: connected, connecting (with the next attempt's time), or
refused (with the gateway's reason).

---

## Gating: who may use a gateway

A gateway carries traffic for other people's devices, so its owner decides
whose. Every gateway runs one of two policies, set in its configuration:

| Policy | Who may register | Meant for |
|---|---|---|
| `vouched` | a node whose operator holds a vouch chain from the gateway's owner for `device.<gateway_device_id>.recovery.gateway` | a person or organisation offering its server to people it knows |
| `open` | any node with a valid endorsed descriptor | public gateways, ours among them, under § Limits |

The policy is set by `RECOVERY_GATEWAY` (`off`, `vouched`, `open`; default
`off`), read once at boot, so changing it takes a restart. The gateway also
needs `RPC_URL` and both contract addresses, and does not start without them.

The policy is independent of the device's access mode (`:pq_gate_mode`,
`pq_access_gating`): a device may be `open` for writes and run a `vouched`
gateway, or the reverse. The two share only the owner and the maximum chain
depth (`:pq_max_depth`), so changing the depth for the device also changes who
may use the gateway.

- **The resource path** `device.<device_id>.recovery.gateway` is added to
  `VouchToken.resource_forest/0`, beside `storage` and `admin`. The check is
  the existing `chain_distance/4` from the gateway's owner to the
  descriptor's `operator`, as for any device resource (`pq_vouch_tokens`).
- **The operator is proven, not claimed.** Under `vouched` the gateway also
  verifies the descriptor's `operator_sig` under the operator's card, so a node
  cannot borrow someone else's vouch. A gateway that does not have the card
  refuses with `unknown_operator`.
- **Under `open`** the gateway checks `operator_sig` when it has the card and
  otherwise relies on `node_sig` and the limits. An open gateway grants
  reachability, not trust. A card proves which operator endorsed a node, not
  that the operator is one person: cards sync between servers freely. What
  bounds one party on an open gateway is the per-address limit; an owner who
  wants more runs `vouched`.
- **The gateway's owner** may register its own nodes without a vouch. A
  gateway with no owner yet takes nobody under `vouched`.
- **Revoking a vouch** closes the operator's tunnels at the next check: on
  revocation (the vouch token row changes) and at every registration. A
  trigger on `vouch_tokens` notifies the gateway of every change, synced rows
  included; the gateway re-checks the operator of each open tunnel and closes
  those no longer vouched for with `not_vouched`. It also re-checks at start and
  every 5 min, for changes it was not told of. A registration is checked before
  it takes a slot and again after, so a revocation in between is not missed.
- **A refusal names its reason** (`not_vouched`, `unknown_operator`,
  `not_in_urls`, `bad_signature`, `limit`), shown on the owner's screen.

### Limits

Per gateway, in its configuration, enforced under either policy:
- tunnels per operator (default 5);
- tunnels in all (default 1,000);
- the per-operator limit counts proven operators only; nodes whose operator
  is unproven share a separate cap (default 100);
- tunnels per client address (default 10; an IPv6 address counts by its /64),
  proven operators or not;
- forwarded requests per node per minute (default 60) and per client address
  per minute (default 30). The per-node limit is shared by all client
  addresses, so a few addresses can use it up and the node's other clients then
  get `429`. This is accepted;
- body size (default 64 KiB) and answer timeout (default 20 s).

Counters live in memory and reset on restart: they are abuse limits, not
accounting.

---

## Choosing gateways

A gateway that refuses to forward cuts off every node it alone carries. The
rules for choosing nodes (`pq_recovery_services` § Choosing nodes) count
operators; this adds one rule, checked by the client on the node set of a
secret:

- **No gateway operator cuts the threshold.** For each operator *G* of a
  gateway in the set: the nodes that still have a URL not through *G* (a
  direct URL or another operator's gateway) must reach the node threshold.
  Otherwise the client refuses the set and says which gateway to add or
  replace.
- **A direct URL on *G*'s own host goes down with *G*.** A gateway server can
  run a node itself, and the client's own server is often both. Such a URL
  does not count as one not through *G*: a node is lost with *G* when all of
  its URLs are on *G*'s host, whether they are gateway URLs or direct ones.
- **A gateway's operator** is the owner of the gateway server, as for nodes.
  Until the client knows it, each gateway host counts as its own operator.
- **The default set** prefers nodes whose gateways differ from each other,
  and suggests two gateways of different operators per device.

---

## The client

- **Offering.** A node is offered when at least one of its `urls` answered
  `/health` recently (`pq_recovery_services` § Choosing nodes).
- **Calling.** For a deposit, a release or a holding check, the client tries
  the node's `urls` in order. When one gives no answer, a refusal of any
  status or an answer the client cannot use, such as a release that does not
  open, it moves to the next. A retry through another URL is a **new request
  with a new nonce**, so a request that reached the node through a slow
  gateway cannot be counted twice.
- **No refusal is final while a URL is left.** A refusal through a gateway is
  not authenticated: a gateway that is switched off, limits the rate or lies
  answers in the node's place. Asking `/health` or `/info` first does not tell
  them apart, since a gateway can answer those itself. When every URL fails,
  the client reports the first refusal that is more than "not reached"
  (`429`, `503`, `504` or no answer), otherwise the last failure.
- **Holdings.** A node is *holding* when any URL answers `{version}`, *lost*
  when one answers `404`, and *unknown* when none answers.

### `node_set` carries the URLs

`node_set` (`pq_recovery_shares` § Re-issuing) names each node as
`<id>@<url>`. With several URLs, the entry becomes
`<id>@<url_1> <url_2> …`, space-separated, in the descriptor's order. A URL
contains no space. `node_set_hash` hashes this string as it hashes the single
URL today.

- **The URLs are hints, the id is the node.** A recovering device starts with
  the committed URLs. Through any of them it fetches `/info`, checks that the
  descriptor hashes to the committed id and verifies, and then also uses the
  newest descriptor's `urls`. A change of gateways after the backup therefore
  does not break recovery, as long as one committed URL still reaches the
  node.
- **When none does,** the holding shows as unknown, and the owner's client
  prompts a reshare (`pq_recovery_services` § Choosing nodes, *After the
  backup*).

---

## Implementation

- **Gateway:** a `WebSock` handler at `/recovery/tunnel` and a
  `Registry` from node id to socket process, both in the chat release, started
  when `RECOVERY_GATEWAY` is `vouched` or `open`. The `/recovery/via/:id/*`
  controller looks up the socket, sends the frame and waits for the reply by
  `req_id`.
- **Tunnel client:** one process per gateway on top of `mint_web_socket`
  (already in `mix.lock` through `slipstream`), supervised under the
  connectivity switch. A forwarded request is served as the node's own route
  would serve it, with the same statuses; a path that is not a public node
  route answers `404` on the device too, whatever the gateway sent.
- **Gating** (`Chat.Recovery.Gateway.Gating`) runs only under `vouched`. It
  listens for `NOTIFY vouch_token_changed` and coalesces changes that come
  close together into one re-check. A re-check the database fails keeps the
  tunnels and is retried in 5 s.
- **The tunnel tables are in memory.** Nothing about tunnels is stored or
  synced. A gateway restart drops the tunnels, and the devices re-register.

---

## Acceptance

- A client reaches a node behind NAT through a gateway: deposit, holding
  check and release, the harness included, with `NODES` given as gateway
  URLs.
- What the gateway relays is ciphertext only: a deposit opens under the node
  key and a release under the requester's key; the gateway's logs and memory
  hold neither share nor key.
- Registration is refused when the challenge signature is wrong, when the
  descriptor does not list this gateway, when `node_pubkey` does not hash to
  the id, under `vouched` without a vouch chain, and when a limit is hit; each
  with its reason.
- A registration replayed to another gateway fails (the host is signed).
- Revoking the operator's vouch closes the tunnel; a new descriptor without
  this gateway closes it.
- Only `/recovery/node/*` is reachable through the tunnel; any other path
  answers `404` at the gateway.
- With two gateways and one stopped, the client falls through to the other
  with a new nonce, and the operation completes.
- With two URLs and the first one refusing, with any status, the operation
  completes through the second.
- The client refuses a node set in which one gateway operator cuts the
  threshold, also when it does so by a node that runs on the gateway's own
  host.
- A recovering device whose committed URLs include one live gateway fetches
  the newest descriptor through it and uses its `urls`.
- On a device, tunnels open when it comes online and close when it goes
  offline (`pq_recovery_services` § On a device), and reconnect with backoff
  after a gateway restart.

## Status

Proposed.

## Open questions

1. **Our public gateways:** whether `gw.buckitup.xyz` runs `open` for
   everyone or `vouched` for our users only, and how many we run.
2. **Finding gateways:** beyond the servers a device syncs with and a typed
   URL, whether gateways publish themselves (a shape of gateway descriptors)
   so the endorsement screen can offer more.
3. **Gateway operators the client does not know:** whether a gateway should
   publish a descriptor signed by its owner, as nodes do, so the
   cut-the-threshold rule counts operators rather than hosts.
4. **A device that is online only now and then** gains nothing from a
   gateway. A mailbox (option D1 of the options page) would serve it, at the
   cost of an asynchronous protocol.

## References

- [PQ Recovery Services](pq_recovery_services.proposed.md) — nodes, the
  descriptor, the endorsement and the connectivity switch this builds on.
- [PQ Recovery Shares](pq_recovery_shares.proposed.md) — `node_set` and
  `node_set_hash`.
- [PQ vouch tokens](pq_vouch_tokens.in_progress.md) and
  [PQ access gating](pq_access_gating.done.md) — the device owner, the
  resource forest and `chain_distance/4`.
- PQ TURN relay (`pq_turn_relay.done.md`) — the other relay on the same host
  that needs availability, not trust.
- *Node Reachability Options*: https://claude.ai/artifact/8xjKKxNjXdRBgPVJ57Cbar
