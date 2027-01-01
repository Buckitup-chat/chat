# PQ Rooms: epochs as membership

A walkthrough of one idea for [pq_rooms.proposed.md](pq_rooms.proposed.md),
tried against the room's use cases before it replaces the epoch and membership
sections there:

- **Keys in dialogs.** An epoch key reaches a member as a message in a
  [dialog](pq_dialogs.done.md): from the room identity, or from the moderator
  who approved them. No `room_keys` table.
- **Vouches on the epoch.** Membership is a vouch for one epoch, not for the
  room. Each new epoch is vouched for afresh; whoever is not vouched for is out.
- **Several active epochs.** An epoch is active while it is open and vouched
  for. Several can be active at once.
- **The epoch in plain text** in every room row.

Status: proposed. Owner's guidance of 2026-12-18 is built in: active epochs are
the ones vouched for; an admin finds the members from the vouch trees, and a
moderator sends keys to those they approved in case the admin missed some;
the size of PQ rows is not a concern; ingest checks the epoch vouch, sync does
not.

Decided 2026-12-18:
- an admin can lift a moderator's block within the same epoch (UC 20);
- ingest does not check whether a moderator's block is for someone under them;
  only the client keeps to that;
- the vouches of closed epochs are kept, as the record of who was a member of
  each epoch;
- tombstones reach forward through `follows`; a block is lifted only in the
  epoch where it was made;
- nothing relies on comparing the clocks of two different users.

---

## The model

### Epochs

`room_epochs`, signed by the room identity, so only an admin makes or closes
one:

| Field | Meaning |
|---|---|
| `room_hash`, `epoch_id` | Key. `epoch_id` is 16 random bytes, hex. Not a counter: two admins apart cannot agree on the next number |
| `key_check` | `HKDF-SHA3-256(epoch_key, salt = "buckitup/room-epoch/v1", info = room_hash ‖ epoch_id)`. Tells a member that a key they received is this epoch's |
| `follows` | The epochs it replaces and closes. Empty for the room's first epoch |
| `owner_timestamp` | A version, not a time (see [No clocks between users](#no-clocks-between-users)) |
| `deleted_flag` | `true` closes the epoch: no new rows in it. Its rows stay readable |

### Membership

Two scopes per epoch in the vouch forest:

| Scope | Issued by | Grants |
|---|---|---|
| `rooms.<room_hash>.epochs.<epoch_id>.moderate` | The room identity | Approving and blocking in this epoch, handing out keys |
| `rooms.<room_hash>.epochs.<epoch_id>.write` | The room identity, or a moderator of this epoch | Writing in this epoch |
| `rooms.<room_hash>.epochs.<epoch_id>.unblock` | The room identity | Moderators' blocks of the subject in this epoch do not count (UC 20) |

- **A member of epoch E** holds a live `write` vouch for E, from the room or
  from someone with a live `moderate` vouch for E.
- **Active for a member** are the epochs that are open and that they are a
  member of. Several are normal: during a rotation, and when two admins made
  an epoch each.
- **No wildcard** in the `epoch_id` segment: `rooms.<room_hash>.epochs.*.write`
  would be a vouch for every epoch to come. Ingest refuses it.
- **The vouch tree.** A moderator vouches, in every epoch, for the people they
  approved. Who is under whom therefore stays visible from epoch to epoch,
  even when the room also vouches for the same people.
- **A block** is a `write` tombstone for E, by the room or by a moderator of E.
  It blocks the subject in E whatever other vouches they hold there. The one
  exception is a live `unblock` vouch from the room for that subject in E,
  which cancels moderators' blocks, never the room's own (UC 20). Clients
  offer a moderator blocking only for those under them; ingest does not check
  this.
- **A block reaches forward.** Someone blocked in E is also out of every epoch
  that follows E, directly or through others. A block is lifted only in the
  epoch where it was made, even after that epoch has closed; a vouch in a
  later epoch never lifts it. An epoch made without knowing of a block
  therefore cannot let the blocked person back in, however its vouches are
  dated (UC 13).
- **Nobody is excluded by omission alone.** Leaving someone out of the next
  epoch ends their membership only together with a tombstone, in every
  active epoch:
  - a member leaves the room: a `write` tombstone (a block);
  - a moderator leaves the room: tombstones on both `moderate` and `write`;
  - a moderator stays only as a member: a `moderate` tombstone (UC 11). Another admin's epoch,
  made in parallel, could otherwise carry them back in.

### No clocks between users

Rows from two different users are never ordered by their `owner_timestamp`:
each user's clock is their own. Where rows by different users meet, the order
comes from the rows themselves:
- **Rows signed as the room** may come from different admins, so their
  `owner_timestamp` is a version: one more than the version of the row they
  replace, never a clock reading. A row made without seeing another has the
  same version; then the tombstone wins, and between two live rows the lower
  `sign_hash`.
- **Blocks against vouches** from other issuers are settled by the rules above,
  not by which is newer.
- **Several active epochs** are ordered by `follows`, not by when they were
  made (UC 5).

A user's own rows, such as a moderator's vouch replacing their own tombstone,
follow the user's own order.

### Keys

A dialog message of a new content type, from the room identity or a moderator
to the member:

```
room_epoch_keys { room_hash, keys: [ { epoch_id, epoch_key } … ] }
```

- One message can carry many keys. A new member gets every epoch's key at once.
- The member accepts a key only if it matches the epoch's `key_check`. A wrong
  key from one sender does not stand in the way of the right one.
- The same key may arrive from the room and from a moderator. That is expected.

### Rows in the room

`room_messages`, `room_messages_versions` and `room_message_reactions` each
carry `epoch_id` **in plain text**:

- ingest checks the author against that epoch;
- the reader knows which key to use;
- an edit or a reaction has its own `epoch_id`, which need not be the
  original message's.

The server learns nothing new from it: it sees the epochs and the vouches
anyway.

**Ingest**, when a client writes to its server, accepts a row only if its epoch
is open and its author is a member of it and not blocked there.

**Sync** between servers does not repeat that check. A row accepted once
travels with its signature, and every server takes it. Servers therefore do
not need the vouches of old epochs to take the history, and they do not end up
with different sets of rows.

---

## Use cases

### UC 1. Creating a room

1. The owner derives the room identity and publishes its card.
2. As the room, they publish `room_epochs` E1.
3. As the room, they vouch for their own identity: `moderate` and `write` for E1.
4. They start the dialog room → owner and send `room_epoch_keys` with E1.

### UC 2. An admin invites someone

1. As the room: a `write` vouch for every active epoch.
2. Dialog room → invitee, then one `room_epoch_keys` message with the keys of
   **all** epochs, closed ones included.

### UC 3. A moderator approves someone

As UC 2, from the moderator's own identity and in their own dialog with the
user. The moderator holds every key, having received them the same way.

If the moderator does not yet know of a newer epoch, the user is vouched for in
the older one only. UC 9 brings them into the new one.

### UC 4. A public room approves automatically

The client of an admin or a moderator does UC 2 or UC 3 when it sees a `join`
request, unless the requester is blocked in an active epoch or left (UC 12).

### UC 5. Writing a message

1. The client picks among the epochs active for it:
   - not one in which someone it knows to be blocked, there or in an epoch
     it follows, still holds a vouch;
   - then one that follows another of them;
   - then, among parallel epochs, the lowest `epoch_id`, so that writers who
     see the same epochs pick the same one.
2. It derives `sender_room_key` from that epoch's key and writes the row with
   `epoch_id`.
3. A queued row whose epoch has closed is re-encrypted in an active epoch
   before it is sent. Ingest would refuse it otherwise.

### UC 6. Reading

A member reads every epoch they hold a key for. New members get every key, so
they read the whole history. A row in an epoch they have no key for is shown as
one they cannot read.

### UC 7. Blocking during an epoch

- **A moderator** tombstones the `write` vouch they issued for E.
- **An admin** tombstones as the room: `write` for E, subject X. No earlier
  vouch from the room is needed.

From then on ingest refuses X's rows in E. X still holds E's key and reads
until the next epoch.

### UC 8. Starting a new epoch

**When.** An admin's client starts one when, in an active epoch:
- someone was blocked, or
- someone left (UC 12),

or when there are several active epochs (UC 13). It checks this on every change
and whenever it comes online, waits about 30 s to gather several blocks, and
asks no one.

**Who stays.** The admin finds the members from the vouch trees of all active
epochs: everyone with a live `write` vouch in one of them who is blocked
neither in them nor in an epoch they follow. Moderators who stay are those
with a live `moderate` vouch in one of them and no `moderate` tombstone in
them or in an epoch they follow.

**How:**
1. Publish `room_epochs` E′, with `follows` = the active epochs.
2. Vouch as the room: `moderate` and `write` for E′ for the moderators who stay,
   `write` for E′ for every other member who stays, those under a moderator
   included.
3. Send the key of E′ to each of them, in the room's dialog with each.
4. Reseal the settings for E′.
5. Close the old epochs: republish their `room_epochs` rows with
   `deleted_flag = true`.

Closing comes last, so that no one who stays is left without an epoch to write
in.

### UC 9. A moderator rechecks those they approved

The admin may have missed some approvals: a vouch that had not reached it when
it made E′. So when a moderator's client sees E′ and holds its key, for each
person it approved who is not blocked in an active epoch:
1. it vouches `write` for E′;
2. it sends them the key of E′.

The second vouch and the second key do no harm. They keep the person under the
moderator in E′, so the moderator can still block them there.

**Without the key it does nothing.** A moderator who was not carried into E′
gets no key, and no `moderate` vouch for E′.

### UC 10. A moderator is offline during a rotation

Those under them were found in the vouch tree and vouched for by the room, so
they read and write in E′ at once. When the moderator comes back, UC 9 adds
the moderator's own vouches.

Until then the moderator cannot block them in E′; an admin can.

### UC 11. Withdrawing a moderator

As UC 21: the admin tombstones, as the room, their `moderate` vouch in every
active epoch, and repeats as the room the moderator's blocks that should hold.
At the next epoch the admin does not vouch `moderate` for them.

Leaving them out of the next epoch is not enough: an epoch another admin makes
in parallel would carry them in as a moderator. The tombstone reaches forward
and keeps them out of the merge.

Those under them stay members through the room's vouch (UC 8).

### UC 12. Leaving

1. The member publishes a `leave` request.
2. The client of their moderator or an admin tombstones their `write` vouch in
   the active epochs.
3. The next epoch leaves them out (UC 8).

Coming back is a fresh approval (UC 2 or UC 3). Automatic approval in public
rooms skips those who left, because their tombstone looks like a block.

### UC 13. Several active epochs

**How it happens.** Admin devices A and B are on servers that are apart. A
blocks X in E1 and starts E2a. B approves Y and starts E2b. Neither closes E1
on the other's server until they meet.

**Until they meet:**
- X is out of E2a but a member of E2b: B knew nothing of the block.
- Y is a member of E2b only and cannot read E2a.
- A writer who is in both prefers E2a, because it knows of X's block. If every
  active epoch holds someone it knows to be blocked, its client warns before
  sending.

**After they meet.** Both E2a and E2b follow E1, and E1 is closed. The first
admin client to see two active epochs makes E3, following both, by UC 8:
- X is blocked in E1, which E2b follows, so X stays out, although E2b vouches
  for X;
- Y has a live vouch in E2b and is blocked nowhere, so Y comes in.

A removal wins over a membership, as a tombstone wins over a vouch.

**A re-approval made in E2b**, of someone A had blocked in E1, loses in the
merge, because B did not know of the block. It has to be repeated in E3.

**Two admins doing this at once** make two epochs again, and the next rotation
takes both. To make that rarer, an admin's client waits a random few seconds
before making an epoch, and makes none if another admin's epoch for the same
change arrived meanwhile.

**Once a client learns of a block** in an epoch that one of its active epochs
follows, it stops writing in that epoch at once, before any merge.

**What cannot be closed.** While A's and B's servers are apart, B's side knows
nothing of the block. X receives E2b's key and reads what is written in E2b
there, and a key once given cannot be taken back. The exposure lasts until the
servers meet: then writers stop using E2b, and the next rotation closes it.

### UC 14. A row arrives after its epoch closed

A member wrote in E1 while offline.
- **Sent to a server after E1 closed there:** ingest refuses it, and the
  client re-encrypts it in an active epoch (UC 5).
- **Accepted by a server while E1 was open there:** it syncs to every server,
  including those where E1 is already closed.

The same holds for a row written just before its author was blocked.

### UC 15. A member's new device

The device holds the account's secret keys. It reads the member's dialogs with
the room and with moderators, and finds every `room_epoch_keys` message there.
Nothing extra is published.

A sender must not delete these dialog messages. A member who lost their copy
can ask an admin or their moderator to send the keys again.

### UC 16. A new co-owner

Holding the room identity is what makes an admin; nothing else tells admins
apart, for now. Passing the room identity's keys to another user (pq_rooms
§ Co-owners) makes them an admin on the same level as the first:
- they sign as the room, so the vouches they issue are new branches from the
  same root of the vouch tree;
- they derive the room's side of every dialog and read every key the room has
  sent;
- the room vouches for their own identity as a member of the active epochs.

All admins share one issuer, the room. An admin's vouch or tombstone for a
person in an epoch replaces another admin's row for the same person and epoch:
the next version wins, and when two admins made the same version the
tombstone wins (see [No clocks between users](#no-clocks-between-users)).
Neither the server nor the members can tell which admin signed.

### UC 17. A server joins later and syncs the history

It takes the rows as they come (see Sync, above). It needs the vouches of the
active epochs only, to check new rows at ingest.

### UC 18. The settings

The settings are sealed per epoch, in a `$keyed` User Storage slot keyed by
`epoch_id`, so that two admins writing at once merge rather than overwrite.
A member reads the copy for the epoch they would write in (UC 5).

### UC 19. Appointing a moderator

During an epoch, an admin vouches as the room `moderate` for the active epochs,
and `write` if the person is not yet a member. They can approve and block from
then on. At the next epoch the admin finds them as a moderator in the vouch
tree (UC 8).

### UC 20. Lifting a block

Always in the epoch where the block was made, even after it closed:
- **The moderator who blocked** replaces their tombstone with a `write` vouch
  for the same epoch: their own row, in their own order.
- **An admin, for a moderator's block,** vouches `unblock` for that epoch as
  the room. It cancels every moderator's block of that person there, made
  before or after, so it needs no comparison with them.
- **An admin, for the room's own block,** replaces the room's tombstone with a
  `write` vouch, at the next version (see [No clocks between
  users](#no-clocks-between-users)). An admin who did not see the block
  produces the same version, and the tombstone wins.

If the rotation has already left the person out, the admin or moderator also
approves them in the new epoch (UC 2, UC 3). That approval alone would not
help: the block reaches forward until it is lifted where it was made.

### UC 21. Blocking a moderator during an epoch

An admin tombstones, as the room, the moderator's `moderate` vouch. If the
moderator must leave the room, it tombstones their `write` vouch too; without
that, an epoch another admin makes in parallel would carry them in as a
member.
- Those the moderator vouched for in this epoch only lose their chain at once:
  their vouch was from someone who is no longer a moderator here.
- So that they keep writing, the admin's client first vouches `write` as the
  room for those of them who should stay.
- The moderator's own blocks in this epoch stop counting with their
  `moderate` vouch. The admin's client repeats, as the room, the blocks that
  should hold.
- The next epoch follows UC 11.

### UC 22. A request room, and refusing a request

In a request room, an owner or a moderator approves a `join` request by hand
(UC 2 or UC 3). Refusing publishes nothing: the request stays, unanswered.
A private room refuses `join` requests at ingest.

### UC 23. Changing the settings

An admin rewrites the sealed copy for each active epoch (UC 18). Members see the
change with the next sync; no epoch starts.

### UC 24. No admin online for a long time

Approvals, blocks and key deliveries for the active epochs go on through the
moderators. No new epoch starts, so a blocked person keeps reading new rows
until an admin comes online. The clients of members can show that a block is
waiting for a rotation, since they see the same vouches.

### UC 25. An owner restores from the seed

The owner derives their identity, then the room identity from the `rooms` slot
or the recovery scan (pq_rooms § The room is a derived identity). With the
room's keys they derive the room's side of every dialog, and with their own
they read the keys the room sent them. Nothing is republished.

### UC 26. A server in `guarded` or `trust` mode

A member also needs a write chain to the server's owner (pq_access_gating). A
person approved into the room but not into the server cannot write to that
server, though they can on another that lets them in. Approving into a room
does not admit to a server.

### UC 27. Closing the room

An admin closes every active epoch and starts none. No one can write; members
keep reading what they hold the keys for.

---

## Findings

1. **Removal always needs a tombstone**, not only being left out of the next
   epoch. The tombstone keeps the removed member out of the old epoch until it
   closes, and it is what UC 13 counts when two admins' epochs meet.
2. **Closing an epoch is a mark on the epoch**, not a tombstone on every vouch
   in it. Tombstones on vouches would look like blocks to another admin's
   client (UC 13).
3. **Several active epochs need `follows`.** Without it, closing E1 would
   drop the block made there, and an epoch made apart from it would let the
   blocked person back in (UC 13). With it, random `epoch_id`s, the vouch
   trees and "a block reaches forward" are enough to merge.
4. **A moderator offline during a rotation does not hold anyone up.** The room
   vouches for everyone in the tree, and the moderator adds their own vouch
   when back (UC 9, UC 10).
5. **The epoch in plain text** is needed and reveals nothing new. Edits and
   reactions need their own `epoch_id`.
6. **Ingest-only checks keep servers consistent.** A row is judged once, by the
   server it was written to (UC 14).
7. **Admins are one issuer.** Their rows for the same person and epoch replace
   each other by version, and no one can tell which admin signed (UC 16).
8. **No clock decides between two users.** Room rows carry versions; blocks,
   unblocks and epochs are ordered by rules and by `follows`.
9. **A block is lifted only where it was made.** A vouch in a later epoch never
   lifts it, so a vouch carried over by an admin who did not know of the block
   cannot slip the person back in (UC 13).
10. **Exclusion always leaves a tombstone** on each right taken away: `write`
    for a member who leaves, `moderate` and `write` for a moderator who
    leaves, `moderate` alone for one who stays as a member (UC 11, UC 21).

## Open questions

1. Withdrawing an admin: the room identity's keys cannot be taken back, so for
   now it means a new room (pq_rooms § Co-owners). Admins as vouches,
   `rooms.<room_hash>.admin`, would make it one tombstone, and would show which
   admin signed what. To explore later; noted in [IDEAS.md](../../IDEAS.md).
2. Leaving a private room: pq_rooms refuses `room_requests` there, yet leaving
   is a `leave` request. Allow `leave` in every room type?
3. Refusing a request publishes nothing (UC 22). Should the requester be told,
   and should a refusal stop automatic approval later?
