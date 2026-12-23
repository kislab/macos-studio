// OS Studio 1.28.0 – deleting earlier rescues on the target disk of a rescue computer
// Adds the order "delete" to rescue_commands. No rule changes, no stored data is touched.
migrate((app) => {
  const commands = app.findCollectionByNameOrId("rescue_commands"), action = commands.fields.getByName("action");
  if (!action.values.includes("delete")) { action.values = ["start", "stop", "skip", "scan", "restart", "poweroff", "delete"]; app.save(commands); }
}, (app) => {
  const commands = app.findCollectionByNameOrId("rescue_commands");
  commands.fields.getByName("action").values = ["start", "stop", "skip", "scan", "restart", "poweroff"];
  app.save(commands);
});
