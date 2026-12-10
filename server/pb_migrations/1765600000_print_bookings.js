// One entry per location, order and part kind: a FileMaker order is taken from stock only once,
// whichever Mac prints it (RMA, Auszugsbeleg …). Idempotent: skips if the collection already exists.
migrate((app) => {
  try { app.findCollectionByNameOrId("print_bookings"); return; } catch (_) {}
  const users = app.findCollectionByNameOrId("users");
  const parts = app.findCollectionByNameOrId("iphone_parts");
  const c = new Collection({
    type: "base",
    name: "print_bookings",
    listRule: "location = @request.auth.id",
    viewRule: "location = @request.auth.id",
    createRule: '@request.auth.id != "" && @request.body.location = @request.auth.id',
    updateRule: "location = @request.auth.id && (@request.body.location:isset = false || @request.body.location = @request.auth.id)",
    deleteRule: null,
    fields: [
      { type: "text", name: "order", required: true, max: 40 },
      { type: "select", name: "kind", required: true, maxSelect: 1, values: ["battery", "display"] },
      { type: "relation", name: "location", required: true, maxSelect: 1, collectionId: users.id, cascadeDelete: false },
      { type: "relation", name: "part", required: false, maxSelect: 1, collectionId: parts.id, cascadeDelete: false },
      { type: "text", name: "model", max: 80 },
      // All order-like numbers of the record, space-padded (" 28602572 4711 "), so a receipt that shows another of them is recognised.
      { type: "text", name: "numbers", max: 600 },
      { type: "bool", name: "undone" },
      { type: "autodate", name: "created", onCreate: true, onUpdate: false },
    ],
    indexes: ["CREATE UNIQUE INDEX idx_print_bookings_once ON print_bookings (location, `order`, kind)"],
  });
  app.save(c);
}, (app) => {
  try { app.delete(app.findCollectionByNameOrId("print_bookings")); } catch (_) {}
});
