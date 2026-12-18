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

Taken by the owner: 2026-10-27; on room identities 2026-12-08; on epochs,
moderators and blocking 2026-12-16.

| Question | Decision |
|---|---|
| History for a new member | The whole history: whoever approves a member gives them the keys of all epochs. Replaces the per-room history switch of 2026-10-27 |
| Room types | As in the legacy rooms (`lib/chat/rooms/room.ex`): **public**, **request**, **private** |
| Size | Up to hundreds of members. Larger audiences are broadcast channels, a separate topic |
| Read state | No per-message receipts. Read state comes from [checkpoints](../invariants/07_content_polymorphism.md#checkpoint) in a later phase, possibly as a per-member "read up to here" view |
| Membership | Visible to the server |
| Room identity | Derived from its creator's keys and an index, with its own salt, as personas are ([pq_subaccounts.proposed.md](pq_subaccounts.proposed.md) § Personas) |
| Acting as the room | The owner signs the room's rows from their own session, without switching identity. The server can then link the room to its owner by the connection; accepted |
| Who changes the epoch | Only an admin, that is, an owner: a holder of the room identity's keys. Moderators never start an epoch |
| Who blocks a member | Anyone above them in the vouch chain: the moderator who approved them, or an admin. A block stops their writing at once |
| Keys on approval | The moderator who approves a user gives them the keys of all epochs |
| Keys on a new epoch | Each moderator who has received the new key checks that every user they approved (their vouch children) has it too, and supplies it where it is missing |

---

## Terms

| Term | Meaning |
|---|---|
| **Room identity** | A `user_cards` identity that is the room, derived from its creator's keys. `room_hash` is its `user_hash` |
| **Owner**, or **admin** | Holds the room identity's secret keys and acts as the room: admits, removes, appoints moderators, starts epochs, edits settings. The creator derives the keys; co-owners receive them |
| **Owning identity** | The identity of the person that holds the room: the creator's identity that derived it, or a co-owner's identity that received its keys. A master, a persona or an added account |
| **Moderator** | A member the room has vouched for with `rooms.<room_hash>.moderate`. Approves and blocks users, and hands out epoch keys, signing as themselves. Does not hold the room's keys |
| **Member** | Holds a write vouch from the room or from a moderator, and the keys of all epochs up to the current one |
| **Vouch children** | The members whose write vouch a given moderator issued |
| **Block** | A tombstone on a member's write vouch by someone above them in the chain. Stops writing; reading of new messages stops with the next epoch |
| **Epoch** | A period with one symmetric room key. An admin starts a new one when someone must stop reading |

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
  A person who should approve and block, but be withdrawable, is made a
  moderator instead.
- **Security is as with random keys** kept in the creator's slot. A leak of
  the room's keys does not reveal the creator's: HKDF is one-way. A leak of
  the creator's keys reveals its rooms, as it would reveal a slot encrypted
  under them.

The legacy rooms already worked this way. A room was an identity, and joining meant receiving it (`Room.approve_request/4` ciphers the room identity for the requester). Here only owners hold the room identity. Moderators and members get only the epoch keys, so removing them is possible.

---

## Acting as the room

While the owning identity is active, the client also signs as each of its
rooms, without switching to it:
- **Only room rows** are signed as the room: its card, `room_epochs`, the
  `room_keys` an owner wraps, its vouches and their tombstones, and its User Storage (settings). The owner's
  own messages, edits and reactions are signed by the owner, as a member.
- **As for the notes identity** ([pq_notes_to_self.proposed.md](pq_notes_to_self.proposed.md)
  § Writing as the notes identity): ingest with the room's PoP, one identity
  per request; the outbox records which identity signs each pending write.
- **Background work** runs as long as one owner's device has the owning
  identity active: approving requests in public rooms, wrapping keys for new
  members, starting a new epoch after a removal. When no owner is online,
  new epochs wait; approving, blocking and handing out existing keys go on
  as long as a moderator is online.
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
| `rooms.<room_hash>.moderate` | The room identity | Approving and blocking users in this room, handing out its epoch keys |

`rooms.*` is already reserved in the resource forest as future work. This requirement adds both scopes to `VouchToken.resource_forest/0`.

**Rules:**
- **Who issues.** A `moderate` vouch is issued only by the room identity. A `write` vouch is issued by the room identity or by a moderator. An ordinary member's vouch admits nobody.

  ```
  room identity ──write──▶ member
        │
        └──moderate + write──▶ moderator ──write──▶ member (vouch child)
  ```

- **Who may write.** A subject may write to the room when both hold:
  1. a live `write` vouch for them was issued by the room identity, or by an issuer with `chain_distance(room_hash, issuer, "rooms.<room_hash>.moderate", 1)`;
  2. they are not blocked.

  Walking the `write` scope alone is not enough: it would let any member vouch for others.
- **Owners are members too.** The room vouches for each owner's own identity, so that owners write their messages as themselves.
- **Two separate checks.** On a server in `guarded` or `trust` mode, writing to a room needs both chains: to the server's owner (server access) and to the room (room access).
- **Blocking.** Anyone above a member in the vouch chain can block their writing:
  - a moderator, for the users they approved, by tombstoning the `write` vouch they issued;
  - an admin, for anyone including moderators, by a `write` tombstone signed as the room. It needs no earlier vouch from the room.

  A block takes effect as soon as a server has the tombstone, without a new epoch. It holds even if another moderator also vouches for the user. The room's own signed row decides last: a live `write` vouch from the room lifts a moderator's block, and a room tombstone overrides every moderator's vouch. A moderator lifts their own block with a newer vouch.

  The server sees only the latest row per issuer and subject, so it cannot tell a withdrawn approval from a tombstone by a moderator who never approved the user. Clients offer blocking only for one's own vouch children. A moderator who bypasses that is overruled by an admin.
- **Removal is a block plus a new epoch.** After the block an admin's client starts an epoch without the member. Until then they cannot write but can still read new messages.
- **Leaving.** A member who leaves publishes a leave intent (see `room_requests`). The moderator who approved them, or an admin, tombstones their vouch, and an admin's client starts a new epoch.
- **Withdrawing a moderator.** An admin tombstones their `moderate` vouch, and their `write` vouch as well if they must leave the room. Their vouch children lose their chain with it, so the admin's client first vouches, as the room, for the children who stay. Blocks the moderator made stop counting too, so it also tombstones, as the room, the users who must remain blocked.

---

## Keys: epochs

- **The epoch key** is 32 random bytes, made by an admin. Epoch numbers start at 1 and increase.
- **Only an admin changes the epoch.** An epoch exists when its `room_epochs` row does, and that row is valid only signed by the room identity. It carries `key_check`, by which anyone holding a key can tell that it is the key of this epoch:

  ```
  key_check = HKDF-SHA3-256(epoch_key, salt = "buckitup/room-epoch/v1", info = room_hash || I2OSP(epoch, 4))
  ```

- **Delivery** is a `room_keys` row per member per epoch: ML-KEM-1024 to the member's `crypt_pkey`, then AES-256-GCM. This is the wrap of [pq_dialogs.done.md](pq_dialogs.done.md) § Key wrapping, salt `buckitup/room-wrap/v1`.
  - About 1.6 KB per member, so a few hundred members cost a few hundred KB per epoch.
  - Every device of a member unwraps it with the account's `crypt_skey`; nothing extra is needed per device.
  - The wrap is signed by whoever made it: an admin as the room, a moderator as themselves.
  - The member checks an unwrapped key against `key_check` and ignores the row if it does not match. A wrong key from one issuer therefore does not stand in the way of the right one from another.
- **A new epoch starts** when a member is blocked, removed or leaves. Joining does not start one: a new member reads the whole history.

### Starting an epoch

An admin's client:
1. publishes the tombstones of those who must stop reading;
2. makes the key and publishes the `room_epochs` row;
3. wraps the key for every member with a live chain, moderators first;
4. reseals the settings (see [Settings](#settings)).

### Approving a user

The moderator's client, or an admin's:
1. publishes the `write` vouch;
2. wraps for the user the keys of **all** epochs, from 1 to the current one. A moderator has them all, having received them the same way.

### Rechecking after a new epoch

The admin's client may stop halfway through the wraps, or not yet know of a user just approved by a moderator. So when a moderator's client sees a new `room_epochs` row:
1. it waits for its own key to that epoch. **Without the key it does nothing**; a moderator who was excluded never gets one;
2. it goes through its vouch children and skips those who are blocked;
3. for each of the others without a `room_keys` row for the epoch, it wraps the key and publishes the row.

It repeats the check when it comes online and after each approval, for all epochs. An admin's client does the same for every member. A member without a key to the current epoch waits for either.

### Using the key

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
| `room_epochs` | `(room_hash, epoch)` | Room identity | `key_check`. Never changed; `deleted_flag` is always false |
| `room_keys` | `(room_hash, epoch, member_hash, issuer_hash)` | `issuer_hash`: the room identity or a moderator | `kem_wrap_key`, `wrapped_epoch_key`. `deleted_flag` is always false: a key once given cannot be taken back |
| `room_requests` | `(room_hash, requester_hash)` | Requester | `intent`: `join` or `leave`. Public and request rooms only |
| `room_messages` | `message_id` | Author | As `dialog_messages`, with `room_hash` and `epoch` in place of `dialog_hash` |
| `room_messages_versions` | `(message_id, sign_hash)` | Author | As `dialog_messages_versions` |
| `room_message_reactions` | as dialogs | Reactor | `reaction_hash` is a keyed MAC under the reactor's `sender_room_key` |

No receipts table (see Decisions).

**Server checks on ingest**, besides the signature and the integrity triad:
- **`room_messages`, `room_messages_versions`, `room_message_reactions`:** the author may write to the room (see [Membership](#membership-vouches-rooted-at-the-room), "Who may write"), and the row's `epoch` has a `room_keys` row for that author.
- **`room_epochs`:** signed by the room identity.
- **`room_keys`:** signed by `issuer_hash`, which is the room identity or an issuer with a live `moderate` vouch from it; the `epoch` has a `room_epochs` row; the member may write to the room. The last check keeps a moderator who has not yet seen a block from handing the new key to a blocked user.
- **`room_requests`:** signed by the requester; refused for a private room.

**Shapes:** by `room_hash`. Members subscribe to their rooms' rows, `room_epochs` included, and to their own `room_keys` rows by `member_hash`. Moderators and admins subscribe to all `room_keys` rows of the room, to see who lacks a key.

**Ordering:** `refs_map` per `room_hash`, as [04_ordering.md](../invariants/04_ordering.md) foresees ("extends to rooms once `room_hash` lands").

---

## Settings

The room's settings live in the room identity's own User Storage, sealed under the current epoch key so that every member can read them:
- name, description, avatar;
- type.

On each new epoch they are resealed.

**The card name** is public:
- **Public room:** its real name, so it can be found.
- **Request or private room:** a neutral name chosen as for derived identities (`DERIVED_CARD_NAMES` in `@buckitup/pq-client`). The real name stays in the sealed settings.

---

## Joining, by type

| Type | How one joins |
|---|---|
| **Private** | Only by invitation from an owner or a moderator, who vouches and wraps the keys of all epochs. Requests are refused |
| **Request** | The person publishes a `join` request. An owner or a moderator approves it by hand: vouch and wrap |
| **Public** | As request, but an owner's or a moderator's client approves automatically when it sees the request, unless the user is blocked. Admission waits until one of them is online |

Someone who left carries the same tombstone as someone blocked, so a public room does not readmit them automatically: an owner or a moderator approves their new request by hand.

The link to a room (QR or text) carries `room_hash`. A directory of public rooms is a later phase.

Legacy public rooms let any member approve. Here only owners and moderators admit, so every member has someone above them who answers for them and can block them.

---

## What the server sees

**Sees:**
- every room's members and moderators, who approved and who blocked whom (the vouches), and its size;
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
| **1. Private rooms** | Room identity derived from its creator; acting as the room from the owner's session; invitation, blocking, removal, leave; epochs, with `room_epochs` and `issuer_hash` in `room_keys` from the start; messages, edits, deletions, reactions; settings |
| **2. Request and public rooms** | `room_requests`, manual and automatic approval, room links |
| **3. Read state** | Checkpoints in rooms; "read up to here" per member |
| **4. Moderators and directory** | `rooms.<room_hash>.moderate`: moderators approve and block users, hand out the keys of all epochs and recheck their vouch children on a new epoch. Until then an admin does all of this. A directory of public rooms |

**Depends on:**
- the per-identity signer, PoP and outbox of notes to self ([pq_notes_to_self.proposed.md](pq_notes_to_self.proposed.md), phase 1);
- the room derivation in `@buckitup/pq-client`, with golden vectors;
- for rooms of a persona or an added account, the activation of [pq_subaccounts.proposed.md](pq_subaccounts.proposed.md) phase 1.

---

## Open questions

An alternative for epochs and membership, keys in dialogs and vouches per epoch, is walked through in [pq_rooms_epochs.proposed.md](pq_rooms_epochs.proposed.md).

1. Rotate the epoch key on a schedule as well, for example monthly, or only when someone is blocked, removed or leaves?
2. A member who leaves: should their own messages stay, as in dialogs, or offer to retract them?
3. Hard cap on members: enforce on the server (count of room vouches), or leave it to the client?
4. Two admin devices may start the same epoch number with different keys. Proposed: the first `room_epochs` row a server has stays, and an admin's client that sees two different rows starts the next epoch, without anyone either of them excluded.
5. A message written in an old epoch after a member was removed is readable by that member. Proposed: clients write only in the latest epoch they know of, and re-encrypt queued messages when it changes. Should the server also refuse older epochs?
6. Edits of and reactions to a message from an earlier epoch: under the current epoch, or the message's own? Proposed: the current one, since every member has all the keys and removed members should not read new edits.
7. May a moderator appoint moderators? Here only an admin does. If moderators may, the `moderate` depth grows and everyone further up the chain can block too.
