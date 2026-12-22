// OS Studio 1.28.0 – data rescue
// rescue_sticks: one restricted login per rescue USB stick, created by a location. Deleting it locks the stick out.
// rescue_jobs: reports sent by a stick (never customer files). The stick writes only its own, the location reads and deletes.
// Sticks must not see anything else: rules that allowed "any signed-in account" now ask for a location account.
// Idempotent: existing collections and already changed rules are skipped.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users");
  const find = (name) => { try { return app.findCollectionByNameOrId(name); } catch (_) { return null; } };
  const location = '@request.auth.collectionName = "users"';

  const open = '@request.auth.id != ""';
  for (const c of app.findAllCollections()) {
    if (c.system || c.type === "view") continue;
    let changed = false;
    for (const key of ["listRule", "viewRule", "createRule", "updateRule", "deleteRule"]) {
      if (c[key] === null || c[key] === undefined) continue;   // superusers only
      const rule = String(c[key]);                              // PocketBase hands out a pointer, not a string
      if (!rule.includes(open) || rule.includes("collectionName")) continue;
      c[key] = rule.split(open).join("(" + open + " && " + location + ")");
      changed = true;
    }
    if (changed) app.save(c);
  }

  let sticks = find("rescue_sticks");
  if (!sticks) {
    sticks = new Collection({
      type: "auth",
      name: "rescue_sticks",
      listRule: location + " && location = @request.auth.id",
      viewRule: location + " && location = @request.auth.id",
      createRule: location + " && @request.body.location = @request.auth.id",
      updateRule: null,
      deleteRule: location + " && location = @request.auth.id",
      fields: [
        { type: "text", name: "username", required: true, min: 6, max: 40, pattern: "^[a-z0-9-]+$" },
        { type: "relation", name: "location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: true },
        { type: "text", name: "label", max: 80 },
        { type: "autodate", name: "created", onCreate: true, onUpdate: false },
      ],
      indexes: ["CREATE UNIQUE INDEX idx_rescue_sticks_username ON rescue_sticks (username)"],
      passwordAuth: { enabled: true, identityFields: ["username"] },
    });
    app.save(sticks);
    // Sticks have no e-mail address; the built-in field exists only after the first save.
    sticks = app.findCollectionByNameOrId("rescue_sticks");
    const email = sticks.fields.getByName("email");
    if (email && email.required) { email.required = false; app.save(sticks); }
  }

  if (!find("rescue_jobs")) {
    const stick = '@request.auth.collectionName = "rescue_sticks"';
    const own = "(" + stick + " && stick = @request.auth.id)";
    const here = "(" + location + " && location = @request.auth.id)";
    app.save(new Collection({
      type: "base",
      name: "rescue_jobs",
      listRule: here + " || " + own,
      viewRule: here + " || " + own,
      createRule: stick + " && @request.body.stick = @request.auth.id && @request.body.location = @request.auth.location",
      updateRule: own + " && @request.body.stick:isset = false && @request.body.location:isset = false && @request.body.key:isset = false",
      deleteRule: here,
      fields: [
        { type: "relation", name: "location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: false },
        { type: "relation", name: "stick", maxSelect: 1, collectionId: sticks.id, cascadeDelete: false },
        // Made by the stick, also stored next to the rescued data: a continued rescue updates its old report.
        { type: "text", name: "key", required: true, min: 8, max: 40 },
        { type: "text", name: "title", max: 120 },
        { type: "text", name: "machine", max: 120 },
        { type: "text", name: "disk", max: 120 },
        { type: "text", name: "disk_serial", max: 80 },
        { type: "number", name: "disk_bytes", min: 0 },
        { type: "select", name: "health", maxSelect: 1, values: ["good", "warning", "bad", "unknown"] },
        { type: "text", name: "health_detail", max: 500 },
        { type: "select", name: "mode", maxSelect: 1, values: ["image", "files"] },
        { type: "select", name: "state", required: true, maxSelect: 1, values: ["running", "paused", "done", "failed"] },
        { type: "number", name: "progress", min: 0, max: 1 },
        { type: "number", name: "rescued_bytes", min: 0 },
        { type: "number", name: "bad_bytes", min: 0 },
        { type: "text", name: "target", max: 120 },
        { type: "text", name: "folder", max: 200 },
        { type: "text", name: "message", max: 1000 },
        { type: "autodate", name: "created", onCreate: true, onUpdate: false },
        { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
      ],
      indexes: ["CREATE UNIQUE INDEX idx_rescue_jobs_key ON rescue_jobs (location, key)"],
    }));
  }
}, (app) => {
  for (const name of ["rescue_jobs", "rescue_sticks"]) {
    try { app.delete(app.findCollectionByNameOrId(name)); } catch (_) {}
  }
});
