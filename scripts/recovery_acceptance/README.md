# Recovery acceptance

End-to-end acceptance of the recovery services
([`pq_recovery_services`](../../docs/pq/reqs/pq_recovery_services.proposed.md)
and [`pq_recovery_node_gateway`](../../docs/pq/reqs/pq_recovery_node_gateway.proposed.md),
§ Acceptance): the SDK's own harness against six Elixir custodian nodes and the
TypeScript relayer.

```bash
make recovery-acceptance                       # everything, about 22 minutes
ONLY=8,9 make recovery-acceptance              # two scenarios without a time lock, about 4 minutes
make recovery-acceptance WORK=/path/to/dir     # keeps the checkouts there for the next run
```

It is not part of `make test` or CI. It ends with `ACCEPTED` only when all ten
scenarios passed in both runs; with `ONLY` the best it says is `PARTIAL`.

## What it runs

| Step | Passes when |
|---|---|
| Harness, `NODES` = the six nodes' own URLs | 10/10 scenarios |
| Harness, nodes 1–3 through gateways `gw1` and `gw2`; `gw1` is stopped at the first quorum | 10/10, and after the stop requests fell through to `gw2`, each with a new nonce |
| Holding check of nodes 1–3 through `gw2`, `gw1` still down | a held share answers its version, an unknown id `404` |
| `parity.mjs` over every secret of both runs | every read endpoint answers `200` and the same JSON from the Elixir and the TypeScript indexer |

A process of the stack that ends by itself fails the run too. Fall-through is
seen by `fall_through.mjs`, preloaded into the harness: it watches `fetch`, so
it works with any SDK.

The two harness runs go at the same time, against the same nodes. The time locks
are real time, 10 to 15 minutes.

## The stack

All of it is local, and stops with the script:

- **The chain** is `anvil` with OP Mainnet's chain id, and the test deployment's
  own bytecode, read from OP Mainnet, at its own addresses. Nothing is written to
  OP Mainnet and no ETH is spent.
- **The relayer** is `backitup-recovery-backend`, with `mongod`.
- **Eight chat instances** (six nodes, two gateways) from the dev build, on
  `https://<name>.recovery.localhost:145xx`, each with its own data directory and
  database in a Postgres cluster of the run's own. No developer data is touched.
  `instance.exs` boots one, and endorses its node as the owner's client would.
  Rate limits are the default ones, so the harness has to wait when it gets a
  `429`.

The script refuses to start while something listens on a port of the stack.

Data, `logs/` and the reports (`harness-direct.json`, `harness-gateways.json`)
are in `run-*` under the work directory. A default work directory is removed
after a run that passed and kept, its path printed, after one that did not; one
given as `WORK` always stays.

## Requirements

- `mix compile` done in `dev`; about 4 GB of free memory.
- Node.js 22 or newer, `openssl`, Postgres' `initdb` and `postgres` in `PATH`.
- [`anvil`](https://getfoundry.sh) and `mongod` in `PATH`, or their paths in
  `ANVIL` and `MONGOD`.
- `backitup-secret-recovery-sdk` and `backitup-recovery-backend` cloned in
  `../../community-secret-sharing`, or the directory in `RECOVERY_REPOS`. The
  script works on clones of its own, at the revisions the spec pins
  (`SDK_REVISION`, `BACKEND_REVISION` replace them), and builds a clone again
  when its revision or the patch changed.
- Network: `npm ci`, and `OP_RPC_URL` (default `https://mainnet.optimism.io`).

## The SDK patch

The pinned SDK does not speak the wire forms chat implements yet: its descriptor
has one `url`, and its harness deposits plaintext shares. `sdk-v3-chat.patch`
gives it `urls`, deposits encrypted to the node key, the fall-through to a
node's next URL, and a wait when a gateway answers `429`. An SDK that has `urls`
in `src/node/protocol.ts` is used as it is; drop the patch once one ships. If
that one does not wait after a `429`, its scenarios can fail on the rate limits.

## Against OP Mainnet itself

The harness then needs a deployed relayer, whose dispatcher pays the gas, and
nodes that serve chain 10. In a patched SDK checkout, after `npm run build`:

```bash
CHAIN_ID=10 RPC_URL=https://… \
SECRET_RECOVERY_ADDRESS=0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3 \
KEY_REGISTRY_ADDRESS=0x8364c4550CA2171A9bB2277B74C8B73ae2eBF21c \
RELAYER_URL=https://… NODES="n_…@https://…/recovery/node,n_…@https://… https://…" \
node harness/run.mjs

node scripts/recovery_acceptance/parity.mjs \
  https://<chat>/recovery/api https://<relayer>/api harness/out/report.json
```

`START_BLOCK` of both indexers is 157813997. A node's URLs are separated by
spaces, nodes by commas.
