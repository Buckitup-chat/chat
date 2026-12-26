# PQ Account Seed — one secret per account, kept for the recovery phrase

Status: proposed. Changes key generation in `@buckitup/pq-client`
(`identity.ts`, `derivedIdentity.ts`, `personas.ts`, `accountBackup.ts`).
Where subaccount entries live is [pq_subaccount_keys.proposed.md](pq_subaccount_keys.proposed.md).

---

## Today

`generateIdentityKeys` draws a 32-byte ML-DSA seed and wipes it. ML-KEM,
`contact_skey`, `evm_skey` and `meta_seed` are random each on their own. No
single value regenerates an account, so there is nothing to write down as a
phrase.

## Account seed

One 32-byte random `account_seed` per new account. Every key of the account
derives from it, with the same labels and lengths as derived identities
(`identityFamily(...).account()`), but with the seed as input key material:

```
PRK  = HKDF-Extract(salt = "buckitup/account/v1", IKM = account_seed)   # SHA3-256
sign    = ML-DSA-87.KeyGen(HKDF-Expand(PRK, "sign", 32))
crypt   = ML-KEM-1024.KeyGen(HKDF-Expand(PRK, "crypt", 64))
contact = secp256k1 scalar from HKDF-Expand(PRK, "contact", 48)   # as derived identities reduce it
evm     = secp256k1 scalar from HKDF-Expand(PRK, "evm", 48)
meta_seed = HKDF-Expand(PRK, "meta", 32)
```

The SDK pins this with golden vectors.

**Recovery phrase:** BIP-39, 24 English words, encoding exactly the 32
bytes plus the 8-bit checksum. There is no BIP-39 PBKDF2 step and no
passphrase: the words are the seed.

---

## Subaccounts: their own seed (personas v2)

Today a persona's keys come straight from its parent's PRK (`buckitup/persona/v1`).
There is no value that yields one persona without its siblings. v2 inserts a
seed per persona:

```
persona_seed(P, i) = HKDF(IKM = P.sign_skey || P.crypt_skey,
                          salt = "buckitup/persona/v2",
                          info = I2OSP(i, 4) || "seed", L = 32)
persona keys       = account keys from persona_seed   (as above)
```

```mermaid
flowchart TD
  W["24 words"] <--> S["account_seed A"]
  S --> KA["keys of A"]
  KA -- "i = 0" --> S0["persona_seed A-1"] --> K0["keys of A-1"]
  KA -- "i = 1" --> S1["persona_seed A-2"] --> K1["keys of A-2"]
  K0 -- "i = 0" --> S00["persona_seed A-1-1"]
  KA -.-> N["notes identity of A<br/>(from keys, unchanged)"]
  B["account_seed B<br/>(added account)"] --> KB["keys of B"]
```

- **A persona's seed reveals only that persona,** together with what
  derives from it: its own personas and its notes. HKDF cannot be run
  backwards to the parent, and each index has its own `info`, so one
  persona's seed tells nothing about the parent or a sibling.
- The phrase of A restores A, its personas by scan, and every v2 persona's
  seed and phrase.
- An added account brings its own seed, if it has one; nobody can derive it.

### Personas v1: two options

Personas v1 (`buckitup/persona/v1`) are in chat-frontend `main` since
2026-12-08. Accounts themselves are not affected by either option. An account
created before this spec has no seed and keeps working as it does: same keys,
same card, same backups. Only the recovery phrase is unavailable to it.

| | **A. Keep v1 next to v2** | **B. Drop v1 (chosen)** |
|---|---|---|
| New personas | v2 | v2 |
| Existing v1 personas | Keep working. Their keys are in the keyring, and the client can still derive them | Keep working from their keyring entry, as added accounts without a seed |
| Recovery scan when User Storage is lost | Finds v1 and v2 | Finds v2 only; a v1 persona whose keyring entry is lost is lost |
| A v1 persona's phrase | None | None |
| Code | Two derivations, two scans, two sets of golden vectors | One of each |
| Order | — | Ship the keyring migration (every v1 persona gets an entry, [pq_subaccount_keys.proposed.md](pq_subaccount_keys.proposed.md) § Migration), then remove v1 derivation in a later release |

B is chosen because no real user is known to have v1 personas; they exist
on staging and in tests. If one does, B costs them only the scan fallback,
not the persona.

---

## Where the seed is kept

| Place | Field | For |
|---|---|---|
| Device vault | `account_seed` beside `sign_skey`… | Showing the master's phrase |
| Account payload `{ identity, keys }` | `keys.account_seed` | Travels everywhere the payload does: backup file, recovery envelope, passkey copy, device link |
| Keyring entry | `keys.account_seed` | The phrase of each subaccount, on any device of the set |
| User Storage, own slot | none | Not needed: every way to reach the keys already carries the seed |

**Checks.** Wherever a payload or entry with `account_seed` is read, derive
every key from the seed and compare it with the stored keys. A mismatch is
refused on import and shown as damaged in the keyring. A missing field means
the account was created before this spec; it is not an error.

**Compatibility.** `backupAccountKeysOf` keeps the known fields only. An
older client drops `account_seed` on restore: the account works, but that
device cannot show the phrase. Stored keys stay the format's source of
truth, and the seed is an addition.

---

## Phrase in the client

- "Show recovery phrase" exists for the active identity if it has a seed.
  It asks for the passkey every time and shows that identity's words only.
- Restoring from a phrase works like restoring from a payload. Derive the
  keys, find the card by `user_hash`, open User Storage, and the set
  follows. A persona's phrase restores the persona as a standalone account,
  which then becomes the master on that device.
- An account without a seed (created before this) says so. Its recovery is
  the file, the guardians or the passkey copy. A phrase cannot be added to
  it later, because its keys were not derived from one.
