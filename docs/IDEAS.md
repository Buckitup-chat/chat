# Ideas

## Custodian node store: a copy on the main drive?

The node's shares and nonces stay on the internal unit, next to the node key in
AdminDB (#1041). They are not copied to a main or backup drive.

Question: should we keep the store on main as well, or have no backup, as it
stays on the device?

- **No backup:** "a node's shares never leave it" holds literally. If the SD
  card dies, the node is lost, and the threshold covers that.
- **Also on main:** the shares survive a dead SD card, but only help if the node
  key is backed up too. Shares and key on one drive let whoever takes the drive
  open them.

See `pq/reqs/pq_recovery_services.proposed.md` § The rule: a node's shares never
leave it.
