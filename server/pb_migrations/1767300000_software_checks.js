// OS Studio 1.30.0 – software_checks: the result of a "Software-Probleme" check of a customer Mac.
// Written by the signed-in location (a `users` account), so the report hangs on the order. Each location
// sees only its own records (customer findings are private). A PDF for the customer can be attached.
// Idempotent: skipped if the collection already exists. Never stores customer file names, only check results.
migrate((app) => {
  try { app.findCollectionByNameOrId("software_checks"); return; } catch (_) {}
  const users = app.findCollectionByNameOrId("users");
  const own = 'location = @request.auth.id';
  app.save(new Collection({
    type: "base",
    name: "software_checks",
    listRule: own,
    viewRule: own,
    createRule: '@request.auth.id != "" && @request.body.location = @request.auth.id',
    updateRule: own + ' && (@request.body.location:isset = false || @request.body.location = @request.auth.id)',
    deleteRule: own,
    fields: [
      { type: "relation", name: "location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: false },
      { type: "text", name: "title", max: 120 },        // order number / name
      { type: "text", name: "machine", max: 120 },
      { type: "text", name: "serial", max: 80 },
      { type: "text", name: "macos", max: 60 },
      { type: "select", name: "level", required: true, maxSelect: 1, values: ["good", "warn", "bad", "info"] },
      // {"facts": [[name, value]], "results": [[group, level, name, text]]} – never customer file names
      { type: "json", name: "data", maxSize: 40000 },
      // one PDF for the customer (optional)
      { type: "file", name: "report", maxSelect: 1, maxSize: 5242880, mimeTypes: ["application/pdf"] },
      { type: "autodate", name: "created", onCreate: true, onUpdate: false },
      { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
    ],
    indexes: ["CREATE INDEX idx_software_checks_loc ON software_checks (location, created)"],
  }));
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("software_checks")); } catch (_) {}
});
