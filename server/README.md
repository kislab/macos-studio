# Werkstatt-Server (PocketBase)

- `pb_migrations/` – schema changes; copy new files to `/home/kevin/osstudio-db/pb_migrations/` on MacServer, then restart PocketBase.
- `pb_public/uebersicht/` – overview page (`https://werkstatt.kseitz.com/uebersicht/`): what every shop Mac is doing. Sign in with a location account.
- `1766400000_rescue.js` (OS Studio 1.28.0) – data rescue: `rescue_sticks` (one login per stick, may only report) and `rescue_jobs`. Also limits the existing collections to location accounts, so a stick cannot read them. Back up `pb_data` first.
- `1766500000_rescue_remote.js` (OS Studio 1.28.0) – remote rescue: `rescue_machines` (what a computer started from a stick is doing) and `rescue_commands` (orders from OS Studio to it). Needs `1766400000_rescue.js`.
- `1766600000_rescue_assign.js` (OS Studio 1.28.0) – a rescue computer belongs to no location after its start and is visible to all; a location can take it only for itself. Needs `1766500000_rescue_remote.js`.
- `1766700000_rescue_delete.js` (OS Studio 1.28.0) – adds the order `delete` (earlier rescues on the target disk).
- `1766800000_rescue_central.js` (OS Studio 1.28.0) – reports have no location until one takes the computer or the report; adds the order `unlock`.
- `1766900000_rescue_checks.js` (OS Studio 1.28.0) – new table `rescue_checks`: reports of hardware test, cloning, erasing, virus scan, Windows help and device profile, with the same access rules as `rescue_jobs`.
