# Integrity

> Status: **solved** — every row in `user_cards`, `user_storage`, `files`, and `file_chunks` is self-authenticating via `sign_b64`.

## Problem

Because writes propagate between peers without central arbitration (see [electric_network_sync.done.md](../reqs/electric_network_sync.done.md)), a row's authenticity cannot depend on the server that served it. The row itself must prove it came from the legitimate owner, and any tampering with stored fields must be detectable by any consumer at any time.

## Approach

**Integrity is achieved by up to three fields — `deleted_flag`, `owner_timestamp`, `sign_b64` — carried by every signable PQ row.** Together they form the integrity triad; nothing else is required to make a row self-authenticating, replay-resistant, and (where deletion applies) deletion-safe. `owner_timestamp` and `sign_b64` are non-negotiable on every signable row. `deleted_flag` is included wherever the row can be tombstoned; it is deliberately omitted on rows that are structurally immutable or append-only, since there is nothing to tombstone — see [Exceptions](#exceptions-to-deleted_flag) below.

| Field | Role |
|---|---|
| `deleted_flag` | Boolean under the signature — makes *deletion* a first-class, signed claim rather than an unauthenticated server-side op. A soft-delete is a newer signed row with `deleted_flag: true` and a higher `owner_timestamp`. Omitted on rows with no delete semantics (see Exceptions). |
| `owner_timestamp` | Monotonic counter chosen by the owner. Included in `sign_b64`, so it cannot be rewritten; used to reject replays and to order supersessions (a newer signed row with a higher `owner_timestamp` overrides an older one). |
| `sign_b64` | ML-DSA-87 signature over a canonical serialization of every other field in the row (including `deleted_flag` and `owner_timestamp` when present). Any mutation to any signed field invalidates it. |

`owner_timestamp` + `sign_b64` are the non-negotiable pair. `deleted_flag` joined them as the pattern's origin case on `user_cards` (`priv/repo/migrations/20260317071358_add_integrity_fields_to_user_cards.exs`); `user_storage`, `files`, and later signable tables each adopted the same triad in their own creation migrations, not through that one migration. The signing key is the row owner's `sign_skey`; the verifying key (`sign_pkey`) is discoverable via the owner's `user_cards` row, which itself is self-signed.

### Exceptions to `deleted_flag`

A signable row omits `deleted_flag` only when it is structurally immutable or append-only — no operation could ever need to tombstone it:

| Table | Why no `deleted_flag` |
|---|---|
| `file_chunks` | Content-addressed and immutable once written; a file is retracted by tombstoning its parent `files` row, not the individual chunk. |
| `dialog_message_receipts` | Delivery/read receipts are irreversible facts about the past — nothing to retract. |

Any new signable schema that omits `deleted_flag` must document its reason here.

### Canonical serialization

The signature payload is built from all fields (except `sign_b64` itself and any field derived from it, such as `sign_hash`), sorted in lexicographical order by column name. Each field is **length-framed**: its string-encoded value is preceded by a 4-byte unsigned big-endian length (`u32be`). The payload is a raw binary, not a UTF-8 string.

```
payload = for each field (sorted by key):
            encoded = string_encode(value)    # per-type rules below
            u32be(byte_size(encoded)) || encoded
```

This framing makes the serialization **injective**: distinct field values always produce distinct payloads, regardless of how field boundaries align. Without it, adjacent variable-length fields (e.g. `name` + `owner_timestamp`) can be shifted to produce the same concatenated bytes — a collision that lets an attacker reuse someone else's signature on forged field values.

Per-type encoding (applied before length-framing):

| Column type | Encoding |
|---|---|
| binary (`_b64`, `_cert`, `_pkey`) | base64 |
| binary (`_hash`) | prefixed hex (e.g. `"u_"`, `"uss_"`) |
| uuid | standard UUID string |
| string | raw UTF-8 |
| integer | decimal |
| datetime | ISO 8601 basic format |
| array of binary | concatenated base64 elements: `base64(el0)base64(el1)...` |
| boolean | `"true"` / `"false"` |
| null | `"null"` |

See `Chat.Data.Integrity.signature_payload/1` for the reference implementation.

**Booleans added later are signed only when `true`.** A boolean column added to a table that already holds signed rows (`review.contacts_only_flag`) is left out of the payload unless it is `true`, so the old rows, signed without it, keep verifying. The schema's `Signable` impl names such columns in `Integrity.drop_unless_true/2`; a client building the payload leaves them out the same way.

The `_hash` encoding is enforced, not just conventional: every `_hash`-suffixed signable field must hold an already-prefixed string. The custom `Chat.Data.Types.PrefixedHash`-based Ecto types produce this on `cast`/`load`, and `Chat.Data.Integrity`'s `_hash` branch raises at signing time if a field holds anything else — a raw `:binary` `_hash` field can no longer silently sign unprefixed bytes.

Trust bootstrap:

1. A `user_cards` row binds `sign_pkey` to `user_hash` (where `user_hash = "u_" + hex(SHA3-512(sign_pkey))`). Anyone can re-hash `sign_pkey` and confirm the binding with zero external state.
2. `contact_pkey` and `crypt_pkey` are bound to that identity via `contact_cert` / `crypt_cert` — bare ML-DSA-87 signatures over the pubkey bytes, no X.509.
3. Every dependent row (e.g. `user_storage`) names its owner's `user_hash` and signs itself with the same `sign_skey` using the same triad, so verification is: fetch `user_cards` row → verify self-signature → use its `sign_pkey` to verify the dependent row.

## Where this lives

- **Field-level schema + algorithms**: [pq_user.done.md](../reqs/pq_user.done.md)
- **Storage row integrity**: [pq_user_storage.done.md §3.1 / §5.2](../reqs/pq_user_storage.done.md) (`sign_hash`, `sign_b64`)
- **Table layout**: [SCHEMAS.md](../dev/SCHEMAS.md) — `user_cards` is the canonical example; `sign_b64`, `owner_timestamp`, `deleted_flag` all listed as `NOT NULL`.
- **Reference schema modules**: `Chat.Data.Schemas.UserCard`, `Chat.Data.Schemas.File`, `Chat.Data.Schemas.FileChunk` — `Signable` impl drops only `sign_b64` (and derived fields like `sign_hash`) and `__meta__`, so every other field is covered by the signature.
- **Cross-implementation conformance vectors**: [`test/fixtures/pq_conformance_vectors.json`](../../../test/fixtures/pq_conformance_vectors.json) — pins byte-exact payloads and hash constructions that both backend and frontend must agree on. See [SCHEMAS.md — Conformance Vectors](../dev/SCHEMAS.md#conformance-vectors).
- **Verification primitive**: `Chat.Data.Integrity.verify_signature/1` (protocol-driven, same for every signable schema).
- **Where verification runs**: each shape module's `ingest_configure_writer/2` (the `Chat.Data.Shapes.Shape` behaviour, `lib/chat/data/shapes/shape.ex`) passes a model-specific 3-arity `validate` function — e.g. `Chat.Data.User.Validation.user_card_validate/3`, `Chat.Data.File.Validation.file_validate/3` — as the `:validate` option to `Phoenix.Sync.Writer.allow/4`; that function calls `Integrity.verify_signature/1` (via the shared `validate_signature/1` helper) plus timestamp-monotonicity checks. [Electric_Abstraction_Layer.md](../electric/Electric_Abstraction_Layer.md) records the original design intent behind this layering (its `authorize/2`/`validate/3`/`apply/3` sketch was never implemented verbatim — see that doc's "Current Implementation" section for what was actually built).

## Invariants

- A row without a valid `sign_b64` is indistinguishable from garbage — peers reject it on ingest and peer-sync consumers must re-verify on receive (peer writes bypass PoP but **not** signature validation).
- `owner_timestamp` is strictly monotonic per row key. An incoming update with `owner_timestamp <= existing` is rejected as a replay, even if its signature verifies.
- `deleted_flag` is never flipped outside a fresh signed row — deletes are as authenticated as creates. There is no server-side "delete" operation that bypasses the owner.
- `user_hash` is derived, never asserted — server never needs to trust a client's claim of who they are; it recomputes.
- Certificates (`contact_cert`, `crypt_cert`) are raw signatures, not wrapped structures. Anyone holding `sign_pkey` can verify without parsing ASN.1.

## Relationship to Proof-of-Possession

PoP proves *the submitter* controls the key at request time. Integrity proves *the row* was authored by the key holder at some point. Both are required:

- PoP alone: an attacker with a stale valid row could still submit it — integrity catches mismatches.
- Integrity alone: anyone holding a historical signed row could re-submit it — PoP (+ `owner_timestamp` monotonicity) prevents that.

## Open extensions

- Cross-table integrity (e.g. a `user_storage` row referring to a `user_card` that was later rotated).
- Signature versioning for algorithm migration (post-ML-DSA-87 successors).
