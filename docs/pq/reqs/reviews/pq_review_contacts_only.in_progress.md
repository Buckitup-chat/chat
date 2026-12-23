# PQ Contact Reviews

The `to_contacts` tier ([Phase 5](pq_reviews.in_progress.md#phase-5--to_contacts-visibility-tier)): a
review the author's contacts read and nobody else, the origin included. It never enters public
moderation and can never be published.

Status: server side done; clients (the `reviews` module of `pq-client`) to follow.

## Why a separate table

Moderation is the origin's setting (`moderation_mode`), not the review's, and none of its modes keeps
a review among contacts: under `none` and `post` a `review_list` row needs the review's key published
first, under `pre` the origin reads the review before deciding (the
[proof matrix](pq_review_contacts.done.md#moderation-proof-requirements-by-mode)).

A flag on `review` would have to be checked in every publication path, and would add a field to rows
that are already signed. A contact review is therefore its own row, `contact_review`. The tables that
publish or moderate a review refer to `review` only, so they cannot refer to a contact review.

## Data model

```
contact_review                       contact_review_list
├── review_hash        crv_ (PK)     ├── user_hash          the author (PK part 1)
├── origin_hash                      ├── review_hash   crv_ (PK part 2)
├── author_hash                      ├── origin_hash        mirrors the review's origin
├── content_b64                      ├── password_b64       review key under review_list_password
├── deleted_flag                     ├── deleted_flag
├── parent_sign_hash   crvs_         ├── owner_timestamp
├── owner_timestamp                  ├── sign_b64
├── sign_b64                         └── sign_hash     crvls_
└── sign_hash          crvs_
```

`contact_review_versions` archives replaced versions, as `review_versions` does
([Versioning](pq_review_versioning.done.md)).

Every field except `sign_b64` and `sign_hash` is signed
([02 § Canonical serialization](../../invariants/02_integrity.md#canonical-serialization)).

**The `crv_` prefix is part of the security model.** A signature payload names neither its table nor
its fields, and `contact_review` has the columns of `review`. With a shared `rv_` prefix, anyone could
submit a signed contact review as a public `review`. `review_hash` is signed, so with separate prefixes
the signature of one never verifies for the other.

## What the server enforces

| Row | Rule |
|-----|------|
| `contact_review` | Signed by `author_hash`; the origin exists; passes the origin gate. `author_hash` and `origin_hash` never change: an insert of a known `review_hash` with other ones is refused (`cannot change`) and not archived. |
| `contact_review` update | Newer than the stored version and, over HTTP, on top of it (`parent_sign_hash`). No moderation, so no edit lock. |
| `contact_review_list` | Signed by `user_hash`; the contact review exists, and the row has its author and origin. No moderation proofs, whatever the origin's mode. |
| `review_password_candidate`, `review_public_passwords`, `review_post_right`, `review_revoke_right`, `review_list` | A `crv_` hash is not a valid `review_hash`. |

A contact review is not pending moderation, so it does not block origin updates.

In peer sync a `contact_review` waits for its origin, and a `contact_review_list` row for its review.

### Admission

As for any review: the same origin gate (`review_access`, write tokens). A write token is spent on
one review of either kind, so `review_write_tokens.review_hash` holds an `rv_` or a `crv_` hash
(`Chat.Data.Types.AnyReviewHash`).

On a server with the write gate on, the author needs device vouches for `contact_review` and
`contact_review_list`. A review bot passes them on to its guests if its owner gave them to it. A bot
vouched before these shapes existed still binds guests, but they cannot write contact reviews until the
owner vouches the bot for the two shapes.

## Reading

As in the [contacts channel](pq_review_contacts.done.md#contacts): the review's key goes into the
author's `contact_review_list` row, encrypted with the author's `review_list_password`, and that
password goes to each contact as a `review_list_key` dialog message. The password is the same one as
for `review_list`, so a contact who has it reads both lists.

A reader syncs `contact_review_list where user_hash = $1` and `contact_review where origin_hash = $1`,
next to the same two shapes for `review`.

### Rotating the list key

The server keeps no contact list, so rotation is the author's client: make a new
`review_list_password`, update every own `review_list` and `contact_review_list` row with the review
keys re-encrypted under it (the rows take updates), put it into User Storage and send it to the
remaining contacts. A removed contact keeps what it has already read.

## Rollout

Nothing changes in the `review` shape, so it keeps syncing between old and new nodes.

- An old node has no `contact_review*` tables. It does not ask for them, and it serves none to an
  upgraded peer.
- An old node refuses a `review_write_tokens` row spent on a contact review: `crv_` is not a hash it
  knows. There the token stays unspent and could admit another review. Upgrade the nodes that serve the
  same origin together, and resync `review_write_tokens` on a node that was behind.

## Content

A client may append its own elements to the [content array](pq_review_moderation.done.md#content-model),
for example a reference to the place it reviewed; decoders read the first three and ignore the rest.

## Source

- Schemas: [`ContactReview`](../../../../lib/chat/data/schemas/contact_review.ex), [`ContactReviewVersion`](../../../../lib/chat/data/schemas/contact_review_version.ex), [`ContactReviewList`](../../../../lib/chat/data/schemas/contact_review_list.ex)
- Validation: [`ContactReview.Validation`](../../../../lib/chat/data/contact_review/validation.ex), [`ContactReviewList.Validation`](../../../../lib/chat/data/contact_review_list/validation.ex)
- Shapes: [`Shapes.ContactReview`](../../../../lib/chat/data/shapes/contact_review.ex), [`Shapes.ContactReviewList`](../../../../lib/chat/data/shapes/contact_review_list.ex)
- Migration: [`20261223100000`](../../../../priv/repo/migrations/20261223100000_create_contact_review.exs)
- Tests: [`contact_review_test.exs`](../../../../test/chat/data/contact_review_test.exs), [`contact_review_list_test.exs`](../../../../test/chat/data/contact_review_list_test.exs), [`contact_review_publication_test.exs`](../../../../test/chat/data/contact_review_publication_test.exs), [`electric_controller_contact_review_test.exs`](../../../../test/chat_web/controllers/electric_controller_contact_review_test.exs)
