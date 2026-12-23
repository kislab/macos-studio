// OS Studio 1.28.0 – assigning rescue computers to a location
// rescue_machines.location is empty after every start: all locations see the computer. A location can take it only for itself
// and give it back; from then on only that location sees it, sends orders and gets its reports.
// Reports of a computer nobody has taken go to the location that created the stick, as before.
migrate((app) => {
  const own = '(@request.auth.collectionName = "rescue_sticks" && stick = @request.auth.id)';
  const user = '@request.auth.collectionName = "users"';
  const here = '(' + user + ' && location = @request.auth.id)';
  const taken = (stick, location) => '(@collection.rescue_machines.stick ?= ' + stick + ' && @collection.rescue_machines.location ?= ' + location + ')';

  const machines = app.findCollectionByNameOrId("rescue_machines");
  machines.fields.getByName("location").required = false;
  machines.listRule = machines.viewRule = '(' + user + ' && (location = "" || location = @request.auth.id)) || ' + own;
  machines.createRule = '@request.auth.collectionName = "rescue_sticks" && @request.body.stick = @request.auth.id && @request.body.location = ""';
  // The stick may only clear the location (new start); a location account may only change the location, from empty to itself or back.
  machines.updateRule = '(' + own + ' && @request.body.stick:isset = false && @request.body.location = "") || ' +
    '(' + user + ' && @request.body.stick:isset = false && @request.body.session:isset = false && @request.body.machine:isset = false && @request.body.data:isset = false && @request.body.location:isset = true && ' +
    '((location = "" && @request.body.location = @request.auth.id) || (location = @request.auth.id && @request.body.location = "")))';
  app.save(machines);

  const commands = app.findCollectionByNameOrId("rescue_commands");
  commands.createRule = user + ' && @request.body.location = @request.auth.id && @request.body.state = "new" && @request.body.answer:isset = false && ' + taken("@request.body.stick", "@request.auth.id");
  app.save(commands);

  const jobs = app.findCollectionByNameOrId("rescue_jobs");
  jobs.createRule = '@request.auth.collectionName = "rescue_sticks" && @request.body.stick = @request.auth.id && (@request.body.location = @request.auth.location || (@request.body.location != "" && ' + taken("@request.auth.id", "@request.body.location") + '))';
  jobs.updateRule = own + ' && @request.body.stick:isset = false && @request.body.key:isset = false && (@request.body.location:isset = false || (@request.body.location != "" && ' + taken("@request.auth.id", "@request.body.location") + '))';
  app.save(jobs);
}, (app) => {
  // Only loosened and tightened rules; going back means restoring the backup made by the installer.
});
