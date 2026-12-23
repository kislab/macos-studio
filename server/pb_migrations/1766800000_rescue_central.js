// OS Studio 1.28.0 – reports without a location, and opening encrypted disks from OS Studio
// rescue_jobs.location may be empty: a rescue computer belongs to the central database until a location takes it. All locations see
// such a report; a location can only take it for itself. Existing reports keep their location.
// rescue_commands gets the order "unlock"; its password is encrypted for the rescue computer, the server cannot read it.
migrate((app) => {
  const own = '(@request.auth.collectionName = "rescue_sticks" && stick = @request.auth.id)';
  const user = '@request.auth.collectionName = "users"';
  const taken = '(@collection.rescue_machines.stick ?= @request.auth.id && @collection.rescue_machines.location ?= @request.body.location)';

  const jobs = app.findCollectionByNameOrId("rescue_jobs");
  jobs.fields.getByName("location").required = false;
  jobs.listRule = jobs.viewRule = '(' + user + ' && (location = "" || location = @request.auth.id)) || ' + own;
  // Sticks made before this update still name the location they come from.
  jobs.createRule = '@request.auth.collectionName = "rescue_sticks" && @request.body.stick = @request.auth.id && (@request.body.location = "" || @request.body.location = @request.auth.location || ' + taken + ')';
  // A location account may change nothing but the empty location, and only to itself.
  const others = jobs.fields.fieldNames().filter((n) => !["id", "location", "created", "updated"].includes(n)).map((n) => " && @request.body." + n + ":isset = false").join("");
  jobs.updateRule = '(' + own + ' && @request.body.stick:isset = false && @request.body.key:isset = false && (@request.body.location:isset = false || (@request.body.location != "" && ' + taken + '))) || ' +
    '(' + user + ' && location = "" && @request.body.location = @request.auth.id' + others + ')';
  app.save(jobs);

  const commands = app.findCollectionByNameOrId("rescue_commands"), action = commands.fields.getByName("action");
  if (!action.values.includes("unlock")) { action.values = ["start", "stop", "skip", "scan", "restart", "poweroff", "delete", "unlock"]; app.save(commands); }
}, (app) => {
  // Going back means restoring the backup made by the installer.
});
