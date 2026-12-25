// Führt die Code-Nodes aus stacks/13-n8n/workflows/inventar.json mit nachgebauten n8n-Variablen aus.
// Alle Rechnungen hier sind erfunden. Aufruf: scripts/tests/inventar.sh
import fs from 'node:fs';

const wf = JSON.parse(fs.readFileSync('stacks/13-n8n/workflows/inventar.json', 'utf8'));
const node = name => wf.nodes.find(n => n.name === name);
const cfg = Object.fromEntries(node('Config').parameters.assignments.assignments.map(a => [a.name, a.value]));
let fail = 0;
const check = (name, ok, info) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}`); if (!ok) { fail = 1; console.log(JSON.stringify(info, null, 1)); } };

function run(name, nodes, input, statisch = {}) {
  const wrap = items => ({ first: () => items[0], all: () => items });
  const $ = n => wrap(nodes[n].map(json => ({ json })));
  const fn = new Function('$', '$input', '$getWorkflowStaticData', 'Buffer', node(name).parameters.jsCode);
  return fn($, wrap(input.map(json => ({ json }))), () => statisch, Buffer);
}
check('Testlauf ist in der Vorlage an', cfg.testlauf === true, cfg);
const C = { ...cfg, testlauf: false, maxProLauf: 2 };

// Auswählen
const export_ = 'HB.import_ref,HB.name\npaperless-5-1,Lampe\n,Küche\n';
const docs = { results: [9, 8, 7, 5].map(id => ({ id })) };
let r = run('Auswählen', { Config: [C], Rechnungen: [docs] }, [{ data: export_ }], { gelesen: { 8: 1 } });
check('schon in Homebox oder schon gelesen: übersprungen', r.map(i => i.json.id).join() === '9,7' && r[0].json.rest === 0, r);
r = run('Auswählen', { Config: [{ ...C, maxProLauf: 1 }], Rechnungen: [docs] }, [{ data: export_ }]);
check('maxProLauf, Rest gezählt', r.length === 1 && r[0].json.rest === 2, r);
r = run('Auswählen', { Config: [C], Rechnungen: [docs] }, [{ error: { status: 401 } }]);
check('abgelaufener API-Key: Abbruch mit Hinweis', r.length === 1 && r[0].json.abbruch.includes('API-Key'), r);
r = run('Auswählen', { Config: [C], Rechnungen: [docs] }, [{ data: '<html>Login</html>' }]);
check('Homebox antwortet mit etwas anderem: Abbruch', !!r[0].json.abbruch, r);
r = run('Auswählen', { Config: [{ ...C, testlauf: true }], Rechnungen: [docs] }, [{ error: {} }]);
check('Testlauf geht ohne Homebox', r[0].json.id === 9, r);

// Anfrage
r = run('Anfrage', { Config: [C] }, [{ id: 1, title: 'T', content: 'x'.repeat(30000) }]);
check('Anfrage: Prompt, Schema, gekürzter Text', r[0].json.payload.messages[0].content.includes('Hausinventar')
  && r[0].json.payload.format.properties.gegenstaende && r[0].json.payload.messages[1].content.length < cfg.maxZeichen + 100, r);

// Auswerten
const g = o => ({ name: 'Ding', kategorie: 'Elektronik', hersteller: '', modell: '', seriennummer: '', menge: 1, einzelpreis: 100, ...o });
const antwort = (gegenstaende, o = {}) => ({ message: { content: JSON.stringify({ haendler: 'Beispielmarkt', kaufdatum: '2026-11-02', gegenstaende, ...o }) } });
const Felder = [{ results: [{ id: 1, name: 'Betrag' }, { id: 2, name: 'Garantie bis' }] }];
const doc = (id, content, o = {}) => ({ id, title: `Rechnung ${id}`, created: '2026-11-01', content, custom_fields: [], ...o });
const werte = (d, a) => run('Auswerten', { Config: [C], Dokument: d, Felder, 'Auswählen': d.map(x => ({ id: x.id, rest: 0 })) }, a)[0];

let a = werte([doc(1, 'Fernseher 1.299,00 EUR S/N AB 12-345X Kabel 9,99 Stuhl 4 x 80,00 = 320,00',
  { custom_fields: [{ field: 1, value: 'EUR1628.99' }, { field: 2, value: '2028-11-02' }] })],
[antwort([g({ name: 'Fernseher', einzelpreis: 1299, seriennummer: 'AB12345X' }), g({ name: 'Kabel', einzelpreis: 9.99 }), g({ name: 'Stuhl', menge: 4, einzelpreis: 80 })])]);
let e = a.json.eintraege;
check('Preis mit Tausenderpunkt gefunden, Seriennummer trotz Leerzeichen', e[0].preis === 1299 && !e[0].hinweise.length && e[0].seriennummer === 'AB12345X', e);
check('unter Mindestpreis fällt weg', e.length === 2 && e[1].name === 'Stuhl' && e[1].menge === 4, e);
check('Garantie und Link übernommen', e[0].garantie === '2028-11-02' && e[0].url.endsWith('/documents/1/details'), e[0]);
check('Schreiben an', a.json.schreiben === true, a.json);

a = werte([doc(2, 'Bohrmaschine 149,00 EUR', { custom_fields: [{ field: 1, value: 'EUR149.00' }] })],
  [antwort([g({ einzelpreis: 194, seriennummer: 'ERFUNDEN1' }), g({ name: 'Ohne', einzelpreis: null })], { kaufdatum: '2099-01-01' })]);
e = a.json.eintraege;
check('erfundener Preis: ein Eintrag „von Hand prüfen“ mit den vermuteten Namen', e.length === 1 && e[0].preis === null
  && e[0].name === 'Beleg von Hand prüfen: Rechnung 2' && e[0].hinweise[1].includes('Ding, Ohne'), e);
check('Kaufdatum in der Zukunft: Datum aus Paperless', e[0].kaufdatum === '2026-11-01', e);
a = werte([doc(27, 'Lampe')], [antwort([g({ einzelpreis: null, seriennummer: 'ERFUNDEN1' })])]);
check('erfundene Seriennummer fällt weg', a.json.eintraege[0].seriennummer === '', a.json);
check('ohne Preis: bleibt drin, markiert', a.json.eintraege[0].name === 'Ding' && a.json.eintraege[0].hinweise.join() === 'kein Preis gefunden', a.json);

a = werte([doc(3, 'Regal "Ölbild", 99,-')], [antwort([g({ name: 'Regal "Öl", groß\nneu', einzelpreis: 99, kategorie: 'Quatsch' })])]);
const csv = Buffer.from(a.binary.csv.data, 'base64').toString('utf8');
check('CSV: Anführungszeichen verdoppelt, Umbruch weg, Preis 99,- erkannt', csv.includes('"Regal ""Öl"", groß neu"') && csv.trim().split('\n').length === 2
  && !csv.includes('Prüfen'), csv);
check('unbekannte Kategorie: letzte der Liste', a.json.eintraege[0].kategorie === 'Sonstiges', a.json);

a = werte([doc(20, 'Jacke 178,10 zzgl. MwSt 33,84 gesamt 211,94'), doc(21, 'Bohrer 100,00 Säge 60,00', { custom_fields: [{ field: 1, value: 'EUR190.40' }] })],
  [antwort([g({ einzelpreis: 178.1 })]), antwort([g({}), g({ einzelpreis: 60 })])]);
check('Nettopreis umgerechnet (Bruttopreis im Text oder Summe = Betrag), ohne Hinweis', a.json.eintraege.map(x => x.preis).join() === '211.94,119,71.4'
  && a.json.eintraege.every(x => x.netto && !x.hinweise.length), a.json);
a = werte([doc(22, 'Radio 119,00 enthaltene MwSt 19,00 netto 100,00', { custom_fields: [{ field: 1, value: 'EUR119.00' }] })], [antwort([g({ einzelpreis: 119 })])]);
check('Bruttopreis bleibt', a.json.eintraege[0].preis === 119 && a.json.eintraege[0].netto === null, a.json);
a = werte([doc(23, 'Plan Max 180,00 0,00 Nov 30 – Dec 30, 2026')], [antwort([g({ einzelpreis: 180 }), g({ art: 'Abo oder Software' }), g({ name: 'Cloud Abo', einzelpreis: 180 }), g({ einzelpreis: 0 })])]);
check('Abos fallen weg oder werden markiert, Kostenloses markiert', a.json.eintraege.length === 3 && a.json.eintraege[0].hinweise.join() === 'vielleicht ein Abo'
  && a.json.eintraege[2].hinweise[0].includes('kostenlos'), a.json);

a = werte([doc(24, 'Uhr 145.000 489,00'), doc(25, 'Lampen 2 149,00 Sofa 1 299,00', { custom_fields: [{ field: 1, value: 'EUR149.00' }] }), doc(26, 'Kopfhörer Premium 199,00')],
  [antwort([g({ einzelpreis: 489 })]), antwort([g({ einzelpreis: 149 }), g({ einzelpreis: 1299 })]), antwort([g({ name: 'Kopfhörer Premium', einzelpreis: 199 })])]);
check('Zahlen nebeneinander, Tausender mit Leerzeichen, Summe über Rechnungsbetrag', a.json.eintraege.slice(0, 3).map(x => x.preis).join() === '489,149,1299'
  && !a.json.eintraege[0].hinweise.length && a.json.eintraege[1].hinweise[0].startsWith('Summe'), a.json);
check('Produktname mit „Premium“ bleibt, markiert', a.json.eintraege[3].hinweise.join() === 'vielleicht ein Abo', a.json);

a = werte([doc(4, 'x'), doc(5, 'x'), doc(6, 'x')], [{ error: { code: 'ECONNREFUSED' } }, { message: { content: '{"kaputt' } }, antwort([])]);
check('Fehler und leere Rechnung getrennt', a.json.fehler.map(f => f.id + ':' + f.antwort).join() === '4:false,5:true' && a.json.gelesen.join() === '6' && !a.json.schreiben, a.json);

// Nachricht
const melden = (json, input = {}, statisch = {}, config = C) =>
  run('Nachricht bauen', { Config: [config], 'Auswählen': [{ id: 1 }], Auswerten: [{ rest: 0, eintraege: [], gelesen: [], fehler: [], schreiben: false, ...json }] }, [input], statisch);
const E = { name: 'A <b>', menge: 2, preis: 100, url: 'https://x/1', hinweise: [] };
let s = {};
r = melden({ eintraege: [E], gelesen: [1], schreiben: true, rest: 3 }, {}, s);
check('Nachricht: Summe, HTML maskiert, Rest, gemerkt', /200,00/.test(r[0].json.text) && r[0].json.text.includes('A &lt;b&gt;') && r[0].json.text.includes('Noch 3') && s.gelesen[1], r);
s = {};
r = melden({ eintraege: [E], gelesen: [1], schreiben: true }, { error: { message: 'x' } }, s);
check('Import gescheitert: Warnung, nichts gemerkt', r[0].json.text.includes('nicht angenommen') && !s.gelesen, { r, s });
s = {};
r = melden({ eintraege: [E], gelesen: [1] }, {}, s, { ...C, testlauf: true });
check('Testlauf: Nachricht, nichts gemerkt', r[0].json.text.includes('Testlauf') && !s.gelesen, { r, s });
check('nichts gefunden: keine Nachricht', melden({ gelesen: [1] }).length === 0);
s = {};
for (let i = 0; i < 5; i++) r = melden({ fehler: [{ id: 7, titel: 'K', antwort: false }] }, {}, s);
check('Mac Studio aus: Hinweis, nie aufgegeben', r[0].json.text.includes('Keine Antwort') && !Object.keys(s.gelesen).length, { r, s });
s = {};
const n = [1, 2, 3].map(() => melden({ fehler: [{ id: 7, titel: 'K', antwort: true }] }, {}, s).length);
check('unlesbare Rechnung: nach drei Versuchen einmal melden', n.join() === '0,0,1' && s.gelesen[7], { n, s });
r = melden({ eintraege: Array(80).fill({ ...E, name: 'N'.repeat(150) }), gelesen: [1], schreiben: true });
check('lange Liste passt in eine Telegram-Nachricht', r[0].json.text.length < 4096 && r[0].json.text.includes('weitere'), r[0].json.text.length);

process.exit(fail);
