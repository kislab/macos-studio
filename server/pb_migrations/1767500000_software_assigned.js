// OS Studio 1.33.1 – show the assigned workshop location on the customer Mac.
//
// When a location takes a waiting Mac ("assign to location"), OS Studio now also writes the location's display
// name into a new plain-text field "assigned". The record stays in state "waiting" until the diagnosis is started,
// so the customer's full-screen window (CheckupViewer) reads "assigned" and shows "Zugewiesen zu <Ort> – einen
// Moment bitte" while it waits. The field is plain text so the unsigned viewer can read it by token without a
// JSON schema. No rule changes are needed: taking a free record (update shape 2) and the owning location (shape 3)
// may already set any non-token field, and the unsigned script never touches "assigned". Idempotent.
migrate((app) => {
  const checks = app.findCollectionByNameOrId("software_checks");
  if (!checks.fields.getByName("assigned")) {
    checks.fields.add(new Field({ type: "text", name: "assigned", required: false, max: 80 }));
  }
  app.save(checks);
}, (app) => {
  try {
    const checks = app.findCollectionByNameOrId("software_checks");
    const f = checks.fields.getByName("assigned");
    if (f) checks.fields.removeById(f.id);
    app.save(checks);
  } catch (_) {}
});
