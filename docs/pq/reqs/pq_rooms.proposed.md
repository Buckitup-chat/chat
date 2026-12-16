# PQ Rooms

Group conversations of up to a few hundred members, end-to-end encrypted,
on the same building blocks as two-person [dialogs](pq_dialogs.done.md):
- signed rows;
- ML-KEM-1024 key wrapping;
- causal ordering by `refs_map` ([04_ordering.md](../invariants/04_ordering.md));
- membership through [vouch tokens](pq_vouch_tokens.in_progress.md).

Status: proposed.

---

## Decisions

Taken by the owner, 2026-10-27, and on room identities 2026-12-08.

| Question | Decision |
|---|---|
| History for a new member | A per-room switch: with it on, a new member reads the whole history; with it off, only what is written after they join |
| Room types | As in the legacy rooms (`lib/chat/rooms/room.ex`): **public**, **request**, **private** |
| Size | Up to hundreds of members. Larger audiences are broadcast channels, a separate topic |
| Read state | No per-message receipts. Read state comes from [checkpoints](../invariants/07_content_polymorphism.md#checkpoint) in a later phase, possibly as a per-member "read up to here" view |
| Membership | Visible to the server |
| Room identity | Derived from its creator's keys and an index, with its own salt, as personas are ([pq_subaccounts.proposed.md](pq_subaccounts.proposed.md) § Personas) |
| Acting as the room | The owner signs the room's rows from their own session, without switching identity. The server can then link the room to its owner by the connection; accepted |

---

## Terms

| Term | Meaning |
|---|---|
| **Room identity** | A `user_cards` identity that is the room, derived from its creator's keys. `room_hash` is its `user_hash` |
| **Owner** | Holds the room identity's secret keys and acts as the room: admits, removes, rotates keys, edits settings. The creator derives the keys; co-owners receive them |
| **Owning identity** | The identity of the person that holds the room: the creator's identity that derived it, or a co-owner's identity that received its keys. A master, a persona or an added account |
| **Member** | Holds a vouch from the room and the room's key for the epochs they may read |
| **Epoch** | A period with one symmetric room key. A new epoch starts whenever someone must stop or must not start reading |

---

## The room is a derived identity

A room is derived from the keys of the identity that creates it, like a
persona, but in a family of its own:

```
IKM  = sign_skey || crypt_skey                    # the creating identity's
salt = "buckitup/room/v1"
info = I2OSP(index, 4) || label                   # labels and lengths as for personas
```

- **SDK.** `@buckitup/pq-client` adds the room family next to `personas.ts`,
  on the same `deriveAccount`, with golden vectors. The separate salt keeps
  rooms and personas apart: a persona index never names a room.
- **The list** is the owning identity's `$keyed` User Storage slot `rooms`,
  one top-level key per room so that two devices merge:

  ```json
  { "rooms": {
      "<room_hash>": { "index": 3, "created_at": 0 },
      "<another room_hash>": { "keys": { "sign_skey": "…", "crypt_skey": "…", "contact_skey": "…", "evm_skey": "…", "meta_seed": "…" }, "added_at": 0 }
  } }
  ```

  An entry with `index` is a room this identity created and derives again.
  An entry with `keys` is a room whose keys it received as a co-owner.
- **Creating needs the server.** The next index is the lowest with neither a
  slot entry nor a card on the server. The room's card is published at once
  and never becomes the owner of a server (the owner gate derived cards
  already pass).
- **Recovery without the slot:** derive indexes 0, 1, 2… and look their
  cards up; stop after 5 indexes in a row without a card. The lookups tell
  the server the hashes belong together; accepted, as for personas. Rooms
  received as a co-owner come back only with the slot.
- **Co-owners** receive the room's full key set, as a keyring entry carries
  it, and keep it in their own `rooms` slot. The keys are bearer secrets.
- **Withdrawing a co-owner** means a new room identity: a key once given
  cannot be taken back, and the creator can always derive it again.
  Revocable moderators are a later phase (see [Phases](#phases)).
- **Security is as with random keys** kept in the creator's slot. A leak of
  the room's keys does not reveal the creator's: HKDF is one-way. A leak of
  the creator's keys reveals its rooms, as it would reveal a slot encrypted
  under them.

The legacy rooms already worked this way. A room was an identity, and joining meant receiving it (`Room.approve_request/4` ciphers the room identity for the requester). Here only owners hold the room identity. Members get only the epoch keys, so removing a member is possible.

---

## Acting as the room

While the owning identity is active, the client also signs as each of its
rooms, without switching to it:
- **Only room rows** are signed as the room: its card, `room_keys`, its
  vouches and their tombstones, and its User Storage (settings). The owner's
  own messages, edits and reactions are signed by the owner, as a member.
- **As for the notes identity** ([pq_notes_to_self.proposed.md](pq_notes_to_self.proposed.md)
  § Writing as the notes identity): ingest with the room's PoP, one identity
  per request; the outbox records which identity signs each pending write.
- **Background work** runs as long as one owner's device has the owning
  identity active: approving requests in public rooms, wrapping keys for new
  members, starting a new epoch after a removal. When no owner is online,
  it waits.
- **An identity that is not active** does not act for its rooms, as it
  receives nothing else ([pq_subaccounts.proposed.md](pq_subaccounts.proposed.md)
  § Activating an identity).
- **Server access.** In `guarded` and `trust` modes the room identity needs a
  write chain to the server's owner, like any author. The owning identity
  vouches for it, as an account vouches for its notes identity.

Accepted: the server can link a room to its owner. The room's rows arrive on
the owner's connection, at close times, and in `guarded` and `trust` the
owner's vouch for the room says so in a row. Switching to the room for every
admission would hide neither, and would leave requests waiting.

---

## Membership: vouches rooted at the room

A vouch token says "the issuer trusts the subject within this scope". The server checks a chain of vouches from the scope's **root** to the author of a write (`VouchToken.chain_distance(root, subject, scope, max_depth)`). Each tree of scopes has its own root:

| Scope | Root | Grants |
|---|---|---|
| `device.<sn>.storage.write` | The server's owner | Writing to this server ([pq_access_gating.done.md](pq_access_gating.done.md)) |
| `origins.<origin_hash>.reviews.write` | The venue | Writing reviews for this venue (reviews) |
| `rooms.<room_hash>.write` | The room identity | Writing to this room |

`rooms.*` is already reserved in the resource forest as future work. This requirement adds it to `VouchToken.resource_forest/0`.

**Rules:**
- **Who issues.** A member's vouch is issued **by the room identity**: chain distance 1, maximum depth 1. Members never vouch for others into a room. Removing a member is then one tombstone and breaks no one else's chain.
- **Owners are members too.** The room vouches for each owner's own identity, so that owners write their messages as themselves.
- **Two separate checks.** On a server in `guarded` or `trust` mode, writing to a room needs both chains: to the server's owner (server access) and to the room (room access).
- **Leaving and removal.**
  - Removing a member tombstones their room vouch and starts a new epoch without them.
  - A member who leaves publishes a leave intent (see `room_requests`). An owner's client then does the same.

---

## Keys: epochs

- **The epoch key** is 32 random bytes, made by an owner. Epoch numbers start at 1 and increase.
- **Delivery** is a `room_keys` row per member per epoch: ML-KEM-1024 to the member's `crypt_pkey`, then AES-256-GCM. This is the wrap of [pq_dialogs.done.md](pq_dialogs.done.md) § Key wrapping, salt `buckitup/room-wrap/v1`.
  - About 1.6 KB per member, so a few hundred members cost a few hundred KB per epoch.
  - Every device of a member unwraps it with the account's `crypt_skey`; nothing extra is needed per device.
- **A new epoch starts:**
  - when a member is removed or leaves;
  - when a member joins and the history switch is **off**: messages written in the current epoch before they joined must stay unreadable to them.
- **History switch on:** a new member also receives `room_keys` rows for every earlier epoch.
- **Per-author message key**, so authors do not share nonce space and reactions bind to an author:

  ```
  sender_room_key = HKDF-SHA3-256(epoch_key, salt = "buckitup/room-mk/v1", info = "room-mk" || sender_hash)
  ```

  The salt `buckitup/room-mk/v1` is the one [09_symmetric_keys.md](../invariants/09_symmetric_keys.md) reserves for rooms.
- **Authorship** never depends on the shared key. Every row is signed by its author's ML-DSA-87 key, as in dialogs.
- **A removed member keeps the keys of the epochs they had.** They can still read what they could read before, and nothing after.

---

## Tables

The tables mirror the dialog tables and the integrity triad of [02_integrity.md](../invariants/02_integrity.md).

| Table | Key | Signed by | Notes |
|---|---|---|---|
| `room_keys` | `(room_hash, epoch, member_hash)` | Room identity | `kem_wrap_key`, `wrapped_epoch_key`. `deleted_flag` is always false: a key once given cannot be taken back |
| `room_requests` | `(room_hash, requester_hash)` | Requester | `intent`: `join` or `leave`. Public and request rooms only |
| `room_messages` | `message_id` | Author | As `dialog_messages`, with `room_hash` and `epoch` in place of `dialog_hash` |
| `room_messages_versions` | `(message_id, sign_hash)` | Author | As `dialog_messages_versions` |
| `room_message_reactions` | as dialogs | Reactor | `reaction_hash` is a keyed MAC under the reactor's `sender_room_key` |

No receipts table (see Decisions).

**Server checks on ingest**, besides the signature and the integrity triad:
- **`room_messages`, `room_messages_versions`, `room_message_reactions`:** the author has `chain_distance(room_hash, author, "rooms.<room_hash>.write", 1)`, and the row's `epoch` has a `room_keys` row for that author.
- **`room_keys`:** signed by the room identity.
- **`room_requests`:** signed by the requester; refused for a private room.

**Shapes:** by `room_hash`. Members subscribe to their rooms' rows and to their own `room_keys` rows by `member_hash`.

**Ordering:** `refs_map` per `room_hash`, as [04_ordering.md](../invariants/04_ordering.md) foresees ("extends to rooms once `room_hash` lands").

---

## Settings

The room's settings live in the room identity's own User Storage, sealed under the current epoch key so that every member can read them:
- name, description, avatar;
- type;
- the history switch.

On each new epoch they are resealed.

**The card name** is public:
- **Public room:** its real name, so it can be found.
- **Request or private room:** a neutral name chosen as for derived identities (`DERIVED_CARD_NAMES` in `@buckitup/pq-client`). The real name stays in the sealed settings.

---

## Joining, by type

| Type | How one joins |
|---|---|
| **Private** | Only by an owner's invitation. The owner vouches and wraps the key(s). Requests are refused |
| **Request** | The person publishes a `join` request. An owner approves it by hand: vouch and wrap |
| **Public** | As request, but an owner's client approves automatically when it sees the request. Admission waits until one of the owners' devices is online with the owning identity active |

The link to a room (QR or text) carries `room_hash`. A directory of public rooms is a later phase.

Legacy public rooms let any member approve. Here only owners admit, which keeps every member at chain distance 1 and removal clean. Moderators who admit are a later phase.

---

## What the server sees

**Sees:**
- every room's members (the vouches) and its size;
- who writes when, and message sizes;
- the epoch rotations;
- a public room's name;
- which identity owns a room: by the connection the room's rows arrive on and, in `guarded` and `trust`, by the owner's vouch for it (see [Acting as the room](#acting-as-the-room));
- that a creator's rooms belong together, when their recovery scan runs.

**Does not see:**
- the content;
- the names and settings of request and private rooms;
- which message a reaction or edit belongs to beyond its `message_id`.

---

## Phases

| Phase | Scope |
|---|---|
| **1. Private rooms** | Room identity derived from its creator; acting as the room from the owner's session; invitation, removal, leave; epochs and the history switch; messages, edits, deletions, reactions; settings |
| **2. Request and public rooms** | `room_requests`, manual and automatic approval, room links |
| **3. Read state** | Checkpoints in rooms; "read up to here" per member |
| **4. Moderators and directory** | `rooms.<room_hash>.admin`: moderators admit and remove without the room's keys. They wrap epoch keys, and their `room_keys` rows are valid by an admin chain. A directory of public rooms |

**Depends on:**
- the per-identity signer, PoP and outbox of notes to self ([pq_notes_to_self.proposed.md](pq_notes_to_self.proposed.md), phase 1);
- the room derivation in `@buckitup/pq-client`, with golden vectors;
- for rooms of a persona or an added account, the activation of [pq_subaccounts.proposed.md](pq_subaccounts.proposed.md) phase 1.

---

## Open questions

1. Rotate the epoch key on a schedule as well, for example monthly, or only on membership changes?
2. A member who leaves: should their own messages stay, as in dialogs, or offer to retract them?
3. Hard cap on members: enforce on the server (count of room vouches), or leave it to the client?
