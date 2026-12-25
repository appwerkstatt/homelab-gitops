// Prüft die Antworten des Sprachmodells gegen den Text der Rechnung und baut die CSV für den Homebox-Import.
// Dem Modell wird nicht geglaubt: Seriennummern, die nicht im Text stehen, fallen weg; ein Preis, der nicht im Text
// steht, oder eine Summe über dem Rechnungsbetrag bekommt das Tag „Prüfen“.
const cfg = $('Config').first().json;
const docs = $('Dokument').all().map(i => i.json);
const antworten = $input.all().map(i => i.json);
const F = Object.fromEntries(($('Felder').first().json.results || []).map(f => [f.name, f.id]));
const feld = (d, name) => (d.custom_fields || []).find(c => c.field === F[name])?.value ?? null;
const zahl = v => v == null ? null : parseFloat(String(v).replace(/^[A-Z]{3}/, ''));   // Paperless: "EUR49.90"
const datum = s => /^\d{4}-\d{2}-\d{2}/.test(String(s ?? '')) && !isNaN(Date.parse(String(s).slice(0, 10))) ? String(s).slice(0, 10) : '';
const kurz = (s, n) => String(s ?? '').replace(/\s+/g, ' ').trim().slice(0, n);
const kompakt = s => String(s ?? '').toLowerCase().replace(/[^a-z0-9]/g, '');
const heute = new Date().toISOString().slice(0, 10);
const kategorien = cfg.kategorien.split(',').map(s => s.trim());

// Alle Beträge im Text, auch „1.299,00“, „1 299,00“, „1299.00“ und „1.299,-“
function betraege(text) {
  const out = new Set();
  for (const m of text.matchAll(/(\d{1,3}(?:[. ]\d{3})+|\d+)(?:,(\d{2})(?!\d)|,(?:-|–))/g)) out.add(`${m[1].replace(/[. ]/g, '')}.${m[2] || '00'}`);
  for (const m of text.matchAll(/(\d{1,3}(?:,\d{3})+|\d+)\.(\d{2})(?!\d)/g)) out.add(`${m[1].replace(/,/g, '')}.${m[2]}`);
  return out;
}

const eintraege = [], gelesen = [], fehler = [];
docs.forEach((d, i) => {
  const a = antworten[i] || {};
  let r = null;
  try { r = JSON.parse(a.message?.content ?? ''); } catch (e) { /* unten */ }
  if (d.error || a.error || a.done_reason === 'length' || !Array.isArray(r?.gegenstaende)) {
    fehler.push({ id: d.id ?? $('Auswählen').all()[i]?.json.id, titel: kurz(d.title, 80), antwort: !!a.message });
    return;
  }
  gelesen.push(d.id);
  const text = String(d.content || '');
  const preise = betraege(text), textKompakt = kompakt(text);
  const betrag = zahl(feld(d, 'Betrag'));
  const zeilen = r.gegenstaende.map(g => ({
    ...g,
    menge: Math.max(1, Math.round(Number(g.menge) || 1)),
    preis: Number(g.einzelpreis) > 0 ? Math.round(Number(g.einzelpreis) * 100) / 100 : null,
  })).filter(g => kurz(g.name, 200) && (g.preis === null || g.preis >= cfg.mindestpreis));
  const summe = zeilen.reduce((s, g) => s + g.menge * (g.preis || 0), 0);
  const zuViel = betrag > 0 && summe > betrag * 1.01 + 0.05;
  zeilen.forEach((g, n) => {
    const hinweise = [];
    if (g.preis === null) hinweise.push('kein Preis gefunden');
    else if (!preise.has(g.preis.toFixed(2)) && !preise.has((g.preis * g.menge).toFixed(2))) hinweise.push('Preis steht so nicht auf der Rechnung');
    if (zuViel) hinweise.push('Summe ist höher als der Rechnungsbetrag');
    if (text.length > cfg.maxZeichen) hinweise.push('lange Rechnung, nur der Anfang wurde gelesen');
    const sn = kompakt(g.seriennummer);
    const kauf = datum(r.kaufdatum), ausgestellt = datum(d.created);
    eintraege.push({
      ref: `paperless-${d.id}-${n + 1}`,
      name: kurz(g.name, 200),
      kategorie: kategorien.includes(g.kategorie) ? g.kategorie : kategorien[kategorien.length - 1],
      hersteller: kurz(g.hersteller, 200),
      modell: kurz(g.modell, 200),
      seriennummer: sn.length >= 5 && textKompakt.includes(sn) ? kurz(g.seriennummer, 200) : '',
      menge: g.menge,
      preis: g.preis,
      haendler: kurz(r.haendler, 200),
      kaufdatum: kauf && kauf <= heute ? kauf : ausgestellt,
      garantie: datum(feld(d, 'Garantie bis')),
      url: `${cfg.paperlessUrl}/documents/${d.id}/details`,
      titel: kurz(d.title, 200),
      hinweise,
    });
  });
});

const csv = v => `"${String(v ?? '').replace(/"/g, '""')}"`;
const spalten = [
  ['HB.import_ref', e => e.ref],
  ['HB.location', () => cfg.ort],
  ['HB.tags', e => [e.kategorie, ...(e.hinweise.length ? ['Prüfen'] : [])].join('; ')],
  ['HB.name', e => e.name],
  ['HB.quantity', e => e.menge],
  ['HB.purchase_price', e => e.preis ?? 0],
  ['HB.purchase_date', e => e.kaufdatum],
  ['HB.purchase_from', e => e.haendler],
  ['HB.manufacturer', e => e.hersteller],
  ['HB.model_number', e => e.modell],
  ['HB.serial_number', e => e.seriennummer],
  ['HB.warranty_expires', e => e.garantie],
  ['HB.notes', e => [`Automatisch angelegt aus „${e.titel}“.`, ...e.hinweise.map(h => `Prüfen: ${h}.`)].join(' ')],
  ['HB.field.Rechnung', e => e.url],
];
const datei = [spalten.map(s => csv(s[0])), ...eintraege.map(e => spalten.map(s => csv(s[1](e))))].map(z => z.join(',')).join('\n') + '\n';
return [{
  json: { eintraege, gelesen, fehler, rest: $('Auswählen').first().json.rest, schreiben: eintraege.length > 0 && !cfg.testlauf },
  binary: { csv: { data: Buffer.from(datei, 'utf8').toString('base64'), mimeType: 'text/csv', fileName: 'inventar.csv' } },
}];
