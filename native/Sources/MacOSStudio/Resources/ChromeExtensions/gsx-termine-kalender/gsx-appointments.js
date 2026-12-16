// Stornierte Termine gehören nicht in den Kalender. Neu festgelegte (verschobene) schon – mit eigenem Titel:
// „Apple Termin (Neu festgelegt), Max Mustermann, iPhone“ statt „Apple Termin, Max Mustermann, iPhone“.
const isCancelled = (a) => /storniert|cancel/i.test(a.status || '');
const isRescheduled = (a) => /neu\s*festgelegt|reschedul/i.test(a.status || '');
const eventTitle = (a) => [isRescheduled(a) ? 'Apple Termin (Neu festgelegt)' : 'Apple Termin',
  [a.firstName, a.lastName].filter(Boolean).join(' '), a.product].filter(Boolean).join(', ');

// Zeiträume: Heute oder eine ganze Woche (Montag bis Sonntag). Ende ist exklusiv.
// Über Date(Jahr, Monat, Tag) gerechnet, damit die Zeitumstellung keinen Tag verschiebt.
function rangeFor(kind, now = new Date()) {
  const day = (offset) => new Date(now.getFullYear(), now.getMonth(), now.getDate() + offset);
  if (kind === 'today') return { from: day(0), to: day(1) };
  const monday = -((now.getDay() + 6) % 7) + (kind === 'next' ? 7 : 0);
  return { from: day(monday), to: day(monday + 7) };
}

// Wird per chrome.scripting in die GSX-Terminliste injiziert.
// Liest jede Zeile anhand der Spaltenüberschriften aus und gibt zurück:
// { appts: [{ id, firstName, lastName, start (ISO), status, product, serial }], morePages, incomplete }
// AG-Grid hält nur die sichtbaren Zeilen im Dokument – deshalb wird die Liste einmal durchgescrollt.
// Telefonnummern und Fallnummern werden bewusst nicht gelesen.
// Funktioniert mit AG-Grid (GSX) und mit normalen HTML-Tabellen.
async function readGsxAppointments() {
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
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const visible = (el) => el.getClientRects().length > 0;
  let morePages = false;
  let incomplete = false;
  // Jede sichtbare Liste für sich, sonst vermischen sich gleiche Zeilennummern mehrerer Listen
  const wrappers = Array.from(document.querySelectorAll('.ag-root-wrapper')).filter(visible);
  for (const grid of wrappers.length ? wrappers : [document]) {
    const colKey = {};
    const byIndex = new Map();
    const collect = () => {
      for (const h of grid.querySelectorAll('.ag-header-cell[col-id]')) {
        const k = keyFor(h.querySelector('.ag-header-cell-text')?.textContent || h.textContent);
        if (k) colKey[h.getAttribute('col-id')] = k;
      }
      for (const cell of grid.querySelectorAll('.ag-row [col-id]')) {
        const k = colKey[cell.getAttribute('col-id')];
        const row = cell.closest('.ag-row');
        if (!k || !row) continue;
        const idx = row.getAttribute('row-index') ?? row.getAttribute('row-id');
        if (!byIndex.has(idx)) byIndex.set(idx, {});
        const text = clean(cell.textContent);
        if (text) byIndex.get(idx)[k] = text;
      }
    };
    collect();
    if (!Object.values(colKey).includes('date')) continue;

    const view = grid.querySelector('.ag-body-viewport');
    if (view && view.scrollHeight > view.clientHeight + 1) {
      const before = view.scrollTop;
      // AG-Grid zeichnet neue Zeilen verzögert. Nach jedem Schritt warten, bis der sichtbare Bereich
      // oben und unten gefüllt ist und nichts mehr lädt (höchstens 5 s, sonst gilt die Liste als unvollständig).
      const filled = () => {
        if (grid.querySelector('.ag-row-loading, .ag-loading')) return false;
        const area = view.getBoundingClientRect();
        const rects = Array.from(grid.querySelectorAll('.ag-row')).map((r) => r.getBoundingClientRect());
        return rects.some((r) => r.top <= area.top + r.height && r.bottom > area.top)
          && rects.some((r) => r.bottom >= area.bottom - r.height && r.top < area.bottom);
      };
      const settle = async () => {
        for (let i = 0; i < 100; i++) {
          await sleep(50);
          if (filled()) return;
        }
        incomplete = true;
      };
      view.scrollTop = 0;
      await settle();
      collect();
      const deadline = Date.now() + 30000;
      while (view.scrollTop + view.clientHeight < view.scrollHeight - 1 && Date.now() < deadline) {
        const last = view.scrollTop;
        view.scrollTop = last + Math.max(40, view.clientHeight * 0.8);
        await settle();
        collect();
        if (view.scrollTop <= last) break;
      }
      if (view.scrollTop + view.clientHeight < view.scrollHeight - 1) incomplete = true;
      // Lücken in der Zeilennummerierung = beim Scrollen übersprungene Zeilen
      const numbers = Array.from(byIndex.keys()).map(Number).filter(Number.isInteger);
      if (numbers.length && Math.max(...numbers) - Math.min(...numbers) + 1 > numbers.length) incomplete = true;
      view.scrollTop = before;
    }
    const next = grid.querySelector('.ag-paging-panel [ref="btNext"], .ag-paging-panel [data-ref="btNext"]');
    if (next && visible(next) && !next.classList.contains('ag-disabled') && next.getAttribute('aria-disabled') !== 'true') morePages = true;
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

  const appts = rows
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
  return { appts, morePages, incomplete };
}
