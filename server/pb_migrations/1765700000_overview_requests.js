// OS Studio 1.23.0
// mac_status: what each shop Mac is doing right now (for the overview page). Every signed-in location may read
//   all Macs; only the own location writes its Macs.
// part_requests: "can you bring me one?" between locations. Both locations involved see the request;
//   neither can move it to another location; only the asking location may delete it.
// Idempotent: each collection is skipped if it exists.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  const exists = (name) => { try { app.findCollectionByNameOrId(name); return true; } catch (_) { return false; } };
  if (!exists("mac_status")) {
    app.save(new Collection({
      type: "base",
      name: "mac_status",
      listRule: '@request.auth.id != ""',
      viewRule: '@request.auth.id != ""',
      createRule: '@request.auth.id != "" && @request.body.location = @request.auth.id',
      updateRule: "location = @request.auth.id && (@request.body.location:isset = false || @request.body.location = @request.auth.id)",
      deleteRule: "location = @request.auth.id",
      fields: [
        { type: "relation", name: "location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: false },
        { type: "text", name: "mac_id", required: true, max: 64 },
        { type: "text", name: "mac_name", max: 80 },
        { type: "text", name: "location_name", max: 80 },
        { type: "text", name: "app_version", max: 20 },
        // [{"title": "...", "detail": "...", "progress": 0.42 | null, "started": "ISO date"}]
        { type: "json", name: "jobs", maxSize: 20000 },
        // last finished work: [{"title": "...", "success": true, "date": "ISO date"}]
        { type: "json", name: "recent", maxSize: 20000 },
        { type: "autodate", name: "created", onCreate: true, onUpdate: false },
        { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
      ],
      indexes: ["CREATE UNIQUE INDEX idx_mac_status_mac ON mac_status (location, mac_id)"],
    }));
  }
  if (!exists("part_requests")) {
    const both = "(from_location = @request.auth.id || to_location = @request.auth.id)";
    app.save(new Collection({
      type: "base",
      name: "part_requests",
      listRule: both,
      viewRule: both,
      createRule: '@request.auth.id != "" && @request.body.from_location = @request.auth.id && @request.body.to_location != @request.auth.id',
      // The asked location may only answer (status, answer); what was asked for stays as the asker wrote it.
      updateRule: both + " && @request.body.from_location:isset = false && @request.body.to_location:isset = false"
        + " && (from_location = @request.auth.id || (@request.body.kind:isset = false && @request.body.model:isset = false"
        + " && @request.body.quality:isset = false && @request.body.quantity:isset = false && @request.body.note:isset = false))",
      deleteRule: "from_location = @request.auth.id",
      fields: [
        { type: "relation", name: "from_location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: false },
        { type: "relation", name: "to_location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: false },
        { type: "select", name: "kind", required: true, maxSelect: 1, values: ["battery", "display"] },
        { type: "text", name: "model", required: true, max: 80 },
        { type: "text", name: "quality", max: 40 },
        { type: "number", name: "quantity", min: 1, max: 99, onlyInt: true },
        { type: "text", name: "note", max: 500 },
        { type: "select", name: "status", required: true, maxSelect: 1, values: ["open", "accepted", "sent", "received", "declined"] },
        { type: "text", name: "answer", max: 500 },
        { type: "autodate", name: "created", onCreate: true, onUpdate: false },
        { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
      ],
    }));
  }
}, (app) => {
  for (const name of ["part_requests", "mac_status"]) {
    try { app.delete(app.findCollectionByNameOrId(name)); } catch (_) {}
  }
});
