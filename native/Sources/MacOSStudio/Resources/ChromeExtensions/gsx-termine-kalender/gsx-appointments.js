// Stornierte Termine gehören nicht in den Kalender. Neu festgelegte (verschobene) schon – mit eigenem Titel:
// „Apple Termin (Neu festgelegt), Max Mustermann, iPhone“ statt „Apple Termin, Max Mustermann, iPhone“.
const isCancelled = (a) => /storniert|cancel/i.test(a.status || '');
const isRescheduled = (a) => /neu\s*festgelegt|reschedul/i.test(a.status || '');
const eventTitle = (a) => [isRescheduled(a) ? 'Apple Termin (Neu festgelegt)' : 'Apple Termin',
  [a.firstName, a.lastName].filter(Boolean).join(' '), a.product].filter(Boolean).join(', ');

// Wird per chrome.scripting in die GSX-Terminliste injiziert (Termine › Heute).
// Liest jede Zeile anhand der Spaltenüberschriften aus und gibt eine Liste zurück:
// [{ id, firstName, lastName, start (ISO), status, product, serial }]
// Telefonnummern und Fallnummern werden bewusst nicht gelesen.
// Funktioniert mit AG-Grid (GSX) und mit normalen HTML-Tabellen.
function readGsxAppointments() {
  const clean = (s) => String(s || '').replace(/\s+/g, ' ').trim();
  const COLS = {
    id: /^(Termin|Reservation|Reservierung)$/i,
    date: /^(Datum|Date|Termin(datum|zeit)?\s*\/?\s*Uhrzeit|Start)$/i,
    status: /^Status$/i,
    first: /^(Vorname|First Name)$/i,
    last: /^(Nachname|Last Name)$/i,
    product: /^(Produkt|Product)$/i,
    serial: /^(Seriennummer|Serial Number)$/i,
  };
  const keyFor = (label) => Object.keys(COLS).find((k) => COLS[k].test(clean(label)));

  // „26.11.26 10:20“, „11/26/26 3:20 PM“ oder „2026-11-26 10:20“ → Date (lokale Zeit)
  const year = (y) => (y.length === 2 ? 2000 + Number(y) : Number(y));
  const parseDate = (t) => {
    const s = clean(t);
    let m = s.match(/(\d{1,2})\.(\d{1,2})\.(\d{2,4})\D+(\d{1,2}):(\d{2})/);
    if (m) return new Date(year(m[3]), Number(m[2]) - 1, Number(m[1]), Number(m[4]), Number(m[5]));
    m = s.match(/(\d{1,2})\/(\d{1,2})\/(\d{2,4})\D+(\d{1,2}):(\d{2})\s*([AP]M)?/i);
    if (m) {
      let h = Number(m[4]);
      const ampm = (m[6] || '').toUpperCase(); // ohne AM/PM: 24-Stunden-Zeit
      if (ampm === 'PM' && h < 12) h += 12;
      if (ampm === 'AM' && h === 12) h = 0;
      return new Date(year(m[3]), Number(m[1]) - 1, Number(m[2]), h, Number(m[5]));
    }
    m = s.match(/(\d{4})-(\d{2})-(\d{2})\D+(\d{1,2}):(\d{2})/);
    if (m) return new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]));
    return null;
  };

  const rows = []; // je Zeile: { key: text }

  // --- AG-Grid: Kopfzellen haben col-id, Datenzellen ebenso; Zeilen über row-index zusammenführen
  const headers = Array.from(document.querySelectorAll('.ag-header-cell[col-id]'));
  if (headers.length) {
    const colKey = {};
    for (const h of headers) {
      const k = keyFor(h.querySelector('.ag-header-cell-text')?.textContent || h.textContent);
      if (k) colKey[h.getAttribute('col-id')] = k;
    }
    const byIndex = new Map();
    for (const cell of document.querySelectorAll('.ag-row [col-id]')) {
      const k = colKey[cell.getAttribute('col-id')];
      const row = cell.closest('.ag-row');
      if (!k || !row) continue;
      const idx = row.getAttribute('row-index') ?? row.getAttribute('row-id');
      if (!byIndex.has(idx)) byIndex.set(idx, {});
      byIndex.get(idx)[k] = clean(cell.textContent);
    }
    rows.push(...byIndex.values());
  }

  // --- Normale Tabelle
  if (!rows.length) {
    for (const table of document.querySelectorAll('table')) {
      const ths = Array.from(table.querySelectorAll('thead th, tr:first-child th'));
      const keys = ths.map((th) => keyFor(th.textContent));
      if (!keys.includes('date')) continue;
      for (const tr of table.querySelectorAll('tbody tr')) {
        const r = {};
        Array.from(tr.children).forEach((td, i) => { if (keys[i]) r[keys[i]] = clean(td.textContent); });
        rows.push(r);
      }
    }
  }

  return rows
    .map((r) => {
      const start = parseDate(r.date);
      return start && {
        id: r.id || '',
        firstName: r.first || '',
        lastName: r.last || '',
        start: start.toISOString(),
        status: r.status || '',
        product: r.product || '',
        serial: r.serial || '',
      };
    })
    .filter(Boolean);
}
