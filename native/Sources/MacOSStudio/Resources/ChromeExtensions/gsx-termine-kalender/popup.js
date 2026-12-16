const list = document.getElementById('list');
const status = document.getElementById('status');
const note = document.getElementById('note');
const saveBtn = document.getElementById('save');
const openBtn = document.getElementById('open');
const rangeInputs = Array.from(document.querySelectorAll('#range input'));
let all = [];           // alles, was GSX gerade zeigt
let appts = [];         // Termine im gewählten Zeitraum, ohne stornierte
let off = new Set();    // abgewählte Termine
let morePages = false;
let incomplete = false;
let loaded = false;
let lastDownloadId = null;

openBtn.addEventListener('click', async () => {
  try { await openDownload(lastDownloadId); scheduleCleanup(lastDownloadId); setStatus('Kalender wird geöffnet – Termine dort bestätigen.', 'ok'); }
  catch (e) { setStatus('Öffnen nicht möglich – bitte die Datei in den Downloads anklicken.', 'warn'); }
});

const DURATION_MIN = 60; // Jeder Termin wird im Kalender eine Stunde lang eingetragen (z. B. 15:00–16:00)
const fullName = (a) => [a.firstName, a.lastName].filter(Boolean).join(' ');
const selected = () => appts.filter((a) => !off.has(a));
const currentRange = () => rangeInputs.find((i) => i.checked).value;
const shortDate = (d) => d.toLocaleDateString('de-DE', { day: '2-digit', month: '2-digit', year: 'numeric' });

// Die .ics-Datei nach dem Öffnen im Kalender wieder aus den Downloads entfernen (erledigt background.js).
function scheduleCleanup(id) { chrome.runtime.sendMessage({ type: 'cleanup', id }).catch(() => {}); }

function setStatus(text, cls) { status.textContent = text; status.className = cls || ''; }

function span(cls, text) {
  const el = document.createElement('span');
  el.className = cls;
  el.textContent = text;
  return el;
}

function checkbox(checked, onChange) {
  const box = document.createElement('input');
  box.type = 'checkbox';
  box.checked = checked;
  box.addEventListener('change', () => { onChange(box.checked); update(); });
  return box;
}

// Passt Häkchen der Tage, Zähler und Knopf an die Auswahl an
let refreshDays = [];
function update() {
  refreshDays.forEach((f) => f());
  const n = selected().length;
  saveBtn.disabled = !n;
  saveBtn.textContent = !n ? 'Keine Termine ausgewählt' : n === 1 ? '1 Termin in Kalender speichern' : `${n} Termine in Kalender speichern`;
  saveBtn.hidden = false;
  openBtn.hidden = true;
}

function render() {
  list.textContent = '';
  refreshDays = [];
  const days = new Map();
  for (const a of appts) {
    const key = a.start.toDateString();
    if (!days.has(key)) days.set(key, []);
    days.get(key).push(a);
  }
  for (const items of days.values()) {
    const boxes = [];
    const head = document.createElement('label');
    head.className = 'day';
    const dayBox = checkbox(true, (on) => items.forEach((a, i) => { on ? off.delete(a) : off.add(a); boxes[i].checked = on; }));
    const count = span('count', '');
    head.append(dayBox, span('', items[0].start.toLocaleDateString('de-DE', { weekday: 'long', day: '2-digit', month: '2-digit' })), count);
    list.append(head);
    refreshDays.push(() => {
      const n = items.filter((a) => !off.has(a)).length;
      dayBox.checked = n === items.length;
      dayBox.indeterminate = n > 0 && n < items.length;
      count.textContent = n === items.length ? `${n}` : `${n} von ${items.length}`;
    });
    for (const a of items) {
      const row = document.createElement('label');
      row.className = 'appt';
      const box = checkbox(true, (on) => { on ? off.delete(a) : off.add(a); });
      boxes.push(box);
      row.append(box, span('when', a.start.toLocaleTimeString('de-DE', { hour: '2-digit', minute: '2-digit' })), span('who', fullName(a) || '(ohne Namen)'));
      if (isRescheduled(a)) row.append(span('tag', 'Neu festgelegt'));
      list.append(row);
    }
  }
  update();
}

function show() {
  if (!loaded) return;
  const kind = currentRange();
  const { from, to } = rangeFor(kind);
  const inRange = all.filter((a) => a.start >= from && a.start < to);
  appts = inRange.filter((a) => !isCancelled(a)).sort((a, b) => a.start - b.start);
  off = new Set();
  render();

  const skipped = inRange.length - appts.length;
  const moved = appts.filter(isRescheduled).length;
  const label = { today: 'heute', week: 'diese Woche', next: 'nächste Woche' }[kind];
  if (!all.length) setStatus('Keine Termine gefunden – ist in GSX „Alle Termine“ geöffnet?', 'warn');
  else if (!appts.length) setStatus(`Keine Termine ${label}${skipped ? ' (ohne stornierte)' : ''}.`, 'warn');
  else setStatus(`${appts.length} Termin(e) ${label}${moved ? `, davon ${moved} neu festgelegt` : ''}${skipped ? `, ${skipped} storniert ausgelassen` : ''}:`, 'ok');

  // Die Erweiterung kann nur übernehmen, was GSX gerade anzeigt – sonst fehlen unbemerkt Tage.
  const today = rangeFor('today');
  const onlyToday = all.length > 0 && all.every((a) => a.start >= today.from && a.start < today.to);
  const hints = [];
  if (kind !== 'today' && onlyToday) hints.push('GSX zeigt gerade nur die Termine von heute. Für die Woche in GSX „Alle Termine“ öffnen und dann die Erweiterung neu öffnen.');
  if (morePages) hints.push('Die Liste in GSX hat weitere Seiten. Gelesen wurde nur die geöffnete – danach bitte auf der nächsten Seite wiederholen.');
  if (incomplete) hints.push('Die Liste konnte nicht vollständig gelesen werden – bitte die Erweiterung noch einmal öffnen.');
  note.textContent = hints.join(' ');
  note.hidden = !hints.length;
}

rangeInputs.forEach((i) => i.addEventListener('change', () => {
  chrome.storage.local.set({ range: i.value });
  show();
}));

saveBtn.addEventListener('click', async () => {
  const events = selected().map((a) => ({
    id: a.id,
    title: eventTitle(a),
    firstName: a.firstName,
    lastName: a.lastName,
    start: a.start,
    end: new Date(a.start.getTime() + DURATION_MIN * 60000),
    notes: [
      isRescheduled(a) && 'Status: Neu festgelegt',
      a.product && `Produkt: ${a.product}`,
      a.serial && `Seriennummer: ${a.serial}`,
      a.id && `GSX-Termin: ${a.id}`,
    ].filter(Boolean).join('\n'),
  }));
  const { from, to } = rangeFor(currentRange());
  const lastDay = new Date(to.getFullYear(), to.getMonth(), to.getDate() - 1);
  const period = currentRange() === 'today' ? shortDate(from) : `${shortDate(from)} bis ${shortDate(lastDay)}`;
  try {
    lastDownloadId = await downloadIcs(events, `GSX-Termine ${period}.ics`);
    try {
      await openDownload(lastDownloadId);
      scheduleCleanup(lastDownloadId);
      setStatus('Kalender wird geöffnet – Termine dort bestätigen.', 'ok');
    } catch {
      // Chrome hat das automatische Öffnen blockiert → ein Klick auf den Button öffnet sie
      saveBtn.hidden = true;
      openBtn.hidden = false;
      setStatus('Datei gespeichert.', 'ok');
    }
  } catch (e) {
    setStatus('Speichern fehlgeschlagen: ' + e.message, 'warn');
  }
});

(async () => {
  try {
    const { range } = await chrome.storage.local.get('range');
    const saved = rangeInputs.find((i) => i.value === range);
    if (saved) saved.checked = true;
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab || !/^https:\/\/gsx2?\.apple\.com\//.test(tab.url || '')) {
      return setStatus('Bitte zuerst in GSX „Termine › Alle Termine“ öffnen.', 'warn');
    }
    const [{ result }] = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: readGsxAppointments });
    all = (result?.appts || []).map((a) => ({ ...a, start: new Date(a.start) }));
    morePages = Boolean(result?.morePages);
    incomplete = Boolean(result?.incomplete);
    loaded = true;
    show();
  } catch (e) {
    setStatus('Seite konnte nicht gelesen werden: ' + e.message, 'warn');
  }
})();
