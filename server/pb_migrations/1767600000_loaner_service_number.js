// OS Studio 1.38.0 – store a service number on each loaner.
//
// The loaner form gets a new plain-text field "Service-Nummer" (e.g. the repair/service ticket this loaner belongs
// to). It is stored in a new text field "service_number" on the loaners collection and shown in the row, the quick
// info and the loan contract. Optional and plain text; no rule changes are needed, because the owning location may
// already set any field on its own loaner records. Idempotent.
migrate((app) => {
  const loaners = app.findCollectionByNameOrId("loaners");
  if (!loaners.fields.getByName("service_number")) {
    loaners.fields.add(new Field({ type: "text", name: "service_number", required: false, max: 80 }));
  }
  app.save(loaners);
}, (app) => {
  try {
    const loaners = app.findCollectionByNameOrId("loaners");
    const f = loaners.fields.getByName("service_number");
    if (f) loaners.fields.removeById(f.id);
    app.save(loaners);
  } catch (_) {}
});
