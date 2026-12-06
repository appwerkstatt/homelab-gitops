// Welcher Monat? Standard: der Vormonat (Bericht läuft am 1.). berichtMonat = "2026-11" erzwingt einen Monat.
const cfg = $('Config').first().json;
const liste = s => String(s || '').split(',').map(x => x.trim()).filter(Boolean);
const monat = /^\d{4}-\d{2}$/.test(String(cfg.berichtMonat || '').trim())
  ? `${cfg.berichtMonat.trim()}-01`
  : $now.setZone(cfg.timezone).startOf('month').minus({ months: 1 }).toFormat('yyyy-MM-dd');
return [{ json: { c: {
  monat, tz: cfg.timezone, umlage_auto: cfg.umlageAuto, umlage_arten: liste(cfg.umlageArten),
  fix_arten: liste(cfg.fixArten), satz_monate: cfg.satzMonate, mindest_km: cfg.mindestKm,
  ersatz_satz: cfg.ersatzSatz, papa: liste(cfg.papa)[0],
  familie: liste(cfg.familie)[0], kinder: liste(cfg.personen),
} } }];
