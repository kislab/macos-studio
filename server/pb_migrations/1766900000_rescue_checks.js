// OS Studio 1.28.0 – reports of the other tools on the rescue stick: hardware test, cloning, erasing, virus scan, Windows help, device profile
// Same rules as rescue_jobs: without a location all locations see a report; a location can only take it for itself. Nothing existing changes.
migrate((app) => {
  const own = '(@request.auth.collectionName = "rescue_sticks" && stick = @request.auth.id)';
  const user = '@request.auth.collectionName = "users"';
  const taken = '(@collection.rescue_machines.stick ?= @request.auth.id && @collection.rescue_machines.location ?= @request.body.location)';
  const names = ["stick", "key", "kind", "title", "machine", "serial", "state", "progress", "message", "data"];
  const others = names.map((n) => " && @request.body." + n + ":isset = false").join("");
  const see = '(' + user + ' && (location = "" || location = @request.auth.id)) || ' + own;

  app.save(new Collection({
    type: "base",
    name: "rescue_checks",
    listRule: see,
    viewRule: see,
    createRule: '@request.auth.collectionName = "rescue_sticks" && @request.body.stick = @request.auth.id && (@request.body.location = "" || ' + taken + ')',
    updateRule: '(' + own + ' && @request.body.stick:isset = false && @request.body.key:isset = false && (@request.body.location:isset = false || (@request.body.location != "" && ' + taken + '))) || ' +
      '(' + user + ' && location = "" && @request.body.location = @request.auth.id' + others + ')',
    deleteRule: user + ' && location = @request.auth.id',
    fields: [
      { type: "relation", name: "location", maxSelect: 1, collectionId: app.findCollectionByNameOrId("users").id, cascadeDelete: false },
      { type: "relation", name: "stick", maxSelect: 1, collectionId: app.findCollectionByNameOrId("rescue_sticks").id, cascadeDelete: false },
      { type: "text", name: "key", required: true, min: 8, max: 40 },
      { type: "select", name: "kind", required: true, maxSelect: 1, values: ["test", "profile", "clone", "erase", "virus", "windows"] },
      { type: "text", name: "title", max: 120 },
      { type: "text", name: "machine", max: 120 },
      { type: "text", name: "serial", max: 80 },
      { type: "select", name: "state", required: true, maxSelect: 1, values: ["running", "done", "stopped", "failed"] },
      { type: "number", name: "progress", min: 0, max: 1 },
      { type: "text", name: "message", max: 1000 },
      // {"facts": [[name, value]], "results": [[name, good|warning|bad|unknown, text]]} – never file names of a customer
      { type: "json", name: "data", maxSize: 20000 },
      { type: "autodate", name: "created", onCreate: true, onUpdate: false },
      { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
    ],
    indexes: ["CREATE UNIQUE INDEX idx_rescue_checks_key ON rescue_checks (stick, key)"],
  }));
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("rescue_checks")); } catch (_) {}
});
