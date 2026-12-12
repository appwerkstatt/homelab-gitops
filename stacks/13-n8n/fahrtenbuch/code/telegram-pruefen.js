// Beleg per Telegram an den Bot (nur aus dem Admin-Chat, siehe Trigger): Foto oder PDF mit Bildunterschrift
// "Polo Versicherung 650,40" (Reihenfolge egal, optional eine Person: "Mini Laden 12,50 Cara").
// Ohne Person zahlt Papa. Auch Text ohne Beleg geht ("Polo Steuer 120").
const cfg = $('Config').first().json;
const item = $('Telegram-Beleg').first();
const msg = item.json.message || {};
const text = String(msg.caption ?? msg.text ?? '').trim();
const liste = s => String(s || '').split(',').map(x => x.trim()).filter(Boolean);
const finde = (wort, namen) => namen.find(n => n.toLowerCase() === String(wort || '').toLowerCase());
const autos = liste(cfg.autos).map(a => a.split(':')[0].trim());
const arten = liste(cfg.kostenarten);
const leute = liste(cfg.personen).concat(liste(cfg.papa));
const HILFE = 'Format: Beleg schicken mit Text „Polo Versicherung 650,40“ (Auto, Art, Betrag; optional Person).\n' +
  `Autos: ${autos.join(', ')}. Arten: ${arten.join(', ')}.`;

if (!text || text.startsWith('/')) {
  return [{ json: { gueltig: false, chatId: msg.chat?.id, text: text === '/start' || text === '/hilfe' ? HILFE : `❓ ${HILFE}` } }];
}
let auto = null, art = null, person = null, betrag = null;
const rest = [];
for (const wort of text.split(/\s+/)) {
  const w = wort.replace(/[€:]/g, '');
  if (!auto && finde(w, autos)) auto = finde(w, autos);
  else if (!art && finde(w, arten)) art = finde(w, arten);
  else if (!person && finde(w, leute)) person = finde(w, leute);
  else if (/^\d{1,3}(\.\d{3})*(,\d{1,2})?$|^\d+([.,]\d{1,2})?$/.test(w)) {
    let s = w;
    if (/^\d{1,3}(\.\d{3})+(,\d+)?$/.test(s)) s = s.replace(/\./g, '');
    betrag = Number(s.replace(',', '.'));
  } else if (w) rest.push(wort);
}
person ||= liste(cfg.papa)[0];
const fehlt = [!auto && 'Auto', !art && 'Art', betrag === null && 'Betrag'].filter(Boolean);
if (fehlt.length) return [{ json: { gueltig: false, chatId: msg.chat?.id, text: `❌ ${fehlt.join(', ')} fehlt.\n${HILFE}` } }];
if (betrag > cfg.maxBetrag) {
  return [{ json: { gueltig: false, chatId: msg.chat?.id, text: `❌ ${betrag} € ist mehr als maxBetrag (${cfg.maxBetrag} €).` } }];
}
const binKey = Object.keys(item.binary || {})[0];
const heute = $now.setZone(cfg.timezone).toFormat('yyyy-MM-dd');
const out = { json: {
  gueltig: true, chatId: msg.chat?.id, beleg: !!binKey,
  titel: `${art} ${auto} ${heute} (${person})`,
  payload: { person, auto, art, betrag, notiz: rest.join(' ').slice(0, 300) || null },
} };
if (binKey) out.binary = { beleg: item.binary[binKey] };
return [out];
