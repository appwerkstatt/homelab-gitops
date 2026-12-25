// Prüft die Antworten des Sprachmodells gegen den Text der Rechnung und baut die CSV für den Homebox-Import.
// Dem Modell wird nicht geglaubt: Seriennummern, die nicht im Text stehen, fallen weg; so auch Preise, die nicht im
// Text stehen. Fehlender Preis, eine Summe über dem Rechnungsbetrag oder ein Abo-Verdacht bekommt das Tag „Prüfen“.
// Nettopreise erkennt der Code selbst und rechnet sie um: Das Modell schreibt ab, was dasteht.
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

// Alle Beträge im Text, auch „1.299,00“, „1 299,00“, „1299.00“ und „1.299,-“. „2 149,00“ kann Menge und Preis oder
// 2149 heißen: beide Lesarten zählen.
function betraege(text) {
  const out = new Set();
  for (const m of text.matchAll(/(?<![\d.,])(\d{1,3}(?:\.\d{3})+|\d+),(\d{2}(?!\d)|-|–)/g)) out.add(`${m[1].replace(/\./g, '')}.${/\d/.test(m[2]) ? m[2] : '00'}`);
  for (const m of text.matchAll(/(?<![\d.,])(\d{1,3}(?: \d{3})+),(\d{2})(?!\d)/g)) out.add(`${m[1].replace(/ /g, '')}.${m[2]}`);
  for (const m of text.matchAll(/(?<![\d.,])(\d{1,3}(?:,\d{3})+|\d+)\.(\d{2})(?!\d)/g)) out.add(`${m[1].replace(/,/g, '')}.${m[2]}`);
  return out;
}

const cent = n => Math.round(n * 100) / 100;
const nah = (a, b, tol) => Math.abs(a - b) <= tol;
// Preise netto? Ja, wenn alle Zeilen plus 19 % den Rechnungsbetrag ergeben oder der Bruttopreis der Zeile im Text steht.
function brutto(g, preise, alleNetto) {
  if (!g.preis) return null;
  const kandidaten = [cent(g.preis * 1.19), cent(g.preis * g.menge * 1.19)];
  const imText = kandidaten.some(k => [-0.01, 0, 0.01].some(d => preise.has((k + d).toFixed(2))));
  return alleNetto || imText ? kandidaten[0] : null;
}
const ABO_NAME = /\b(abo|abonnement|subscription|mitgliedschaft|lizenz|license|domain|hosting|cloud|premium|tarif)\b/i;
const ABO_TEXT = /\b(abonnement|subscription|abrechnungszeitraum|leistungszeitraum|billing period|pro monat|monatlich|per month|monthly)\b|\b[A-Z][a-z]{2,8} \d{1,2}(, \d{4})? ?[–-] ?[A-Z][a-z]{2,8} \d{1,2}, \d{4}/i;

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
  const alle = r.gegenstaende.map(g => ({
    ...g,
    menge: Math.max(1, Math.round(Number(g.menge) || 1)),
    preis: Number(g.einzelpreis) > 0 ? cent(Number(g.einzelpreis)) : null,
    kostenlos: g.einzelpreis === 0 && preise.has('0.00'),
  })).map(g => ({
    ...g,
    erfunden: g.preis !== null && !preise.has(g.preis.toFixed(2)) && !preise.has((g.preis * g.menge).toFixed(2)),
  }));
  const roh = alle.reduce((s, g) => s + g.menge * (g.preis || 0), 0);
  const alleNetto = betrag > 0 && roh > 0 && nah(roh * 1.19, betrag, 0.05) && !nah(roh, betrag, 0.05);
  let zeilen = alle.map(g => {
    const b = brutto(g, preise, alleNetto);
    return b ? { ...g, netto: g.preis, preis: b } : g;
  }).filter(g => (!g.art || g.art === 'Gegenstand') && kurz(g.name, 200)
    && (g.preis === null || g.erfunden || g.preis >= cfg.mindestpreis))
    .map(g => (g.erfunden ? { ...g, preis: null } : g));
  const luecken = alle.some(g => g.erfunden && (!g.art || g.art === 'Gegenstand'));
  // Erfindet das Modell Preise, ist der Beleg schlecht lesbar (meist ein fotografierter Kassenbon) und auch die Namen taugen
  // nichts: statt vieler falscher Einträge ein einziger, der auf den Beleg zeigt.
  if (luecken) {
    const unklar = zeilen.filter(g => g.preis === null);
    zeilen = [...zeilen.filter(g => g.preis !== null), {
      name: `Beleg von Hand prüfen: ${kurz(d.title, 150)}`, kategorie: '', menge: 1, preis: null,
      vermutet: unklar.map(g => kurz(g.name, 60)).join(', '),
    }];
  }
  const abo = ABO_TEXT.test(text);
  const summe = zeilen.reduce((s, g) => s + g.menge * (g.preis || 0), 0);
  const zuViel = betrag > 0 && summe > betrag * 1.01 + 0.05;
  zeilen.forEach((g, n) => {
    const hinweise = [];
    if (g.kostenlos) hinweise.push('laut Rechnung kostenlos, Wert von Hand ergänzen');
    else if (g.preis === null) hinweise.push('kein Preis gefunden');
    if (g.vermutet) hinweise.push(`schlecht lesbar, erkannt wurde: ${kurz(g.vermutet, 300)}`);
    if (zuViel) hinweise.push('Summe ist höher als der Rechnungsbetrag');
    if (abo || ABO_NAME.test(g.name)) hinweise.push('vielleicht ein Abo');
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
      netto: g.netto ?? null,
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
  ['HB.notes', e => [`Automatisch angelegt aus „${e.titel}“.`, ...(e.netto ? [`Netto ${e.netto.toFixed(2)} €, umgerechnet mit 19 % MwSt.`] : []), ...e.hinweise.map(h => `Prüfen: ${h}.`)].join(' ')],
  ['HB.field.Rechnung', e => e.url],
];
const datei = [spalten.map(s => csv(s[0])), ...eintraege.map(e => spalten.map(s => csv(s[1](e))))].map(z => z.join(',')).join('\n') + '\n';
return [{
  json: { eintraege, gelesen, fehler, rest: $('Auswählen').first().json.rest, schreiben: eintraege.length > 0 && !cfg.testlauf },
  binary: { csv: { data: Buffer.from(datei, 'utf8').toString('base64'), mimeType: 'text/csv', fileName: 'inventar.csv' } },
}];
