// OS Studio 1.28.0 – the rescue stick keeps itself up to date over the internet instead of being made anew.
// One record holds the newest program: its version, the files (base64) and one checksum over all of them.
// A logged-in stick may only READ it; only a location account (or a superuser) may put a new version here.
// The stick checks the checksum before it writes anything, and only replaces files inside its own osstudio/ folder.
migrate((app) => {
  const stick = '@request.auth.collectionName = "rescue_sticks"';
  const user = '@request.auth.collectionName = "users"';
  app.save(new Collection({
    type: "base",
    name: "rescue_update",
    listRule: "(" + stick + ") || (" + user + ")",
    viewRule: "(" + stick + ") || (" + user + ")",
    createRule: user,
    updateRule: user,
    deleteRule: user,
    fields: [
      { type: "text", name: "version", required: true, max: 40 },
      { type: "text", name: "notes", max: 1000 },
      // { "rettung.py": "<base64>", "rettung_core.py": "<base64>", ... } – only files inside osstudio/, never system files
      { type: "json", name: "files", maxSize: 6000000 },
      { type: "text", name: "sha256", required: true, min: 64, max: 64 },
      { type: "autodate", name: "created", onCreate: true, onUpdate: false },
      { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
    ],
    indexes: ["CREATE INDEX idx_rescue_update_version ON rescue_update (version)"],
  }));
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("rescue_update")); } catch (_) {}
});
