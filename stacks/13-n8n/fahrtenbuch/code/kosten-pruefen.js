// "Kosten erfassen" prüfen: Person, Auto, Art aus der Config, Betrag "12,50" oder "12.50", optional Liter, km-Stand,
// Notiz und ein Foto/PDF vom Beleg (beliebiges Datei-Feld im Formular; geht nach Paperless).
const cfg = $('Config').first().json;
const item = $('Kosten-Webhook').first();
const body = item.json.body || {};
const liste = s => String(s || '').split(',').map(x => x.trim()).filter(Boolean);
const finde = (wert, namen) => namen.find(n => n.toLowerCase() === String(wert || '').trim().toLowerCase());
const zahl = v => {
  if (v === undefined || v === null || String(v).trim() === '') return null;
  let s = String(v).replace(/\s|€|eur|km|l$/gi, '');
  if (/^\d{1,3}(\.\d{3})+(,\d+)?$/.test(s)) s = s.replace(/\./g, '');
  s = s.replace(',', '.');
  return /^\d+(\.\d+)?$/.test(s) ? Number(s) : NaN;
};
const person = finde(body.person, liste(cfg.personen).concat(liste(cfg.papa)));
const auto = finde(body.auto, liste(cfg.autos).map(a => a.split(':')[0].trim()));
const art = finde(body.art, liste(cfg.kostenarten));
const betrag = zahl(body.betrag), liter = zahl(body.liter), kmStand = zahl(body.km_stand ?? body.km);
let fehler = null;
if (!person) fehler = `Unbekannte Person "${body.person ?? ''}"`;
else if (!auto) fehler = `Unbekanntes Auto "${body.auto ?? ''}"`;
else if (!art) fehler = `Unbekannte Art "${body.art ?? ''}". Erlaubt: ${cfg.kostenarten}`;
else if (betrag === null || Number.isNaN(betrag)) fehler = `"${body.betrag ?? ''}" ist kein Betrag`;
else if (betrag > cfg.maxBetrag) fehler = `${betrag} € ist mehr als ${cfg.maxBetrag} €. Tippfehler? Sonst bitte Papa fragen.`;
else if (Number.isNaN(liter) || Number.isNaN(kmStand)) fehler = 'Liter und km-Stand bitte als Zahl';
if (fehler) return [{ json: { gueltig: false, text: `❌ ${fehler}` } }];

const binKey = Object.keys(item.binary || {})[0];
const heute = $now.setZone(cfg.timezone).toFormat('yyyy-MM-dd');
const out = {
  json: {
    gueltig: true,
    beleg: !!binKey,
    titel: `${art} ${auto} ${heute} (${person})`,
    payload: { person, auto, art, betrag, liter, km_stand: kmStand, notiz: String(body.notiz || '').slice(0, 300) || null },
  },
};
if (binKey) out.binary = { beleg: item.binary[binKey] };
return [out];
