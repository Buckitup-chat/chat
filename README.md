# Installation

1. Install [`asdf`](https://asdf-vm.com/guide/getting-started.html)
2. Run `asdf install` in project dir
3. Run `mix deps.get`
4. In `assets/js` run `npm install`
5. Run `make iex` in project dir to start server on [`localhost:4444`](http://localhost:4444) and shell. You can exit shell with double `Ctrl-C` and stop the server.


# Server deploy environment

Runtime env vars read by `config/runtime.exs` (server deploys only; devices use platform config):

| Var | Purpose |
|---|---|
| `SECRET_KEY_BASE` | Cookie/session signing secret (prod, required) |
| `DATABASE_URL` | PostgreSQL URL (prod, required), `POOL_SIZE` optional |
| `PHX_HOST`, `PORT`, `APP_NAME` | Endpoint host, port, Gigalixir app name |
| `BUCKITUP_FW_KEYS` | Firmware encryption keys: comma-separated 64-char hex, append-only, last key = current release key. Unset or empty → no keys, only plain `.fw` accepted. Invalid value stops the server at boot. Never log it. |

A server on a local device (its own domain, certificate and nginx): [docs/deploy/local_device.md](./docs/deploy/local_device.md).


# CSS class naming conventions

1. `x-` prefixed classes are for logic binding, not for layout
2. `a-` prefixed classes are to aggregate/apply tailwind ones or create our own classes
3. `t-` prefixed classes are for test anchors


# Logging recommendation

Using IO data as arguments to the logging function will give a little performance:
  * https://elixirforum.com/t/understanding-iodata/3932/3
  * https://10consulting.com/2016/10/28/elixir-io-lists/


# Technical info

See [docs/README.md](./docs/README.md) for the full documentation index — split into:
- [`docs/trusted/`](./docs/trusted/) (server ECC + CubDB) 
- [`docs/pq/`](./docs/pq/) (frontend post-quantum + Electric/Postgres).
