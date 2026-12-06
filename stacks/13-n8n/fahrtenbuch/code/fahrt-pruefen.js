// Meldung aus dem Kurzbefehl prüfen: Person und Auto müssen in der Config stehen (Groß-/Kleinschreibung egal),
// ereignis start|ende, km als Zahl (Komma oder Punkt, Tausenderpunkte erlaubt). Die Rechenlogik steht in Postgres
// (fahrtenbuch.melden, stacks/13-n8n/fahrtenbuch/schema.sql).
const cfg = $('Config').first().json;
const body = $('Fahrt-Webhook').first().json.body || {};
const liste = s => String(s || '').split(',').map(x => x.trim()).filter(Boolean);
const finde = (wert, namen) => namen.find(n => n.toLowerCase() === String(wert || '').trim().toLowerCase());
const autos = Object.fromEntries(liste(cfg.autos).map(a => a.split(':').map(x => x.trim())));
const zahl = v => {
  if (v === undefined || v === null || String(v).trim() === '') return null;
  let s = String(v).replace(/\s|km/gi, '');
  if (/^\d{1,3}(\.\d{3})+(,\d+)?$/.test(s)) s = s.replace(/\./g, '');   // 12.345 oder 12.345,6
  s = s.replace(',', '.');
  return /^\d+(\.\d+)?$/.test(s) ? Number(s) : NaN;
};
const person = finde(body.person, liste(cfg.personen).concat(liste(cfg.familie)));
const auto = finde(body.auto, Object.keys(autos));
const ereignis = String(body.ereignis || '').trim().toLowerCase();
const km = zahl(body.km);
// Position (optional): lat/lon einzeln oder "53.34, 9.98" in ort; Kurzbefehle liefert Punkt oder Komma
const koord = v => { const x = Number(String(v ?? '').trim().replace(',', '.')); return String(v ?? '').trim() !== '' && Number.isFinite(x) ? x : null; };
let lat = koord(body.lat), lon = koord(body.lon);
if ((lat === null || lon === null) && body.ort) {
  const m = String(body.ort).match(/(-?\d+[.,]\d+)\s*[,;\s]\s*(-?\d+[.,]\d+)/);
  if (m) { lat = koord(m[1]); lon = koord(m[2]); }
}
if (lat === null || lon === null || Math.abs(lat) > 90 || Math.abs(lon) > 180) { lat = null; lon = null; }
let fehler = null;
if (!person) fehler = `Unbekannte Person "${body.person ?? ''}". Erlaubt: ${cfg.personen}`;
else if (!auto) fehler = `Unbekanntes Auto "${body.auto ?? ''}". Erlaubt: ${Object.keys(autos).join(', ')}`;
else if (!['start', 'ende'].includes(ereignis)) fehler = 'ereignis muss start oder ende sein';
else if (Number.isNaN(km)) fehler = `"${body.km}" ist kein Kilometerstand`;
if (fehler) return [{ json: { gueltig: false, text: `❌ ${fehler}` } }];
return [{ json: { gueltig: true, payload: {
  person, auto, ereignis, km, lat, lon, modus: autos[auto] || 'eingabe', max_km: cfg.maxKmProFahrt, tz: cfg.timezone,
  familie: liste(cfg.familie)[0],
} } }];
