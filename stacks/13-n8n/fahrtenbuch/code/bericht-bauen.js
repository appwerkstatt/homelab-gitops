// Monatsbericht für Telegram (HTML). Zahlen aus fahrtenbuch.bericht(): Satz pro km, je Kind km, Anteil, bezahlt
// und Saldo, Papas Mini-Anteil, Kosten des Monats, Fixkosten (zahlt Papa) und Fahrten, die Papa prüfen sollte.
const cfg = $('Config').first().json;
const r = $input.first().json.r;
const esc = s => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const n = v => Number(v || 0);
const eur = v => n(v).toLocaleString('de-DE', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + ' €';
const km = v => Math.round(n(v)).toLocaleString('de-DE') + ' km';
const MONATE = ['Januar', 'Februar', 'März', 'April', 'Mai', 'Juni', 'Juli', 'August', 'September', 'Oktober',
  'November', 'Dezember'];
const [jahr, mon] = r.monat.split('-').map(Number);
const monatsname = `${MONATE[mon - 1]} ${jahr}`;
const umlageAuto = cfg.umlageAuto;
const papa = String(cfg.papa || 'Papa').split(',')[0].trim();
const satzText = n(r.satz).toLocaleString('de-DE', { minimumFractionDigits: 2, maximumFractionDigits: 3 }) + ' €/km';

// Fixkosten pro Jahr aus der Config: "Polo Versicherung=650; Polo Steuer=110; Mini Versicherung=800"
const fixJahr = String(cfg.fixkostenProJahr || '').split(';').map(s => s.trim()).filter(Boolean).map(s => {
  const [name, wert] = s.split('=').map(x => x.trim());
  const [auto, ...rest] = name.split(/\s+/);
  return { auto, art: rest.join(' ') || 'Fixkosten', jahr: Number(String(wert).replace(',', '.')) || 0 };
}).filter(f => f.jahr > 0);

const z = [];
z.push(`🚗 <b>Fahrtenbuch ${monatsname}</b>`);
z.push(r.satz_quelle === 'berechnet'
  ? `Satz: <b>${satzText}</b> (${esc(umlageAuto)}: ${cfg.umlageArten} seit ${r.satz_von.split('-').reverse().join('.')}: ` +
    `${eur(r.satz_kosten)} / ${km(r.satz_km)})`
  : `Satz: <b>${satzText}</b> (fester Ersatzsatz, bisher zu wenig ${esc(umlageAuto)}-km oder -Kosten)`);
z.push('');

if (!r.personen.length) z.push('Keine Fahrten und keine Kosten in diesem Monat.');
for (const p of r.personen) {
  const ges = n(p.km_umlage) + n(p.km_andere);
  const teile = [`${esc(umlageAuto)} ${km(p.km_umlage)}`];
  if (n(p.km_andere)) teile.push(`andere ${km(p.km_andere)}`);
  if (n(p.km_familie)) teile.push(`davon Familienfahrten ${km(p.km_familie)}`);
  z.push(`👤 <b>${esc(p.person)}</b>: ${km(ges)} (${teile.join(', ')}), ${p.fahrten} Fahrten`);
  const bez = n(p.bezahlt_umlage) + n(p.bezahlt_papa_kosten);
  const s = n(p.saldo);
  const ergebnis = Math.abs(s) < 0.005 ? 'quitt'
    : s < 0 ? `<b>zahlt ${eur(-s)} an ${esc(papa)}</b>` : `<b>bekommt ${eur(s)} von ${esc(papa)}</b>`;
  z.push(`   Anteil ${eur(p.anteil)}${bez ? `, schon bezahlt ${eur(bez)}` : ''} → ${ergebnis}`);
}
if (n(r.km_andere_kinder)) {
  z.push(`👨 <b>${esc(papa)}</b>: bekommt ${eur(r.papa_anteil_andere)} für ${km(r.km_andere_kinder)} der Kinder ` +
    `mit den anderen Autos (die zahlt ${esc(papa)} ganz).`);
}

const nachAuto = {};
for (const k of r.kosten_monat) (nachAuto[k.auto] ||= []).push(k);
z.push('', `<b>Kosten im ${MONATE[mon - 1]}</b>`);
if (!r.kosten_monat.length) z.push('keine erfasst');
for (const [auto, liste] of Object.entries(nachAuto)) {
  z.push(`${esc(auto)}: ` + liste.map(k => `${esc(k.art)} ${eur(k.betrag)}` +
    (k.anzahl > 1 ? ` (${k.anzahl}×)` : '') + ` – ${esc(k.person)}${k.fix ? ' 🔒' : ''}`).join(', '));
}

// Fixkosten: zahlt Papa, nur zur Transparenz
const autosFix = [...new Set(fixJahr.map(f => f.auto).concat(r.kosten_12m.filter(k => k.fix).map(k => k.auto)))];
if (autosFix.length) {
  z.push('', `🔒 <b>Fixkosten (zahlt ${esc(papa)})</b>`);
  for (const auto of autosFix) {
    const conf = fixJahr.filter(f => f.auto === auto);
    const teile = conf.map(f => `${esc(f.art)} ${eur(f.jahr / 12)}/Monat`);
    // als Beleg erfasste Fixkosten der letzten satz_monate Monate, je Art, mit Monatsschnitt
    for (const k of r.kosten_12m.filter(k => k.auto === auto && k.fix)) {
      teile.push(`${esc(k.art)} ${eur(k.betrag)} in ${r.satz_monate} Monaten (≈ ${eur(n(k.betrag) / r.satz_monate)}/Monat)`);
    }
    z.push(`${esc(auto)}: ${teile.join(', ')}`);
  }
}
// Was ein km mit dem Umlage-Auto wirklich kostet (inkl. Fixkosten), über denselben Zeitraum wie der Satz
if (r.satz_quelle === 'berechnet' && n(r.satz_km) > 0) {
  const fixZeitraum = fixJahr.filter(f => f.auto === umlageAuto).reduce((a, f) => a + f.jahr, 0) * cfg.satzMonate / 12;
  const alle = r.kosten_12m.filter(k => k.auto === umlageAuto).reduce((a, k) => a + n(k.betrag), 0);
  const wirklich = (alle + fixZeitraum) / n(r.satz_km);
  if (wirklich > n(r.satz) + 0.005) {
    z.push(`Ein ${esc(umlageAuto)}-km kostet inklusive Fixkosten wirklich etwa ` +
      `${wirklich.toLocaleString('de-DE', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} €.`);
  }
}

if (r.pruefen.length) {
  z.push('', `⚠️ <b>Zu prüfen (${r.pruefen.length})</b>`);
  for (const f of r.pruefen.slice(0, 15)) {
    z.push(`#${f.id} ${esc(f.person)}, ${esc(f.auto)}, ${esc(f.zeit)}` + (f.km !== null ? `, ${km(f.km)}` : '') +
      `: ${esc(f.hinweis || (f.status === 'offen' ? 'kein Ende gemeldet' : 'km fehlen'))}`);
  }
  if (r.pruefen.length > 15) z.push(`… und ${r.pruefen.length - 15} weitere`);
}
return [{ json: { text: z.join('\n') } }];
