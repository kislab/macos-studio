// OS Studio 1.28.0 – three more tools on the rescue stick: Annahme-Check ("intake"), Abbild zurückspielen ("backup") and Windows-Passwort ("password")
// Only adds allowed values to the kind of a report. Rules, other fields and existing reports stay as they are.
migrate((app) => {
  const c = app.findCollectionByNameOrId("rescue_checks");
  c.fields.getByName("kind").values = ["test", "profile", "clone", "erase", "virus", "windows", "stress", "restore", "intake", "backup", "password"];
  app.save(c);
}, (app) => {
  const c = app.findCollectionByNameOrId("rescue_checks");
  c.fields.getByName("kind").values = ["test", "profile", "clone", "erase", "virus", "windows", "stress", "restore"];
  app.save(c);
});
