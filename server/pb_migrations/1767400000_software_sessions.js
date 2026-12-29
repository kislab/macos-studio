// OS Studio 1.32.0 – "Software-Probleme" over the internet, controlled centrally from OS Studio.
//
// The customer Mac fetches a short read-only script from GitHub Pages and runs it. The script does NOT
// start the diagnosis on its own: it registers a WAITING record here (no location, with a fresh per-run
// token) and then only polls. In OS Studio a location sees every waiting Mac (like the rescue computers),
// takes it for itself ("assign to location"), picks which checks to run (single modules or everything) and
// starts it. The script sees state = "running", runs the chosen modules, posts the result back and sets
// state = "done". OS Studio shows it. A PDF for the customer may be attached, as before.
//
// Freier Zugang: the script is not signed in. It may only create a waiting record and, with its own token,
// read and finish exactly that record. No workshop credentials ever leave OS Studio or touch the script.
// Each location still sees only its own (assigned) findings; a waiting, unassigned record is visible to all
// locations until one takes it. Idempotent-ish: adds fields and loosens rules on the existing collection.
migrate((app) => {
  const checks = app.findCollectionByNameOrId("software_checks");

  // The record outlives a single result now: it starts "waiting", becomes "running" when a location starts
  // the diagnosis, and "done" when the script has posted the findings.
  // waiting → running (a location started it) → done (script posted the result) → ended (the location pressed
  // "Beenden": the script wipes its temporary files and tells the customer the Mac is clean to hand back).
  if (!checks.fields.getByName("state")) {
    checks.fields.add(new Field({ type: "select", name: "state", required: false, maxSelect: 1, values: ["waiting", "running", "done", "ended"] }));
  }
  // A fresh secret per run. The unsigned script proves with it that a record is the one it just created,
  // so only that script may read and finish it. Never shown to the customer beyond their own command.
  if (!checks.fields.getByName("token")) {
    checks.fields.add(new Field({ type: "text", name: "token", required: false, max: 64 }));
  }
  // Which check modules the location chose in OS Studio: comma-separated group numbers ("1,4,6") or "all".
  // A plain text field so the unsigned shell script can read it without a JSON parser.
  if (!checks.fields.getByName("tests")) {
    checks.fields.add(new Field({ type: "text", name: "tests", required: false, max: 40 }));
  }
  // A waiting record has no location and no result level yet.
  checks.fields.getByName("location").required = false;
  checks.fields.getByName("level").required = false;

  const user = '@request.auth.collectionName = "users"';
  const mine = '(' + user + ' && location = @request.auth.id)';
  // The unsigned script, identified only by the record's own token passed as ?token=…
  const byToken = '(@request.auth.id = "" && @request.query.token = token)';

  // A location sees its own checks and every still-unassigned (waiting) one; the script sees only its own.
  checks.listRule = checks.viewRule = '(' + user + ' && (location = "" || location = @request.auth.id)) || ' + byToken;

  // Create: a location may still create its own (kept for compatibility); the unsigned script may create only
  // a waiting, unassigned record that carries a token and no result.
  checks.createRule =
    '(' + user + ' && @request.body.location = @request.auth.id) || ' +
    '(@request.auth.id = "" && @request.body.state = "waiting" && @request.body.location = "" && @request.body.token != "" && @request.body.level:isset = false)';

  // Update, three allowed shapes:
  //  1) the script posts its result by token: it may set the findings and move the state to "done", but must
  //     not reassign the record, change its token, change the chosen tests or rename it.
  //  2) a location takes a free (unassigned) record for itself (only the location changes).
  //  3) the owning location starts the diagnosis (tests + state), attaches a PDF, edits the title or gives the
  //     record back (location → ""); it may never change the token or hand the record to another location.
  checks.updateRule =
    '(' + byToken + ' && @request.body.location:isset = false && @request.body.token:isset = false && @request.body.tests:isset = false && @request.body.title:isset = false && (@request.body.state:isset = false || @request.body.state = "done")) || ' +
    '(' + user + ' && location = "" && @request.body.location = @request.auth.id && @request.body.token:isset = false) || ' +
    '(' + mine + ' && @request.body.token:isset = false && (@request.body.location:isset = false || @request.body.location = "" || @request.body.location = @request.auth.id))';

  // Only the owning location may delete.
  checks.deleteRule = '(' + user + ' && location = @request.auth.id)';

  app.save(checks);
}, (app) => {
  // Going back: restore the strict 1.30.0 rules (own location only) and drop the added fields. A record that
  // the new flow left without a location would then be invisible; restore pb_data from a backup if that matters.
  try {
    const checks = app.findCollectionByNameOrId("software_checks");
    for (const name of ["state", "token", "tests"]) {
      const f = checks.fields.getByName(name);
      if (f) checks.fields.removeById(f.id);
    }
    const own = 'location = @request.auth.id';
    checks.fields.getByName("location").required = true;
    checks.fields.getByName("level").required = true;
    checks.listRule = own;
    checks.viewRule = own;
    checks.createRule = '@request.auth.id != "" && @request.body.location = @request.auth.id';
    checks.updateRule = own + ' && (@request.body.location:isset = false || @request.body.location = @request.auth.id)';
    checks.deleteRule = own;
    app.save(checks);
  } catch (_) {}
});
