# Recovery contract ABIs

Vendored for `Chat.Recovery.Eth.Abi.Definitions` (read at compile time).

- Source: `Community-secret-sharing/backitup-recovery-backend@8e4bff1`,
  `src/contracts/abi/` — the v2 contracts the TypeScript indexer and node use
  (`backitup-smart-contracts` branch `security/contracts-v2`).
- The OP Mainnet test deployment (`SecretRecovery 0x45907bD5…3BB3`,
  `KeyRegistry 0x8364c455…F21c`) emits these v2 events; the `@209f13a` (v1)
  ABI does not decode them (`SecretAdded` gained `recoveryWindow`, etc.).
