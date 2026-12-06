// Fills "Was ist neu" from the app's own CHANGELOG.md on GitHub, so every release updates the site by itself.
// Format: "Version X.Y.Z" followed by "• …" bullets. Text is inserted with textContent only.
const CHANGELOG_URL = "https://raw.githubusercontent.com/kislab/macos-studio/main/native/Sources/MacOSStudio/Resources/CHANGELOG.md";

function parseChangelog(text) {
  const releases = [];
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    const head = line.match(/^Version\s+(\d+(?:\.\d+)*)$/);
    if (head) { releases.push({ version: head[1], items: [] }); continue; }
    if (line.startsWith("•") && releases.length) releases[releases.length - 1].items.push(line.replace(/^•\s*/, ""));
  }
  return releases;
}

function renderRelease(release, latest, dates) {
  const box = document.createElement("article");
  box.className = "release" + (latest ? " latest" : "");
  const header = document.createElement("header");
  const title = document.createElement("h3");
  title.textContent = "Version " + release.version;
  header.appendChild(title);
  if (latest) { const badge = document.createElement("span"); badge.className = "badge"; badge.textContent = "Aktuell"; header.appendChild(badge); }
  if (dates[release.version]) {
    const date = document.createElement("span");
    date.className = "date";
    date.textContent = new Date(dates[release.version]).toLocaleDateString("de-DE", { day: "numeric", month: "long", year: "numeric" });
    header.appendChild(date);
  }
  box.appendChild(header);
  const list = document.createElement("ul");
  for (const item of release.items) {
    const li = document.createElement("li");
    // "Titel: Beschreibung" → bold title like in the app.
    const colon = item.indexOf(": ");
    if (colon > 0 && colon < 60) {
      const b = document.createElement("b"); b.textContent = item.slice(0, colon + 1);
      li.appendChild(b); li.appendChild(document.createTextNode(" " + item.slice(colon + 2)));
    } else li.textContent = item;
    list.appendChild(li);
  }
  box.appendChild(list);
  return box;
}

async function showChangelog(target, limit) {
  try {
    const [text, releases] = await Promise.all([
      fetch(CHANGELOG_URL, { cache: "no-cache" }).then(r => { if (!r.ok) throw new Error(r.status); return r.text(); }),
      fetch("https://api.github.com/repos/kislab/macos-studio/releases?per_page=30").then(r => r.ok ? r.json() : []).catch(() => [])
    ]);
    const dates = {};
    for (const r of releases) dates[(r.tag_name || "").replace(/^v/, "")] = r.published_at;
    const list = parseChangelog(text).filter(r => r.items.length).slice(0, limit || Infinity);
    if (!list.length) throw new Error("empty");
    target.replaceChildren(...list.map((r, i) => renderRelease(r, i === 0, dates)));
  } catch (e) {
    const p = document.createElement("p");
    p.className = "loading";
    p.append("Die Neuerungen konnten gerade nicht geladen werden. ");
    const a = document.createElement("a");
    a.href = "https://github.com/kislab/macos-studio/releases"; a.textContent = "Alle Versionen auf GitHub";
    p.appendChild(a);
    target.replaceChildren(p);
  }
}
