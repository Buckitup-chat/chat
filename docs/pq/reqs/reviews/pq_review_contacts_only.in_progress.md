# PQ Review Contacts-Only Tier

The `to_contacts` tier ([Phase 5](pq_reviews.in_progress.md#phase-5--to_contacts-visibility-tier)): a
review the author's contacts read and nobody else, the origin included. It never enters public
moderation and can never be published.

Status: server side done; clients (the `reviews` module of `pq-client`) to follow.

## Why a tier, not a moderation mode

Moderation is the origin's setting (`moderation_mode`), not the review's, and none of its modes keeps
a review among contacts: under `none` and `post` a `review_list` row needs the review's key published
first, under `pre` the origin reads the review before deciding (the
[proof matrix](pq_review_contacts.done.md#moderation-proof-requirements-by-mode)). So the author marks
the review itself.

## The marker

`review.contacts_only_flag` — boolean, `false` by default.

- **Set at insert, never changed.** It is not among the update fields. A newer insert of a known
  `review_hash` with a different flag is rejected (`cannot change`): versioning replaces only the
  mutable fields, so the stored row would keep the old flag under a signature over the new one.
- **Signed only when set**, as any boolean added to a signed table
  ([02 § Canonical serialization](../../invariants/02_integrity.md#canonical-serialization)).
- **Archived versions carry it** (`review_versions.contacts_only_flag`), since each version's
  signature covers it.

## What the server enforces

| Row | Contacts-only review |
|-----|----------------------|
| `review_list` | `review_password_sign_hash`, `post_right_sign_hash`, `revoke_right_sign_hash` must all be null, whatever the origin's mode (an error on the field present). Author and origin binding as for any row. |
| `review_password_candidate` | rejected: nothing enters promotion; promotion itself refuses such a review too |
| `review_public_passwords` | rejected from peers and from the origin |
| `review_post_right`, `review_revoke_right` | rejected |

These rejections are an error on `review_hash`: `review is for contacts only`.

Such a review is not pending moderation: it does not block origin updates
(`Origin.Validation.has_pending_reviews?/1`) and the moderation sandbox does not queue it.
The flag is also part of the review upsert's conflict condition, so two concurrent inserts of one
`review_hash` with different flags cannot leave a row whose signature covers the other flag.

Admission is unchanged: a contacts-only review passes the same origin gate (`review_access`, write
tokens) as any other review.

## Reading

As in the [contacts channel](pq_review_contacts.done.md#contacts): the review's key goes into the
author's `review_list` row, encrypted with the author's `review_list_password`, and that password goes
to each contact as a `review_list_key` dialog message. A reader cross-referencing
`review_public_passwords` sees no row for such a review; the flag on the review tells "contacts only"
from "hidden by moderation".

### Rotating the list key

The server keeps no contact list, so rotation is the author's client: make a new
`review_list_password`, update every own `review_list` row with the review keys re-encrypted under it
(the rows take updates), put it into User Storage and send it to the remaining contacts. A removed
contact keeps what it has already read.

## Content

A client may append its own elements to the [content array](pq_review_moderation.done.md#content-model),
for example a reference to the place it reviewed; decoders read the first three and ignore the rest.

## Source

- [`Chat.Data.Schemas.Review`](../../../../lib/chat/data/schemas/review.ex) — the field and its signature rule
- [`Chat.Data.Review.Validation`](../../../../lib/chat/data/review/validation.ex) — the flag cannot change
- [`Chat.Data.ReviewList.Validation`](../../../../lib/chat/data/review_list/validation.ex) — no proofs
- [`ReviewPasswordCandidate.Validation`](../../../../lib/chat/data/review_password_candidate/validation.ex), [`ReviewPublicPassword.Validation`](../../../../lib/chat/data/review_public_password/validation.ex), [`ReviewRight.Validation`](../../../../lib/chat/data/review_right/validation.ex) — never published
- Tests: [`review_contacts_only_test.exs`](../../../../test/chat/data/review_contacts_only_test.exs), [`electric_controller_review_contacts_only_test.exs`](../../../../test/chat_web/controllers/electric_controller_review_contacts_only_test.exs)
