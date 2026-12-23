// OS Studio 1.28.0 – two more tools on the rescue stick: load test ("stress") and putting files back ("restore")
// Only adds two allowed values to the kind of a report. Rules, other fields and existing reports stay as they are.
migrate((app) => {
  const c = app.findCollectionByNameOrId("rescue_checks");
  c.fields.getByName("kind").values = ["test", "profile", "clone", "erase", "virus", "windows", "stress", "restore"];
  app.save(c);
}, (app) => {
  const c = app.findCollectionByNameOrId("rescue_checks");
  c.fields.getByName("kind").values = ["test", "profile", "clone", "erase", "virus", "windows"];
  app.save(c);
});
