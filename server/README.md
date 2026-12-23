# Werkstatt-Server (PocketBase)

- `pb_migrations/` – schema changes; copy new files to `/home/kevin/osstudio-db/pb_migrations/` on MacServer, then restart PocketBase.
- `pb_public/uebersicht/` – overview page (`https://werkstatt.kseitz.com/uebersicht/`): what every shop Mac is doing. Sign in with a location account.
- `1766400000_rescue.js` (OS Studio 1.28.0) – data rescue: `rescue_sticks` (one login per stick, may only report) and `rescue_jobs`. Also limits the existing collections to location accounts, so a stick cannot read them. Back up `pb_data` first.
- `1766500000_rescue_remote.js` (OS Studio 1.28.0) – remote rescue: `rescue_machines` (what a computer started from a stick is doing) and `rescue_commands` (orders from OS Studio to it). Needs `1766400000_rescue.js`.
