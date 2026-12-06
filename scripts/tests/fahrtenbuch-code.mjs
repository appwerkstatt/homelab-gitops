// Führt die Code-Nodes aus stacks/13-n8n/workflows/fahrtenbuch.json mit nachgebauten n8n-Variablen aus
// ($, $input, $json, $now). Aufruf aus scripts/tests/fahrtenbuch.sh: node fahrtenbuch-code.mjs <bericht.json>
import fs from 'node:fs';

const wf = JSON.parse(fs.readFileSync('stacks/13-n8n/workflows/fahrtenbuch.json', 'utf8'));
const node = name => wf.nodes.find(n => n.name === name);
const cfg = Object.fromEntries(node('Config').parameters.assignments.assignments.map(a => [a.name, a.value]));
cfg.personen = 'Tom, Anna';
cfg.adminChatId = '42';
let fail = 0;
const check = (name, ok, info) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}`); if (!ok) { fail = 1; console.log(info); } };

// Mini-$now: nur was die Code-Nodes benutzen
const now = d => ({
  setZone: () => now(d), startOf: () => now(new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1))),
  minus: ({ months }) => now(new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() - months, d.getUTCDate()))),
  toFormat: () => d.toISOString().slice(0, 10),
});

function run(name, nodes, input = [], json = {}) {
  const $ = n => ({ first: () => nodes[n], item: nodes[n], isExecuted: n in nodes });
  const fn = new Function('$', '$input', '$json', '$now', node(name).parameters.jsCode);
  return fn($, { first: () => input[0], all: () => input }, json, now(new Date('2026-12-01T07:30:00Z')));
}
const C = { json: cfg };

let r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'tom', auto: 'POLO', ereignis: 'Ende', km: '12.345' } } } });
check('Fahrt: Namen normalisiert, km mit Tausenderpunkt', r[0].json.gueltig && r[0].json.payload.person === 'Tom'
  && r[0].json.payload.auto === 'Polo' && r[0].json.payload.km === 12345 && r[0].json.payload.modus === 'eingabe', r);
r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'Anna', auto: 'mini', ereignis: 'start' } } } });
check('Fahrt: Mini automatisch, km null', r[0].json.payload.modus === 'automatisch' && r[0].json.payload.km === null, r);
check('Fahrt: ohne Position lat/lon null', r[0].json.payload.lat === null && r[0].json.payload.lon === null, r);
r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'Anna', auto: 'Polo', ereignis: 'start', lat: '53,3459', lon: '9.9866' } } } });
check('Fahrt: Position mit Komma', r[0].json.payload.lat === 53.3459 && r[0].json.payload.lon === 9.9866, r);
r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'Anna', auto: 'Polo', ereignis: 'start', ort: '53.3459, 9.9866' } } } });
check('Fahrt: Position als ort-Text', r[0].json.payload.lat === 53.3459 && r[0].json.payload.lon === 9.9866, r);
r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'familie', auto: 'Polo', ereignis: 'ende', km: '9050' } } } });
check('Fahrt: Familie erlaubt, familie im Payload', r[0].json.gueltig && r[0].json.payload.person === 'Familie' && r[0].json.payload.familie === 'Familie', r);
r = run('Berichtsmonat', { Config: C });
check('Bericht: Kinder und Familie an SQL', JSON.stringify(r[0].json.c.kinder) === '["Tom","Anna"]' && r[0].json.c.familie === 'Familie', r);
r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'Max', auto: 'Polo', ereignis: 'ende' } } } });
check('Fahrt: unbekannte Person abgelehnt', !r[0].json.gueltig && r[0].json.text.includes('Unbekannte Person'), r);
r = run('Fahrt prüfen', { Config: C, 'Fahrt-Webhook': { json: { body: { person: 'Tom', auto: 'Polo', ereignis: 'ende', km: 'abc' } } } });
check('Fahrt: km keine Zahl abgelehnt', !r[0].json.gueltig, r);

const bin = { data: 'x', mimeType: 'image/jpeg', fileName: 'IMG.jpg' };
r = run('Kosten prüfen', { Config: C, 'Kosten-Webhook': { json: { body: { person: 'Anna', auto: 'polo', art: 'tanken', betrag: '61,37 €', liter: '38,2' } }, binary: { file0: bin } } });
check('Kosten: Betrag mit Komma, Beleg erkannt', r[0].json.gueltig && r[0].json.payload.betrag === 61.37
  && r[0].json.payload.liter === 38.2 && r[0].json.beleg && r[0].binary.beleg === bin && r[0].json.titel.startsWith('Tanken Polo'), r);
r = run('Kosten prüfen', { Config: C, 'Kosten-Webhook': { json: { body: { person: 'Papa', auto: 'Polo', art: 'Versicherung', betrag: '1.250,00' } } } });
check('Kosten: Papa darf Kosten erfassen, 1.250,00', r[0].json.gueltig && r[0].json.payload.betrag === 1250 && !r[0].json.beleg, r);
r = run('Kosten prüfen', { Config: C, 'Kosten-Webhook': { json: { body: { person: 'Anna', auto: 'Polo', art: 'Tanken', betrag: '9000' } } } });
check('Kosten: über maxBetrag abgelehnt', !r[0].json.gueltig, r);

r = run('Beleg merken', { 'Kosten prüfen': { json: { payload: { betrag: 1 }, beleg: true } } }, [{ json: { data: '"0f1e2d3c-1111-4222-8333-444455556666"' } }]);
check('Beleg: Task-ID übernommen', r[0].json.belegOk && r[0].json.payload.beleg === '0f1e2d3c-1111-4222-8333-444455556666', r);
r = run('Beleg merken', { 'Kosten prüfen': { json: { payload: { betrag: 1 }, beleg: true } } }, [{ json: { error: { message: '403' } } }]);
check('Beleg: Fehler -> Kosten trotzdem', !r[0].json.belegOk && r[0].json.payload.beleg === null, r);

const ha = JSON.stringify([[{ state: '20500.0' }, { state: 'unavailable' }, { state: '20512' }, { state: '20519.5' }]]);
r = run('km bestimmen', { Config: C, 'Wartende Mini-Fahrten': { json: { id: 7 } } }, [], { data: ha });
check('Mini: erster/letzter gültiger Stand', r.json.id === 7 && r.json.start === 20500 && r.json.ende === 20519.5, r);
r = run('km bestimmen', { Config: C, 'Wartende Mini-Fahrten': { json: { id: 7 } } }, [], { error: 'ECONNREFUSED' });
check('Mini: HA nicht erreichbar -> null', r.json.start === null && r.json.ende === null, r);

r = run('Berichtsmonat', { Config: C });
check('Bericht: Vormonat', r[0].json.c.monat === '2026-11-01' && r[0].json.c.umlage_arten.includes('Tanken'), r);

const tg = (caption, binary) => run('Telegram prüfen', { Config: C, 'Telegram-Beleg': { json: { message: { chat: { id: 42 }, caption } }, binary } });
r = tg('Polo Versicherung 650,40', { data: bin });
check('Telegram: Fixkosten mit Beleg, Papa zahlt', r[0].json.gueltig && r[0].json.payload.person === 'Papa'
  && r[0].json.payload.auto === 'Polo' && r[0].json.payload.art === 'Versicherung' && r[0].json.payload.betrag === 650.4
  && r[0].binary.beleg === bin && r[0].json.chatId === 42, r);
r = tg('1.234,50 € steuer mini anna Jahresbescheid');
check('Telegram: Reihenfolge egal, Person, Notiz, ohne Beleg', r[0].json.gueltig && r[0].json.payload.betrag === 1234.5
  && r[0].json.payload.art === 'Steuer' && r[0].json.payload.person === 'Anna' && r[0].json.payload.notiz === 'Jahresbescheid' && !r[0].json.beleg, r);
r = tg('Versicherung 650', { data: bin });
check('Telegram: Auto fehlt -> Hilfe', !r[0].json.gueltig && r[0].json.text.includes('Auto fehlt') && r[0].json.chatId === 42, r);
r = run('Telegram prüfen', { Config: C, 'Telegram-Beleg': { json: { message: { chat: { id: 42 }, text: '/start' } } } });
check('Telegram: /start zeigt Format', !r[0].json.gueltig && r[0].json.text.startsWith('Format'), r);
r = run('Beleg merken', { 'Telegram prüfen': { json: { payload: { betrag: 1 }, beleg: true, chatId: 42 } }, 'Kosten prüfen': {} }, [{ json: { data: '0f1e2d3c-1111-4222-8333-444455556666' } }]);
check('Beleg: Telegram-Weg behält chatId', r[0].json.belegOk && r[0].json.chatId === 42, r);

const bericht = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
r = run('Bericht bauen', { Config: { json: { ...cfg, papa: 'Christian', fixkostenProJahr: 'Polo Versicherung=600; Polo Steuer=120' } } }, [{ json: { r: bericht } }]);
const t = r[0].json.text;
for (const s of ['Fahrtenbuch November 2026', '0,956 €/km', '<b>Anna</b>: 207 km', 'zahlt 138,21 € an Christian',
  'zahlt 21,54 € an Christian', 'bekommt 29,05 € für 30 km', 'Versicherung 50,00 €/Monat', 'Versicherung 600,00 € in 12 Monaten (≈ 50,00 €/Monat)', 'Zu prüfen (3)', 'wirklich etwa']) {
  check(`Bericht enthält "${s}"`, t.includes(s), t);
}
check('Bericht unter 4096 Zeichen (Telegram)', t.length < 4096, t.length);
if (process.env.ZEIGEN) console.log(t);
process.exit(fail);
