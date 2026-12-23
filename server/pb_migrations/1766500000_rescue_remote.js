// OS Studio 1.28.0 – remote rescue
// rescue_machines: what a computer started from a rescue stick is doing right now (disks, progress; never customer files). One per stick.
// rescue_commands: orders from the location to one of its sticks. "session" changes at every start, so an old order is never carried out later.
// Idempotent: existing collections are skipped.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users"), sticks = app.findCollectionByNameOrId("rescue_sticks");
  const find = (name) => { try { return app.findCollectionByNameOrId(name); } catch (_) { return null; } };
  const own = '(@request.auth.collectionName = "rescue_sticks" && stick = @request.auth.id)';
  const here = '(@request.auth.collectionName = "users" && location = @request.auth.id)';
  const fixed = ' && @request.body.stick:isset = false && @request.body.location:isset = false';
  const base = () => [
    { type: "relation", name: "location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: true },
    { type: "relation", name: "stick", required: true, maxSelect: 1, collectionId: sticks.id, cascadeDelete: true },
    { type: "text", name: "session", required: true, min: 8, max: 40 },
    { type: "autodate", name: "created", onCreate: true, onUpdate: false },
    { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
  ];
  if (!find("rescue_machines")) {
    app.save(new Collection({
      type: "base", name: "rescue_machines",
      listRule: here + " || " + own, viewRule: here + " || " + own,
      createRule: '@request.auth.collectionName = "rescue_sticks" && @request.body.stick = @request.auth.id && @request.body.location = @request.auth.location',
      updateRule: own + fixed,
      deleteRule: here,
      fields: base().concat([
        { type: "text", name: "machine", max: 120 },
        { type: "json", name: "data", maxSize: 60000 },
      ]),
      indexes: ["CREATE UNIQUE INDEX idx_rescue_machines_stick ON rescue_machines (stick)"],
    }));
  }
  if (!find("rescue_commands")) {
    app.save(new Collection({
      type: "base", name: "rescue_commands",
      listRule: here + " || " + own, viewRule: here + " || " + own,
      createRule: '@request.auth.collectionName = "users" && @request.body.location = @request.auth.id && @request.body.stick.location = @request.auth.id && @request.body.state = "new" && @request.body.answer:isset = false',
      updateRule: own + fixed + ' && @request.body.action:isset = false && @request.body.data:isset = false && @request.body.session:isset = false',
      deleteRule: here,
      fields: base().concat([
        { type: "select", name: "action", required: true, maxSelect: 1, values: ["start", "stop", "skip", "scan", "restart", "poweroff"] },
        { type: "json", name: "data", maxSize: 4000 },
        { type: "select", name: "state", required: true, maxSelect: 1, values: ["new", "done", "failed"] },
        { type: "text", name: "answer", max: 500 },
      ]),
      indexes: ["CREATE INDEX idx_rescue_commands_stick ON rescue_commands (stick, state)"],
    }));
  }
}, (app) => {
  for (const name of ["rescue_commands", "rescue_machines"]) {
    try { app.delete(app.findCollectionByNameOrId(name)); } catch (_) {}
  }
});
