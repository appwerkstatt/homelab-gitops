// Home-Assistant-Verlauf -> km-Stand zu Beginn und Ende der Fahrt. Der erste Eintrag ist der Stand, der zur
// Startzeit galt, der letzte der neueste bis Ende + warteMinuten. unknown/unavailable zählen nicht.
const cfg = $('Config').first().json;
const f = $('Wartende Mini-Fahrten').item.json;
let reihe = [];
try { reihe = (JSON.parse($json.data || '[]')[0]) || []; } catch (e) { reihe = []; }
const werte = reihe.map(s => Number(s.state)).filter(v => Number.isFinite(v) && v > 0);
const start = werte.length ? werte[0] : null;
const ende = werte.length ? werte[werte.length - 1] : null;
return { json: { id: f.id, start, ende, max: cfg.maxKmProFahrt } };
