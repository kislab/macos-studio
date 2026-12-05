// Personen (Name + Unterschrift) – gespeichert in chrome.storage.sync,
// damit sie auf allen Chrome-Geräten mit demselben Google-Konto verfügbar sind.
//
// Schema in sync:
//   people:      [{ id, name, sig }]   sig = "sync:<anzahl chunks>" | ""
//   selectedId:  id der zuletzt gewählten Person
//   sig_<id>_<n>: Teilstücke der Unterschrift als data:-URL (sync erlaubt max. 8 KB pro Eintrag)

const CHUNK = 7000;

async function getPeople() {
  const { people } = await chrome.storage.sync.get('people');
  // Alte Einträge mit eingebauter Unterschrift (frühere Version) haben keine Datei mehr
  return Array.isArray(people) ? people.map((p) => (p.sig && p.sig.startsWith('bundled:') ? { ...p, sig: '' } : p)) : [];
}

async function savePeople(people) {
  await chrome.storage.sync.set({ people });
}

async function getSelectedId() {
  const { selectedId } = await chrome.storage.sync.get('selectedId');
  return selectedId;
}

async function setSelectedId(id) {
  await chrome.storage.sync.set({ selectedId: id });
}

async function removeSigChunks(id) {
  const all = await chrome.storage.sync.get(null);
  const keys = Object.keys(all).filter((k) => k.startsWith(`sig_${id}_`));
  if (keys.length) await chrome.storage.sync.remove(keys);
}

// Speichert eine Unterschrift (data:-URL) aufgeteilt in sync und gibt den sig-Wert zurück.
async function storeSignature(id, dataUrl) {
  await removeSigChunks(id);
  const parts = {};
  let n = 0;
  for (let i = 0; i < dataUrl.length; i += CHUNK) parts[`sig_${id}_${n++}`] = dataUrl.slice(i, i + CHUNK);
  await chrome.storage.sync.set(parts);
  return `sync:${n}`;
}

// Liefert eine URL für <img src> oder '' wenn keine Unterschrift hinterlegt ist.
async function loadSignature(person) {
  if (!person || !person.sig) return '';
  if (person.sig.startsWith('sync:')) {
    const n = Number(person.sig.slice(5));
    const keys = Array.from({ length: n }, (_, i) => `sig_${person.id}_${i}`);
    const got = await chrome.storage.sync.get(keys);
    return keys.map((k) => got[k] || '').join('');
  }
  return '';
}

async function deletePerson(id) {
  const people = (await getPeople()).filter((p) => p.id !== id);
  await removeSigChunks(id);
  await savePeople(people);
  if ((await getSelectedId()) === id && people[0]) await setSelectedId(people[0].id);
}

// ---- Standorte (Feld 1: „Person who arranges the transport“) ----
// Die compustore-Stores in Deutschland sind fest eingebaut (Adressen laut compustore.de/store-finden,
// abgeglichen mit Google Maps, Stand 12/2026). Eigene Standorte kommen zusätzlich aus chrome.storage.sync:
//   stores: [{ id, name, street, city, phone, country }]   selectedStoreId: zuletzt gewählter Standort
const COMPANY = 'Compustore PC GmbH';
const BUILTIN_STORES = [
  ['bonn', 'Thomas-Mann-Straße 5', '53111 Bonn', '0228 94589167'],
  ['dortmund', 'Brüderweg 2', '44135 Dortmund', '0231 1385322'],
  ['erlangen', 'Hauptstraße 28', '91054 Erlangen', '09131 5309966'],
  ['hagen', 'Marienstraße 3', '58095 Hagen', '02331 3063067'],
  ['nuernberg', 'Theresienstraße 9', '90403 Nürnberg', '0911 2350660'],
  ['potsdam', 'Friedrich-Ebert-Straße 91', '14467 Potsdam', '0331 2370320'],
  ['regensburg', 'Bajuwarenstraße 2f', '93053 Regensburg', '0941 792091'],
  ['reutlingen', 'Albtorplatz 3', '72764 Reutlingen', '07121 3802220'],
  ['rosenheim', 'Innstraße 1', '83022 Rosenheim', '08031 4000660'],
  ['ulm', 'Pfauengasse 13', '89073 Ulm', '0731 1406271'],
].map(([key, street, city, phone]) => ({ id: 'cs-' + key, name: COMPANY, street, city, phone, country: 'Germany', builtin: true }));
const DEFAULT_STORE_ID = 'cs-erlangen';

// Eigene (selbst angelegte) Standorte. Der frühere Eintrag „default“ (Erlangen) ist jetzt fest eingebaut.
async function getCustomStores() {
  const { stores } = await chrome.storage.sync.get('stores');
  return Array.isArray(stores) ? stores.filter((s) => s && s.id !== 'default') : [];
}

async function saveStores(stores) {
  await chrome.storage.sync.set({ stores: stores.filter((s) => !s.builtin) });
}

async function getStores() {
  return [...BUILTIN_STORES, ...(await getCustomStores())];
}

async function getSelectedStoreId() {
  const { selectedStoreId } = await chrome.storage.sync.get('selectedStoreId');
  return !selectedStoreId || selectedStoreId === 'default' ? DEFAULT_STORE_ID : selectedStoreId;
}

async function setSelectedStoreId(id) {
  await chrome.storage.sync.set({ selectedStoreId: id });
}

// Ort ohne PLZ, z. B. „Nürnberg“
function storeTown(s) { return (s.city || '').replace(/^\s*\d{4,5}\s*/, '').trim(); }

// Name für Auswahllisten: eingebaute Stores nur mit Ort, eigene mit Firma und Ort
function storeLabel(s) {
  return s.builtin ? storeTown(s) : [s.name, storeTown(s)].filter(Boolean).join(' – ');
}

// Vollständige Adresse in einer Zeile, z. B. für die Vorschau im Popup
function storeAddress(s) {
  return [s.name, s.street, s.city, s.phone && 'Tel. ' + s.phone].filter(Boolean).join(', ');
}
