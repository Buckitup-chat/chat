# Change Log

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](http://keepachangelog.com/)
and this project adheres to [Semantic Versioning](http://semver.org/).

## [Unreleased]

Here we write upgrading notes for brands. It's a team effort to make them as
straightforward as possible.

## 2026-12-07_ba5a2d3\_\_\_2026-12-06_cc50fabc\_\_\_2026-12-04_4bbf04f

### Added

- Encrypted firmware releases: `Chat.Firmware.Keys` (runtime keys from `BUCKITUP_FW_KEYS`, validated at boot) and `Chat.Firmware.Crypt` (chunked AES-GCM `.fw.enc` format)
- Admin panel: upload and accept encrypted `.fw.enc` releases; download decrypted firmware with a fail-closed tmp space check and crash-safe cleanup
- `EnigmaPq.aes_gcm_encrypt/decrypt` take AAD
- TURN: allocation limits per credential, per client IP and globally
- Review write tokens keyed by `nonce_hash` with the nonce stored bot-encrypted; review ingest gates on the exact bind vouch; `POST /r/api/token/bind` rate-limited per IP and user_hash
- Sandboxes: own token links shown via the bot and decrypted client-side
- CI: PR pipeline rebuilt on the current stack (lint, tests, per-directory coverage gates), ubuntu-26.04 runners for OpenSSL 3.5, docs-only PRs skip lint and tests
- CODEOWNERS: owner review required on all files
- Documentation: external client guide, partner venue messaging and partner server (proposed), recovery services (node loader, encrypted deposit, owner endorsement, node reachability), firmware encryption spec (done)
- [platform] Encrypted firmware: keys from `BUCKITUP_FW_KEYS` in target config, key/encrypt/decrypt mix tasks, release artifacts and SD card zip encrypted when keys are set
- [platform] Encrypted firmware is decrypted to tmpfs before `fwup`, with space check, write-error handling and crash-safe cleanup; `.enc` MIME type registered for upload
- [frontend] Notes to self: notes UI, sending, revisions, whole-note deletion, access modes, recovered notes, store and sync; note dialogs restricted and attachments limited to supported kinds
- [frontend] Device link: type the middle digits of the code on the sending device

### Changed

- Every file over 300 lines fails `too_long` (baseline removed); oversized LiveView, sandbox, core and test modules split
- Tests: flaky full-suite tests fixed by root cause, deterministic Rewire module names, `MIX_TEST_PARTITION` prefixes test databases, much wider coverage
- Single `dialog_hash` pair implementation, asserted against conformance vectors
- Token bind serialized in the bot Worker instead of `:global`
- [platform] Cap slot WAL retention with `max_slot_wal_keep_size=4GB`
- [platform] Frontend build in the Makefile
- [frontend] Migrated to the standalone `@buckitup/pq-client` SDK (1.4.0), including SDK file uploads with cancellation and SDK contact access controls
- [frontend] Notes UI and messaging aligned with chats and contacts
- [frontend] Removed the "Local app connect" button from the sign-in screen

### Fixed

- Security: only dialog participants can write into a dialog
- Security: write gate on file chunk PUT; `file_id` bound to its uploader, chunk overwrite refused
- Security: TURN rate limit counted only after PoP passes
- Security: `review_password_candidate` refused on `/shapes`
- Sandbox identity import verifies the secret key matches `sign_pkey` and the crypt and contact key pairs
- `TokenBinder` refuses bound copies and rebinding; `review_write_token` update keeps `user_hash`/`review_hash` set-once
- Vouch tokens: an older row from a peer no longer overwrites a newer one; on an equal `owner_timestamp` the revocation wins
- `EnigmaPq` AES-GCM returns `:error` on malformed blobs; `unwrap_nonce` hardened against truncated input
- `PhoenixSyncPatch` reports transport failures instead of crashing
- `WriteQueue` passes value-less keys to `ChangeTracker` as a list
- `UsbDriveDumpRoom` ignores progress updates when not dumping
- Key ring export page assigns `monotonic_offset`; feed legal notice gets an id inside the stream container
- [platform] PQ reset refuses symlinks and touches `pg/` only when `PG_VERSION` is present
- [frontend] Recover from chunk PUT 409 and 403 refusals
- [frontend] Uploads: keep a composed message until stored, send a batch only as its own account, refresh records while chunks land, read a re-picked file once, expire every account's unfinished uploads
- [frontend] Wipe all: no database recreated during wipe, other tabs end their sessions, service worker forgets playing videos, databases removed by name where they cannot be listed
- [frontend] Keep on this device follow-ups: a kept copy that does not open is refused as unverified
- [frontend] Outbox: owner hold for derived cards ends only on an answer and is never stacked
- [frontend] Verify dialog keys before granting gallery access; contact avatar loading and sync

## 2026-11-14_fcab3a7\_\_\_2026-11-17_e919793c\_\_\_2026-11-13_b44f63e

### Changed

- Rebuild with the updated changelog; no functional changes

## 2026-11-14_fcab3a7\_\_\_2026-11-16_265505a0\_\_\_2026-11-13_b44f63e

### Added

- Storage units: `Unit` + `Role` model, `Units` registry with `UnitAnnouncer`, `Unit.root/1` for a device's mount target before its role is known
- Storage: `Chat.Storage.Default` — single atomic default unit, switched via `Default.switch_to/1`
- Storage: `Link` core (CubDB + PG rows + chunk blobs between units) with `Links` status registry and `PlanRunner`
- TURN relay: config with per-boot secret, credential endpoint (`POST /electric/v1/turn_credentials`) with per-IP rate limiting, relay listeners, peer blacklist/whitelist policy, device relay with LAN whitelist, expiry enforcement
- Review: gated integration tests for review tokens via sandboxes
- Tests: two-database PG test infra (`PgPairCase`), storage literal-grep invariant
- Documentation: storage units spec (done, with as-built notes), TURN relay spec (done)
- [platform] Role-based PQ layout with one-time PQ reset (legacy PQ generation is relocated, not dropped)
- [platform] Host emulation of per-drive PG so drive scenario tests run
- [frontend] Keep on this device: offline kept files with pinned chunks, sealed per-account index, on-device storage management; chat opens a kept file from the device before downloading
- [frontend] Account storage status: whether the browser may clear data, probe table, short status in the Account menu
- [frontend] Account recovery and vault locking with passkey PRF
- [frontend] Notes to self: derived identities in pq-client, outbox sends writes of derived identities proven by their own keys
- [frontend] 2026-10 design: design tokens and icon set, section rail and phone tabs, Identity, Backup Center, Notifications, Checkpoints, Install app and in-person handshake screens
- [frontend] Resume an interrupted upload after a reload
- [frontend] Reuse files when sending them to different chats
- [frontend] Chat: editing a long message

### Changed

- Storage: CubDB file paths and the chunk pipeline (`ChunkStore`) derive from `%Unit{}`; `internal_pg` config dropped
- Storage: link PG follow and slot release moved into `LogicalReplicator`; admin status reads `Default` + `Links`
- TURN config is a plain module instead of a GenServer; `verify_user/3` extracted from `ReadGate.open_session/4`
- CIDR and subnet matching rewritten on the `ip` library
- Credo config refreshed
- [platform] `BatchSync` and `LogicalReplicator` moved from platform to chat
- [platform] Main attach/eject and backup rewritten as link plans (fixes #795)
- [platform] Drive role resolved before starting engines; storage literals only via `Unit` / `Role` / `Link`
- [platform] Configure `Chat.Storage` roots instead of `:cub_db_file`; pass storage units to the chunk pipeline
- [platform] Drop `max_slot_wal_keep_size` from minimal PG settings
- [platform] Remove unused OpenSpec and LFS config
- [frontend] Wipe all: delete on the next load, and say when another tab holds the data; Accounts and wipe dialog lead to Backup Center
- [frontend] Platform system font instead of Inter

### Fixed

- Review write token and origin bot updates: validate against the stored row's bot/origin since `original` carries only the primary key
- Link plans: steps run in tasks, hashless `missing_chunks` filled, bootstrap nudges chunk pipelines after queueing blobs; `PlanRunner` ignores stray messages
- [platform] Drop stale link slots on repo start; Default gets internal `system_id`
- [platform] Stale platform tests (Sync, drive names, logger level); wipe test admin CubDB before boot
- [frontend] Preserve quotes and attachments when editing messages
- [frontend] Stop storing file keys in plaintext and sweep the ones left behind
- [frontend] Feed order: break same-millisecond ties by message id; checkpoint scan uses a feed-order watermark
- [frontend] Startup: repair a vault database that lacks its store
- [frontend] Handshake: offer virtual networks last, use qr-scanner's decoder away from Android
- [frontend] Checkpoints: a dialog that did not load is not a changed one
- [frontend] Clipboard: report a refused write instead of throwing; refused localStorage write is not a private window
- [frontend] Derived note cards wait for the device to have an owner and keep a checked copy of their signer

## 2026-10-31_5bb3238\_\_\_2026-10-31_957ea34f\_\_\_2026-10-30_8bf16bd

### Added

- Review auth tokens: encrypted bot storage, identity-based encrypt/decrypt, worker verification, rate-limited creation endpoint, and sandbox UI
- Review sandbox: token bind flow; write token create and list in origin sandbox
- Review: gated reviews integration test
- Backup: display free space in admin while regular backup runs
- Documentation: subaccounts scope (venues, delegation, identities), account recovery via passkey (WebAuthn PRF), notes-to-self as derived subaccounts, node playback spec, avatars as dialog content, guardian meta seed, recovery services wire forms, review auth token spec
- [frontend] `@buckitup/pq-client` package: protocol layer extracted as standalone Node-loadable library — transport (challenges, key proofs, writes, read sessions, shape reads), dialog primitives (hash, message keys, wrapping, content, reactions, receipts), and AES-256-GCM encryption

### Changed

- Origin sandbox slimmed to owner-only; origin management moved to moderation sandbox
- Review MVP spec: switch to go_server, refine QR flow

### Fixed

- Settings form: prevent collapse on keystroke, fix update mutation for existing settings
- Gate Electric peer sync on owner presence in start_source
- [platform] Remove redundant init_electric_peers from PhoenixSyncInit

## 2026-10-17_8bfa4f6\_\_\_2026-10-24_6ef8569e\_\_\_2026-10-23_b7ebd02

### Added

- Review gating: origin settings, origin bots — schemas, Electric shapes, ingest validation, and API spec
- Review bot worker with identity management, admin page controls, and garbage collection
- Review write tokens: migration, schema, validation, and Electric shape
- Review write token endpoints: creation, identity binding, and nonce-based state redirect
- Electric shape readers for origin_bots, origin_settings, and review_write_tokens
- Documentation: TURN relay specification and review screen MVP proposal
- [frontend] Recovery Phase 7: community backup — guardian invitations (7.1), backup setup and resumable runs (7.2), shared keeping with alerts (7.3), owner roster with change/revoke/spares and reshare (7.4), and full restore flow (7.5)
- [frontend] Recovery: node client on node protocol v3
- [frontend] Optical handshake v2 (PQ2) ships; PQ1 removed
- [frontend] TURN relay credentials client
- [frontend] Avatars: profile-photo galleries between contacts with inline_image envelopes
- [frontend] Composer: drag-and-drop files into a dialog, paste screenshots
- [frontend] File integrity: verify manifests and chunks on the read path
- [frontend] Device claim on sign-in for ownerless devices
- [frontend] Contact vouches issued and revoked after QR confirmation

### Changed

- Gate network peer sync on unactivated device
- Remove admin capture on network sync
- [frontend] Drop buckitup-sdk, account activation, and the old registry client
- [frontend] Shared gallery replaces per-dialog updates

### Fixed

- Backup: Electric shape ordering
- [platform] Backup: supervision fix (copier and boot supervisor)
- [frontend] Vault: check account binding on every sign-in path
- [frontend] Passkey selection limited to recoverable local vaults; offline message order preserved
- [frontend] Peer avatar shown after first message without contact
- [frontend] Handshake: PQ1 scanner layout, scan region, and camera fixes

## 2026-10-05_27015cb\_\_\_2026-10-10_873ad5d8\_\_\_2026-10-10_9f5060b

### Added

- Access gating: read gating on sync shapes, sandboxes and network syncbot push
- Device identity endpoint with syncbot integration
- Backup: file chunk presence module
- Documentation: recovery services, share formats, guardian invitations, review tokens spec
- [frontend] Gated reads with trust-mode read sessions
- [frontend] PQ2 optical handshake v2 sandbox: animated QR, TURN relay, post-quantum confirmation
- [frontend] Recovery Phase 2: shares, durable contact slots, wire formats, chain reads with EIP-712 signing
- [frontend] Durable write lifecycle: unified mutation delivery, account attribution, dependency-gated holds, corruption handling, user cards and storage
- [frontend] Installable app from account menu

### Changed

- Frontend controller: redirect to app route
- [platform] Backup scenario: wait until files are fully copied
- [frontend] Content: preserve fields past known layout on re-encode
- [frontend] Outbox: causal ordering, immediate resume on server response
- [frontend] Documentation: PQ2 spec, handshake v2, recovery Phase 7

### Fixed

- Drive copy source: handle unhandled backfill
- [frontend] Offline: preserve server profile across repeated offline edits
- [frontend] Verify only admitted user_storage rows on read path; partial record ranking fix

## 2026-09-26_6d6e083\_\_\_2026-09-29_e7098794\_\_\_2026-09-26_4f56e01

### Changed

- Content: preserve unknown fields on re-encode for forward compatibility

### Fixed

- File sandbox: apply length-framed encoding and fix video player streaming

## 2026-09-26_fa50540\_\_\_2026-09-26_4a6a765c\_\_\_2026-09-26_4f56e01

### Added

- Access gating: vouch tokens with resource forest, scope-widening chains and Electric shape
- Access gating: ingest gate on all post-quantum shapes (user card and vouch left open)
- Access gating: server identity and device admin capture on owner bootstrap
- Device ID: derived from server and localhost identity
- Electric sandboxes: vouch sandbox (issue, revoke) and admin sandbox vouch token check
- Electric sandboxes: verify imported user on the server
- Reviews: editing, with sandbox support
- Post-quantum dialogs: reactive reactions in sandbox
- Ingest: return the stored row on conflict
- Post-quantum: shared conformance vectors with the reference client
- [platform] Device ID: read from hardware
- [frontend] TanStack DB migration branch lands on main: PGlite removed, all tables on Electric + TanStack DB
- [frontend] Durable outbox: intents captured before signing, dependency-scoped dispatch, one sender coordinator for live-send, retry and replay, conflict reconciliation
- [frontend] Receive-side verification gate for signed dialog rows and a signed DAG with causal refs
- [frontend] Signed DAG checkpoints with diff view and alerts in the dialogs list
- [frontend] Files: attachment grid and carousel, multi-file messages, transfer queue, persistent chunk cache, progressive video with duration
- [frontend] Chat: edit history, delete as signed tombstone, quotes, per-dialog encrypted drafts, explicit read receipts
- [frontend] Offline: app shell opens without a backend; verified dialog and user data restored offline
- [frontend] Account: link a second device over an ML-KEM session
- [frontend] Backup: vault stored on the server under a wrap key, only the key is split
- [frontend] Account-level synchronization status
- [frontend] UI end-to-end test harness

### Changed

- Integrity: length-framed (u32be) signature payload, so field serialization is injective (breaking: migration truncates existing signed data)
- Versioning: validation and versioning generalized into a shared module for dialogs, reviews and users
- Post-quantum content: video envelope field order (duration before transport refs), quote and checkpoint content types
- Sync routes: legacy Phoenix.Sync dialog/user/file routes removed in favor of `/electric/v1/shapes`
- Documentation: access gating, trust metric and integrity watchdog proposals; reviews docs split
- mix.exs split, credo updated
- [platform] Code cleanup and docs update
- [frontend] Signature payload uses length encoding
- [frontend] user_storage addressed through derived slots scoped to one account

### Fixed

- CORS: expose `electric-*` and chunk response headers
- Device ID: replace `.` with `_`
- [platform] Post-quantum backup scenario: copier, stopper and drive detector fixes
- [frontend] Signature payload: base64 padding normalized and binary columns accepted in all encodings
- [frontend] Multiple tabs allowed again

## 2026-09-05_f2d6e03\_\_\_2026-09-05_de389dde\_\_\_2026-09-04_1f1eeae

### Added

- Post-quantum user: sandbox for importing users
- [platform] PostgreSQL: boot watchdog for daemon start and stuck databases
- [frontend] Dialog domain: TanStack DB migration (replacing PGlite)
- [frontend] Dialog: Electric persistence for TanStack DB stores

### Changed

- Electric sandboxes: collapsible log display and shortcodes
- Admin panel: show stuck PostgreSQL databases
- Documentation refresh: post-quantum specs, Electric sync, files, schemas
- [platform] PostgreSQL: time-box every external command and default permissions
- [frontend] Dialog: remove legacy PGlite migration code

### Fixed

- Network sync: user storage peer connector extraction and fix
- Post-quantum dialogs: reactions flow and sandbox reaction removal
- [platform] PostgreSQL: handle DbCreator task crash on EPIPE
- [frontend] Chat: disable self-like
- [frontend] Dialog: fix queued message sending and update race conditions

## 2026-08-21_89d5031\_\_\_2026-08-22_5db0a84b\_\_\_2026-08-14_6dc11df

### Added

- Reviews: owner can change origin
- Post-quantum dialogs: reactions removal
- Drive sync: pg diff chunk creation
- [platform] Backup scenario: enable post-quantum data
- [platform] Post-quantum files: USB sync fill missing chunks
- [frontend] TypeScript support with dialog crypto types and tests
- [frontend] User domain migration from PGlite to TanStack DB

### Changed

- Sync routes: deprecated legacy dialog sync LiveViews
- Dependencies updated (LiveVue, etc.)
- Documentation refresh: encryption, snapshots, versioning, integrity

### Fixed

- Drive sync: folder path corrections and trigger fixes
- [platform] Post-quantum files: USB sync trigger and drive path fixes

## 2026-08-01_07cb5aa\_\_\_2026-08-09_d4c22b66\_\_\_2026-07-30_84adba8

### Added

- Reviews: moderation sandbox with queue, entries, identity, and render modules
- Reviews: contacts password sharing with improved security
- Post-quantum files: drive-to-drive copy with per-file progress

### Changed

- Reviews: simplified rights logic, shapes, and shape lists

### Fixed

- File serving: partial content response handling for trusted and proxied files
- Reviews: error handling gaps
- [platform] Post-quantum files: USB sync drive directory fix
- [frontend] Ingest: prevent one rejected row from poisoning the whole queue

## 2026-07-16_6baa87c\_\_\_2026-07-25_8be594f4\_\_\_2026-07-21_e2a207a

### Added

- Reviews: full review lifecycle — origin creation, review creation with rights management, viewer sandbox, passwords moderation, rating decisions, and deletion
- Autodeploy pipeline
- [platform] Post-quantum files: USB drive sync

### Changed

- Removed deprecated frontend directory (`chat/frontend/`)
- Post-quantum files: whole-file sync mode
- [frontend] Removed legacy Lit Protocol and IPFS backup flow
- [frontend] Repository hygiene: lint, format, test tooling, and CI

### Fixed

- Electric: shape sync ordering
- Reviews: candidate replay correctness and rights timestamp enforcement
- [platform] Post-quantum files: USB sync fix

## 2026-07-07_e346d72\_\_\_2026-07-07_af5e1507\_\_\_2026-07-03_19f1df9

### Changed

- Post-quantum files: two-thread upload

### Fixed

- Post-quantum files: chunk pipeline supervision cleanup
- [platform] Post-quantum files: chunk writer supervision fix

## 2026-07-06_f65e088\_\_\_2026-07-06_98b06a3a\_\_\_2026-07-03_19f1df9

### Added

- Post-quantum files: server-side filesystem storage with REST endpoints and migrations
- Post-quantum files: sync pipeline with drive discovery, staged supervision, network sync, and backfill
- [platform] Post-quantum files: chunk writer pipeline with supervision
- [frontend] Backup and key recovery: dashboard, local export/import, Shamir secret sharing create and restore
- [frontend] P2P WebRTC connectivity test and QR-based DeRec key recovery
- [frontend] Encrypted dialog messaging: dialog crypto, message history, and reactions

### Changed

- Post-quantum dialogs: switched to shapes endpoint
- [frontend] Menu and routing refactoring with composables
- [frontend] Backend integration: API proxy configuration and menu links

### Fixed

- [frontend] QR handshake scanner fixes

## 2026-06-20_93536ec\_\_\_2026-06-20_909384d4

### Added

- Electric: sync shapes with primary key support

### Changed

- LiveView chat routes moved to `/trusted` path
- Frontend SPA served on `/` path
- User sandbox LiveView refactored into components, router, and modals modules
- Elixir 1.20 upgrade
- Post-quantum files: client optimization for single-thread and highload scenarios
- Video streaming: IndexedDB session persistence and retry logic
- [platform] Electric: device sync for shapes

### Fixed

- Electric: ingest error handling with DB connection timeouts
- [platform] Electric: PostgreSQL transaction timeouts and cleanup
- [platform] Electric: retry on PostgreSQL start

## 2026-06-01_6347b55\_\_\_2026-06-01_ce41f61e

### Added

- Post-quantum dialog sandbox: message history, editing, deletion, receipts, reactions, and self-key management
- Post-quantum dialog: content support, shape lists, and reaction keys
- Post-quantum file sandbox: content type rendering

### Changed

- Post-quantum files: queued chunks upload
- Electric LiveView index refactoring
- Time keeper refactoring

### Fixed

- Post-quantum files: network sync bytea[] handling
- [platform] Electric: retry on SD card start issues

## 2026-05-21_ea9a53e\_\_\_2026-05-23_2166c7d4

### Added

- Post-quantum dialog data layer: keys, messages (with versioning), receipts, and reactions — schemas, shapes, validations, and Electric sync
- Post-quantum dialog sandbox (initial)
- REST endpoint for post-quantum file chunks
- REST endpoint for post-quantum file download and streaming
- Electric shapes integrity tests

### Changed

- Electric shapes: hex-to-base64 encoding adapter for binary data
- Electric file_chunks LiveView: lightweight rendering
- [platform] Dependencies update

## 2026-05-09_513f94e\_\_\_2026-05-18_4ef567db

### Added

- Post-quantum file storage: schemas, shapes, validation, GC, and ingest (files + chunks)
- Post-quantum file sandbox with on-the-fly decryption, image viewing, and video streaming
- Post-quantum symmetric encryption primitives and tests
- Post-quantum Shape behaviours for user_card and user_storage
- Electric deferred store for UserStorage with refetch support
- Electric: run migrations on chat start
- Electric: individual shape ingest processing
- Electric: shape-level access control for precise retrieval
- Electric: file and chunk sync clients
- Electric: full user data export with file download
- Post-quantum video streaming requirements
- External frontend integration proposal

### Changed

- Post-quantum file content types: updated chunk size and algorithms

### Fixed

- Electric: CORS for ingest endpoint
- Electric UI: hash over-encoding fix
- [platform] Build fix (Makefile and deps)

## 2026-05-09_8efbd61\_\_\_2026-05-09_c5fc6a57

### Changed

- Dialyzer fixes
- Dependencies update
- Post-quantum data layer documentation (symmetric keys, ordering, snapshots)

### Fixed

- Electric user shortcodes generation
- Time slipping on start (certificate error)
- User storage versioning
- [platform] Electric: handle time slips

## 2026-05-02_6c207f8\_\_\_2026-05-02_8d051c83

### Added

- Post-quantum dialog message references and reactions
- Post-quantum file storage requirements and content types
- [platform] PostgreSQL replication: correct table set

### Changed

- Documentation updates
- [platform] NAT iptables monitoring (less verbose)

### Fixed

- Electric: connect to correct PostgreSQL instance for client
- [platform] Clean stale WAL on repo start (#701)
- [platform] Storage mounter error reason (#478)
- [platform] NAT: fix missing iptables rules
- [platform] Configuration and test fixes

## 2026-04-21_bcbf3c6\_\_\_2026-04-21_d58502f8

### Added

- Post-quantum dialog requirements: base tables, ordering, reaction encryption, addressing

### Changed

- Documentation reorganization and deduplication

### Fixed

- [platform] Hosts configuration fix

## 2026-04-14_f09f34c\_\_\_2026-04-14_3c00233e

### Added

- WebRTC proof of concept (device connectivity)
- [platform] NAT iptables state monitoring

### Changed

- Post-quantum conflict resolution on insert
- Time supervision improvements
- [platform] Time supervision refactor
- [platform] Code cleanup

### Fixed

- Electric test fixes

## 2026-04-07_61c11fc\_\_\_2026-04-04_0ffcf216

### Fixed

- [platform] PostgreSQL init sequence fix

## 2026-04-04_6be607a\_\_\_2026-04-04_0ffcf216

### Added

- Post-quantum user storage integrity and versioning LiveViews
- Post-quantum versioning for data fields

### Changed

- Electric: clean startup and deferred sync after start
- Electric: time keeper timestamp updates
- [platform] Electric: clean startup, deferred sync, and keepalive
- [platform] PostgreSQL: shared memory and permissions cleanup

### Fixed

- Post-quantum hash migration to text fields (signature fix)
- [platform] PostgreSQL server error handling (try-wrap)
- [platform] PostgreSQL permissions check fix

## 2026-03-23_e645a81\_\_\_2026-03-23_9ef134d3

### Added

- Post-quantum user card integrity verification and client support
- Post-quantum user storage integrity and versioning
- Post-quantum dialog requirements (initial)
- Electric signing algorithm for sync data

### Changed

- Electric consumer fixes and base64 encoding for certs/keys
- UI: refresh time display on resume

### Fixed

- [platform] PostgreSQL device DB sync
- [platform] PostgreSQL replica for user_storage_versions
- [platform] PostgreSQL sync timeout increase

## 2026-03-07_010c417\_\_\_2026-03-09_67c54fb3

### Added

- Electric network sync initialization
- [platform] Electric LAN sync started on DB ready

### Changed

- Post-quantum data versioning discovery
- Electric consumer resilience (survive missing repo)
- Test coverage improvements

### Fixed

- Messaging issues fix
- Electric consumer fix

## 2026-03-02_4d37ff9\_\_\_2026-03-02_f4fd6db1

### Added

- Post-quantum user card with Electric sync
- Post-quantum user storage API (shortcode, scripts, ingest)
- Post-quantum network sync between Electric peers
- PGlite + Electric implementation in Vue frontend
- CORS support for file uploads

### Changed

- Elixir update
- [platform] USB network interface moved to .26 subnet
- [platform] Device redirect via inject

### Fixed

- Electric shapes fix
- Post-quantum migration fixes
- [platform] Localhost redirect fix

## 2026-01-30_13c4d5b\_\_\_2026-01-31_765e0746

### Added

- Firmware update from GitHub releases
- [platform] Firmware update from URL (artifact-based delivery)

### Changed

- Dependencies update
- [platform] Split postgres tool
- [platform] Switch on Toolbox.OriginLog
- [platform] Updated firmware tools

### Fixed

- User list: propagate error to trigger refetch
- Fix compile warning

## 2026-01-17_e8f930d\_\_\_2026-01-20_e68f2842

### Added

- [naive api] Chat file upload endpoint
- [platform] Connected to fresh skeleton

## 2026-01-10_ab1b5c2\_\_\_2025-12-24_c5a5909f

### Changed

- [platform] pg_run_dir per server instance
- [platform] Code cleanup and styling
- [platform] Documentation updates

### Fixed

- [platform] Bugfix (PostgreSQL stabilization)

## 2025-12-27_f893bb7\_\_\_2025-12-24_c5a5909f

### Added

- Electric sync: controller implementation and cleanup
- [platform] Electric integration: config, slot, storageconfig, shared memory
- [platform] Postgres max connections tuning
- [platform] Broker sync stabilization

### Changed

- Phoenix and LiveView updates
- JavaScript lock file updates
- [platform] Repo revert logic

### Fixed

- Electric reinit on reconnect
- User broker state fix
- [platform] Electric reinit (stabilize iterations 29–39)
- [platform] Dedup repos on reconnect

## 2025-12-13_a007558\_\_\_2025-12-06_064be832

### Fixed

- [platform] Race conditions in drive supervision
- [platform] Wait for internal DB before USB handoff
- [platform] PostgreSQL permissions
- [platform] pg init recheck

### Changed

- [platform] Code organization and cleanup

## 2025-12-08_bda318c\_\_\_2025-12-06_064be832

### Added

- Electric sync: initial integration (#664)
- Failsafe database brokers
- [platform] PostgreSQL internal-to-main sync with replication slots (#664)
- [platform] OpenSpec initialized

### Fixed

- [platform] PostgreSQL shared memory sizing
- [platform] Replication configuration and slot handling
- [platform] Stepped supervisor startup
- [platform] Boot speedup cleanup

## 2025-11-08_b03716c\_\_\_2025-11-01_eef5b989

### Changed

- Delegate PostgreSQL repo start to device (#664)
- [platform] Boot speedup: PostgreSQL recovery optimization (#664)
- [platform] Mount optimization and file permissions tuning

## 2025-10-25_389b2fe\_\_\_2025-10-25_ec4b2129

### Added

- Dynamic PostgreSQL repo switching (#664)
- Migrator for multiple repos (#664)
- [platform] USB drive with PostgreSQL: dynamic repo, internal db, global repo switcher (#664)
- [platform] Brokers update for USB+PG integration

### Changed

- Tests adapted for PostgreSQL

### Fixed

- [platform] Postmaster lock on restart
- [platform] Port conflicts on server start

## 2025-09-06_3077727\_\_\_2025-08-13_d2f85b5f

### Fixed

- [platform] PostgreSQL filesystem permissions (#664)
- [platform] Code reorganization for PG-related modules

## 2025-08-25_63e0fdc\_\_\_2025-08-13_d2f85b5f

### Fixed

- [platform] PostgreSQL supervision stability (multiple fixes)
- [platform] Database creation on new drive

## 2025-08-09_abf84da\_\_\_2025-08-09_d6c4929b

### Added

- PostgreSQL initial PoC: per-drive repo, user switching, delayed start (#664)
- [platform] PostgreSQL supervision and per-drive database (#664)

## 2025-07-10_a7ea452\_\_\_2025-08-01_bfd0181d

### Added

- [UI] Link detection in messages [#669]
- Spam-less rooms [#600]
- Proxy functionality for room requests and dialogs
- New data flow for rooms and dialogs (#670)

### Changed

- Storage API improvements: put_many, per-user limits

## 2025-07-10_a7ea452\_\_\_2025-07-08_50d6a052

### Added

- Vault support (dual vault, IndexedDB switch)
- Proxy functionality: dialogs, room requests, gallery, image handling
- Room approval system with personal channels
- Frontend Vue application integration (contact link, card, timestamp components)
- PassKey / WebAuthn authentication with localStorage fallback [#593]
- Legal notices, privacy policy and terms editor [#571]
- Room signature verification [#600]
- Spam-less rooms [#600]
- Storage API client and backend
- WebRTC support
- [platform] F2Fs optimisation for empty devices [#541]
- [platform] Legal notice shown to new users
- [platform] DNS proxy concurrency fixes [#639]
- [platform] Certificate management
- [platform] OTP 27 upgrade

### Changed

- Enhanced proxy broadcast mechanism
- Improved message handling with client-side timestamps
- Optimized messaging preload on new message render
- Code style improvements and reformatting
- Updated Node.js and esbuild versions
- Updated Elixir version and libraries
- Hosting configuration for eco environment
- Improved gallery operations and image handling
- [platform] HTTP-only version support
- [platform] Boot params cleanup
- [platform] Network security improvements

### Fixed

- Windows scrolling issues
- Message date and timestamp handling
- Dialog file URLs in proxy
- Flanky tests
- User login and registration flows
- HTTPS and certificate configurations
- File corruption during transmission
- Authentication with key uploading

## 2024-04-08_ef99bc7\_\_\_2024-04-16_79e8ce2

### Added

- ZeroTier support [#425]

### Changed

- improved encryption testing
- no indication unless cargo [#603]
- extra logging absence of chat task supervisor
- cargo scope: invites optimisation [#619]

### Fixed

- displaying the gallery after go to invited room [#562]
- cargo sync broken [#594]
- feeds page ui issue [#583]
- Mobile view. Sync mode cover chat options [#579]
- Log in by key uploading UI issue [#583]
- Chats page UI issue [#583]
- copy invited user invitation with cargo room [#574]
- relogin from socket state [#538]
- fix sidebar hiding [#563, #591]
- reading from full db, switching in RO mode [#581]
- skip demand when takes too long [#590]
- fix message selection [#578]
- cargo invite fix [#611]
- onliners syncs room/chat list [#580]
- drive indication on cargo only [#620]
- do not detect self [#615]
- gallery: image loading indication [#621]
- Admin panel. On mobile version user unable to scroll Check point list [#637]
- cargo: handle no or many dialogs for invite [#631]
- Log out. Increase clickable area, all button area should be clickable [#632]
- Double scroll on Chat page [#640]

## 2023-12-30_167d8d9\_\_\_2023-12-30_80fe885

### Added

- async load of camera sensor images for admin [#532]
- endpoints for network sync [#548]
- network synchronization [#549]
- internet access and setting [#556]
- internet proxy [#557]
- LAN peers detection [#572]

### Changed

- Nerves + Elixir + Phoenix update [#501]

### Fixed

- mobile upload on Android
- device log. new format support [#565]

## 2023-10-11_c9df216\_\_\_2023-10-11_8198274

### Added

- concurrent cargo sensors
- firmware upgrade
- weight cargo sensor into cargo room
- cargo room type changed to private (by request)
- version in db_log [#511]
- favicon added [#493]
- shortcode reverse for chat list [#528]
- distinct usb drives scenario [#527]
- FS benchmark scenario [#526]

### Changed

- extend cargo checkpoints
- await full file [#456]
- initial drive indication [#469]
- add user name on invite confirmation to the admin room [#482]
- improved firmware upload status [#484]
- file reader skip bad files [#468]
- cargo room complete indication when scenario is finished [#495]

### Fixed

- pause uploads when uploader is busy (IMPROVED)
- cargo user invitation [#460]
- upload progress
- cargo indication [#465]
- Admin panel improvements on user changes [#473]
- Message context menu in video message is not shown
- gallery scroll
- real-time message loading into the operator cargo room [#489]
- tablet layout fixed
- cargo: new message read into room [#502]
- request room approval flow [#507]
- cargo room unblock [#504]
- handle FileReader on stopped db [#505]
- correct Chat.TaskSupervisor usage [#512]
- upload pruner error [#517]
- offline approval
- invalid invite handling
- cargo room gets opened on mobile [#492]

## 2023-08-11_279815b\_\_\_2023-08-11_24d6bac

### Added

- Filesystem optimization
- Router support
- Upload by Drag&Drop to chats/rooms
- chat links
- Import and backup cargo user keys

### Changed

- more logs on copying w/ progress

### Fixed

- force image loading in chat
- set correct documentation link for cargo scenario
- Half-uploaded files bug
- force video loading in chat
- extra invites for checkpoints into cargo room
- cargo camera sensor input stability
- pause uploads when uploader is busy
- copying hangups

## 2023-06-30_ad580b9\_\_\_2023-06-29_6ab0603

### Added

- extend cargo settings (camera sensors && weight sensor)
- concurrent copying tracking
- Add cargo user to set cargo sensor settings
- room invite lookup for cargo user
- write data from camera sensors into the cargo room
- add Led indication for cargo scenario && docs
- Add CPU temperature & utilization metrics to the dashboard
- ONVIF camera support

### Changed

- more copying and changetracker logging
- file chunk upload awaits a file on FS
- faster restart of supervision
- support cargo camera url from chat
- minimise cargo scope
- include OS data page in the dashboard

### Fixed

- uploader background breaking the page when leaving room
- copying stuck
- backup stuck on ejecting drive while copying
- set correct input of room invite lookup for cargo user
- add FileIndex for file created in the cargo room
- onliners and cargo fix on drive ejecting
- cargo settings compatibility w/ previous version
- fix supervision restarts

## 2023-05-22_3fefe32\_\_\_2023-05-24_98fba24

### Added

- control the impendance of GPIO24

### Changed

### Fixed

- broken file message display
- fix room displaying w/o pub_key
- fs listing (broken synchronization) + testing
- Update users/rooms cache on USB plugging/unplugging

## 2023-05-17_f2cf2cc\_\_\_2023-05-18_ccb67a5

### Added

- Social Sharing. filter out bad parts
- Filesystem based files synchronization

### Changed

### Fixed

- Too long buttons on mobile
- scroll uploads to top on uploader mount
- uploads color changing depending on room/chat belonging
- FS healer fix and use it for all but cargo
- cargo copying after main data write

## 2023-05-12_7e5fcce\_\_\_2023-05-12_b47aebb

### Added

- Social Sharing. key recover check
- Recover key from Social Sharing
- ChangeTracker. log long expiration keys
- Progress bar for dump
- AdminDb placeholders

### Changed

- copying speed optimization

### Fixed

- large filename in dump statistic
- Admin panel Wifi rename

## 2023-05-01_344a783\_\_\_2023-05-03_059ad40

### Added

- free spaces on admin panel
- Store key using Social Sharing
- Ability to trigger Cargo sync again
- Prevent DB directory from being renamed

### Changed

- Separate main from backup DB
- Configurable continuous backup
- styles for dark theme

### Fixed

- visit admin panel from room_invite message
- added scroll for admin room and mobile markup fixed
- Cargo sync and USB Drive dump bar scrolling away with the room content
- Cargo sync and USB Drive dump not terminating when the drive is ejected
- Invite list during room switch
- Change Tracker expiry and nil values tracking

## 2023-04-26_e311fc1\_\_\_2023-04-26_217f745

### Added

- USB drive dump progress
- Ability to resume failed drive dump
- AdminDb structure documentation

### Changed

- Hide Cargo sync timer and increase the timeout to 5 minutes
- ChangeTracker expiry
- searchbar color changed

### Fixed

- feeds close error on mobile bugfix
- message select checkbox bugfix
- text message editing bugfix
- Backup key password validation bugfix
- Cargo sync failing after 1 minute mark
- Dumping duplicate files
- Drive dump failing after 1 minute mark
- Adaptive uploads and users/rooms list for desctop
- Show Cargo Room tab regardless of media settings
- Error entering room on main drive fix
- Markup for admin room fixed
- Adaptive uploads and users/rooms list for mobile
- handle lost messages when viewing gallery

## 2023-04-15_c77d709\_\_\_2023-04-15_64148f8

### Added

- Search box for users/rooms
- Users/Rooms sync optimization for UI
- Integration of Secret Sharing with encryption layer (#251)
- added shortcode for FE
- USB drive dump

### Changed

- short code to be first 6 hex digits (was 8)
- landing page code updated

### Fixed

- better broken files handling
- db changes tracking improvement

## 2023-04-07_a41ea0d\_\_\_2023-04-07_c06e36f

### Added

- queue uploaded file chunks (improves stability)

### Changed

- dependencies update
- updating feed rendering w/ new mechanics
- Cargo room disappears after ejecting USB drive

### Fixed

- Improved sync speed
- Fixed cargo room crashing when it's not set
- Improved cargo styling
- Prevent backup/sync from corruption
- admin panel w/o login returns to login form (when page gets reconnected in admin panel)
- broken image render
- fix copying process

## 2023-03-31_d8b27f7\_\_\_2023-03-31_875d678

### Added

- Accept all invites in dialog
- Cargo room type
- Unique name constraint for Cargo rooms
- Checkpoints preset
- Cargo sync flow
- Room post permanent link feature

### Changed

- uploading in one thread

### Fixed

- UI: uploads scroll to top on uploader mount
- submitting of edited message by keyword

## 2023-03-22_4082136\_\_\_2023-03-23_e2c9aa8

### Added

- Cargo DB sync
- Naive API initial endpoints

### Changed

- mirroring mechanics

### Fixed

- file absence ignoring
- fix read only mode

## 2023-03-17_4ed6f98\_\_\_2023-03-17_191b7bc

### Changed

- Refactored communication between chat and platform during onliners sync
- Continuous backup
- Main and backup drives are interchangeable
- Unplugging main while backup is in makes backup the main drive

### Fixed

- File download
- gallery url fix
- File corruption during sync
- markup breaking when key name is long

## 2023-03-11_2200db4\_\_\_2023-03-11_acb5424

### Added

- extra front end encryption check

### Changed

- UI: audio button moved into paperclip menu
- `Chat.Db.BackupDbSupervisor` now receives the name of the DB it needs to supervise as an argument

### Fixed

- UI: uploader covering chat/room list
- lost feed names
- admin room user actions
