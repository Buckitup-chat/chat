# PQ Subaccount Keys — where the set is kept

Status: proposed. Amends [pq_subaccounts.proposed.md](pq_subaccounts.proposed.md)
(§ Personas, § Keyring, § Switching the master, § Recovery). The account seed
each entry may carry is [pq_account_seed.proposed.md](pq_account_seed.proposed.md).

---

## Problem

- **The master changes.** Today device 1 opens A; tomorrow it may open A-1,
  a persona of A. The account an identity was derived from is not
  necessarily the master.
- **Relatives part.** A-1 may be added to B's keyring. B cannot derive A-1,
  and nothing should tell B that A-1 came from A.
- **Derivation alone is not storage.** Today no secret key of a persona is
  stored: a persona exists only while its creating account is in the set.

## Rule

Every identity of the person's set except the master has a keyring entry with
its full keys, derived or not. Derivation remains a fallback that works
when User Storage is lost.

---

## Where keys live

```mermaid
flowchart LR
  subgraph device["Device"]
    V["Vault (passkey)<br/>master keys<br/>+ keyring copy"]
  end
  subgraph server["Server · User Storage of the master"]
    K["slot keyring<br/>entry per identity:<br/>keys, card, persona index"]
    E["recovery envelope<br/>(master payload)"]
  end
  F["Backup file<br/>master payload<br/>+ keyring snapshot"]
  V <-- "merge on open" --> K
  E -- "restores master" --> K
  F -- "restores master<br/>and re-adds entries" --> K
  K -- "each entry opens its<br/>own User Storage" --> K2["keyrings of entries<br/>(recursive set)"]
```

| Place | Holds | Role |
|---|---|---|
| Master's User Storage, slot `keyring` | One entry per identity of the set | Source of truth across devices |
| Device vault | Master keys and a copy of every entry this device has read or written | Offline activation; heals a lost slot |
| Backup file | Master payload and, by default, a snapshot of the keyring | The only copy of added accounts that survives losing both the server and every device |
| Recovery envelope, passkey copy, guardians | Master payload only, as today | Restore the master; the set follows from User Storage |
| Derivation | Personas of any account whose keys are known | Fallback scan (§ Personas, recovery) |

## Entry

The keyring entry of [pq_subaccounts.proposed.md](pq_subaccounts.proposed.md)
§ Keyring, with two additions:

```json
"<user_hash>": {
  "label": "…", "server": "https://…", "card": { "…": "…" }, "added_at": 0,
  "keys": { "sign_skey": "…", "crypt_skey": "…", "contact_skey": "…",
            "evm_skey": "…", "meta_seed": "…", "account_seed": "…" },
  "persona": { "index": 3 }
}
```

- **`persona.index`**: present only when the identity is a persona of the
  account that owns this keyring. It replaces the `personas` slot: names
  live in `label`, hiding is `hidden: true`, and the next free index skips
  every listed index.
- **`keys.account_seed`**: optional, see the seed spec.
- **Detach** leaves a tombstone `{ "detached_at": 0 }` under the same key,
  so a device's vault copy does not add the entry back.

---

## Lineage

Lineage is computed, not stored separately: a persona entry in P's keyring
means "derived from P at this index".

- The check: `derivePersona(P, index).user_hash` must equal the entry's key.
  Otherwise the entry is marked damaged and is never activated.
- **The export payload `{ identity, keys }` carries no index.** When A-1 is
  added to B, B's entry has no `persona` field. B sees an unrelated account.
- If A joins B's set later, A's keyring shows A-1 as its persona again. The
  relation appears only to someone who already holds A's keys.

---

## Switching the master

Any identity of the set can become the master on a device, a persona
included.

```mermaid
sequenceDiagram
  participant D as Device 1
  participant A as A · User Storage
  participant A1 as A-1 · User Storage
  Note over A: keyring: A-1 {persona: 0}
  D->>A1: A-1 keyring lacks A → add A (full keys)
  D->>D: re-lock vault around A-1 keys, same passkey
  Note over D: master = A-1; set = A-1 → A → A-1 (each once)
  Note over A: unchanged; lineage A-1 ← A still readable through A
```

1. If the old master has no entry in the new master's keyring, add one with its full keys.
2. Re-lock the device's vault around the new master's keys. The keyring copy stays in the vault.
3. Nothing is removed from any keyring. Other devices keep their own master.

The old restriction "a persona cannot become a master" goes. With its keys
stored, a persona can have backups of its own like any account.

---

## Vault copy

- **On opening the master:** merge the vault copy with the slot.
  - An entry missing from the slot and not tombstoned there is written
    back. This is how a slot lost on the server heals from any device that
    still holds the copy.
  - An entry missing from the copy is added to it.
  - A tombstone in the slot removes the entry from the copy.
- **On add or detach:** the copy is updated in the same step as the slot.
- **On logout:** the copy stays in the vault, locked with it.

---

## Backup file snapshot

On by default. The person can turn it off when saving the file.

```json
{ "identity": { "…": "…" }, "keys": { "…": "…" },
  "keyring": { "entries": { "<user_hash>": { "…": "an entry as in the slot" } },
               "taken_at": 0 } }
```

- **What it holds:** the master's own keyring entries, without tombstones.
  Entries of deeper keyrings are not copied. Each added account brings its
  own keyring from its User Storage or from its own backup file.
- **On restore:** every entry passes the entry checks and is merged into the
  slot the same way as a vault copy. An entry the slot has tombstoned since
  `taken_at` stays detached.
- **Older clients** read `identity` and `keys` and ignore `keyring`. The
  master is restored and the snapshot is skipped.
- The file is no more sensitive than before. It already carries the master's
  keys, and those open the keyring slot.

---

## What comes back

| Restored from | User Storage alive | User Storage lost |
|---|---|---|
| Envelope, passkey copy, guardians, recovery phrase | Master and the whole set | Master; its personas by scan; added accounts from any device that still holds the vault copy |
| Backup file | Master and the whole set | Master and the snapshot (entries as of the file's date); personas by scan |

---

## Migration

- Existing personas (v1, no seed) get keyring entries the first time their
  account is active on a device: derive, check, write.
- After that the `personas` slot is read once and folded into the keyring;
  nothing writes it again.
- Once v1 derivation is removed, the recovery scan covers v2 personas only
  ([pq_account_seed.proposed.md](pq_account_seed.proposed.md) § Personas v1: two options).
