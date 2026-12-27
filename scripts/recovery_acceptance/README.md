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

It is not part of `make test` or CI.

## What it runs

| Step | Passes when |
|---|---|
| Harness, `NODES` = the six nodes' own URLs | 10/10 scenarios |
| Harness, nodes 1–3 through gateways `gw1` and `gw2`; `gw1` is stopped at the first quorum | 10/10, and requests fell through to `gw2` with a new nonce |
| `parity.mjs` over every secret of both runs | every read endpoint answers the same JSON from the Elixir and the TypeScript indexer |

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

Data, logs and reports are in `run-*` under the work directory.

## Requirements

- `mix compile` done in `dev`; about 4 GB of free memory.
- Node.js 22 or newer, `openssl`, Postgres' `initdb` and `postgres` in `PATH`.
- [`anvil`](https://getfoundry.sh) and `mongod` in `PATH`, or their paths in
  `ANVIL` and `MONGOD`.
- `backitup-secret-recovery-sdk` and `backitup-recovery-backend` cloned in
  `../../community-secret-sharing`, or the directory in `RECOVERY_REPOS`. The
  script works on clones of its own, at the revisions the spec pins
  (`SDK_REVISION`, `BACKEND_REVISION` replace them).
- Network: `npm ci`, and `OP_RPC_URL` (default `https://mainnet.optimism.io`).

## The SDK patch

The pinned SDK does not speak the wire forms chat implements yet: its descriptor
has one `url`, and its harness deposits plaintext shares. `sdk-v3-chat.patch`
gives it `urls`, deposits encrypted to the node key, and the fall-through to a
node's next URL. An SDK that has `urls` in `src/node/protocol.ts` is used as it
is; drop the patch once one ships.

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
