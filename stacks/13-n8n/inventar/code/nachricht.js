// Merkt sich gelesene Rechnungen (erst nach dem Import, damit nichts verloren geht) und baut die Telegram-Nachricht.
// Nichts Neues und kein Problem: keine Nachricht.
const cfg = $('Config').first().json;
const esc = s => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const euro = n => n.toLocaleString('de-DE', { style: 'currency', currency: 'EUR' });
const abbruch = $('Auswählen').first().json.abbruch;
if (abbruch) return [{ json: { text: `📦 <b>Inventar</b>\n⚠️ ${esc(abbruch)}` } }];

const a = $('Auswerten').first().json;
const importFehler = a.schreiben && $input.first().json.error;
if (importFehler) {
  return [{ json: { text: `📦 <b>Inventar</b>\n⚠️ Homebox hat ${a.eintraege.length} Einträge nicht angenommen. Nächster Versuch beim nächsten Lauf.` } }];
}

const aufgegeben = [];
if (!cfg.testlauf) {
  const s = $getWorkflowStaticData('global');
  s.gelesen = s.gelesen || {};
  s.versuche = s.versuche || {};
  for (const id of a.gelesen) { s.gelesen[id] = 1; delete s.versuche[id]; }
  // Kam für keine Rechnung eine Antwort, liegt es am Mac Studio und nicht an der Rechnung: zählt nicht als Versuch.
  for (const f of a.fehler) {
    if (!f.antwort && !a.gelesen.length) continue;
    s.versuche[f.id] = (s.versuche[f.id] || 0) + 1;
    if (s.versuche[f.id] >= 3) { s.gelesen[f.id] = 1; delete s.versuche[f.id]; aufgegeben.push(f); }
  }
}

const zeilen = [];
if (a.eintraege.length) {
  const summe = a.eintraege.reduce((s, e) => s + e.menge * (e.preis || 0), 0);
  zeilen.push(cfg.testlauf ? `Testlauf, nichts gespeichert. Gefunden: ${a.eintraege.length} (${euro(summe)})` : `Neu im Inventar: ${a.eintraege.length} (${euro(summe)})`);
  let laenge = 0, gezeigt = 0;
  for (const e of a.eintraege) {
    const z = `• <a href="${esc(e.url)}">${esc(e.name)}</a>${e.menge > 1 ? ` × ${e.menge}` : ''}, ${e.preis === null ? 'ohne Preis' : euro(e.preis)}`
      + (e.hinweise.length ? `\n   ⚠️ ${esc(e.hinweise.join(', '))}` : '');
    if (laenge + z.length > 3000) break;
    zeilen.push(z); laenge += z.length; gezeigt++;
  }
  if (gezeigt < a.eintraege.length) zeilen.push(`… und ${a.eintraege.length - gezeigt} weitere`);
  if (!cfg.testlauf) zeilen.push('', `<a href="${esc(cfg.homeboxUrl)}">Homebox</a>: Raum zuordnen und Foto ergänzen (Ort „${esc(cfg.ort)}“).`);
}
if (!a.gelesen.length && a.fehler.length && a.fehler.every(f => !f.antwort)) zeilen.push('⚠️ Keine Antwort vom Sprachmodell auf dem Mac Studio, keine Rechnung gelesen. Nächster Versuch beim nächsten Lauf.');
for (const f of aufgegeben) zeilen.push(`⚠️ Dreimal nicht lesbar, bitte von Hand eintragen: <a href="${esc(cfg.paperlessUrl)}/documents/${f.id}/details">${esc(f.titel || 'Dokument ' + f.id)}</a>`);
if (cfg.testlauf && !zeilen.length) zeilen.push(`Testlauf: in ${a.gelesen.length} Rechnungen nichts fürs Inventar gefunden.`);
if (!zeilen.length) return [];
if (a.rest) zeilen.push(`<i>Noch ${a.rest} ältere Rechnungen, die nächsten ${Math.min(a.rest, cfg.maxProLauf)} beim nächsten Lauf.</i>`);
return [{ json: { text: ['📦 <b>Inventar</b>', ...zeilen].join('\n') } }];
