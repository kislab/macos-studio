# Werkstatt-Server (PocketBase)

- `pb_migrations/` – schema changes; copy new files to `/home/kevin/osstudio-db/pb_migrations/` on MacServer, then restart PocketBase.
- `pb_public/uebersicht/` – overview page (`https://werkstatt.kseitz.com/uebersicht/`): what every shop Mac is doing. Sign in with a location account.
- `1766400000_rescue.js` (OS Studio 1.28.0) – data rescue: `rescue_sticks` (one login per stick, may only report) and `rescue_jobs`. Also limits the existing collections to location accounts, so a stick cannot read them. Back up `pb_data` first.
- `1766500000_rescue_remote.js` (OS Studio 1.28.0) – remote rescue: `rescue_machines` (what a computer started from a stick is doing) and `rescue_commands` (orders from OS Studio to it). Needs `1766400000_rescue.js`.
- `1766600000_rescue_assign.js` (OS Studio 1.28.0) – a rescue computer belongs to no location after its start and is visible to all; a location can take it only for itself. Needs `1766500000_rescue_remote.js`.
- `1766700000_rescue_delete.js` (OS Studio 1.28.0) – adds the order `delete` (earlier rescues on the target disk).
- `1766800000_rescue_central.js` (OS Studio 1.28.0) – reports have no location until one takes the computer or the report; adds the order `unlock`.
- `1766900000_rescue_checks.js` (OS Studio 1.28.0) – new table `rescue_checks`: reports of hardware test, cloning, erasing, virus scan, Windows help and device profile, with the same access rules as `rescue_jobs`.
- `1767300000_software_checks.js` (OS Studio 1.30.0) – table `software_checks`: result of a macOS checkup, kept at the order per location.
- `1767400000_software_sessions.js` (OS Studio 1.32.0) – "Software-Probleme" over the internet: `software_checks` gains `state`/`token`/`tests`, `location` becomes optional. The customer Mac runs the script from osstudio.shop, registers a **waiting** record with a one-time token (no login) and only polls; a location takes it, picks the checks and starts it (`state = running`), the script posts the result (`state = done`) and waits for "Beenden" (`state = ended`). Freier Zugang: the unsigned script may only create a waiting record and, with its own token (`@request.query.token`), read and finish that one record; no workshop credentials ever touch the customer Mac.
