// Welche Rechnungen sind neu? Erledigt ist, was schon einen Eintrag in Homebox hat (HB.import_ref = paperless-<Dokument>-<Zeile>)
// oder was ein früherer Lauf schon gelesen hat (Static Data, auch Rechnungen ohne Gegenstand). So kommt ein in Homebox
// gelöschter Eintrag nicht wieder.
const cfg = $('Config').first().json;
const docs = $('Rechnungen').first().json;
const hb = $input.first().json;
const status = hb.error ? Number(hb.error.status || hb.error.httpCode || hb.error.statusCode) || 0 : 200;
if (hb.error || !/HB\.import_ref/.test(String(hb.data))) {
  const grund = status === 401
    ? 'Der API-Key ist abgelaufen oder falsch. Neuen Key in Homebox anlegen und ins n8n-Credential „Homebox“ eintragen.'
    : 'Homebox antwortet nicht wie erwartet.';
  // Zum Testen ohne Homebox: testlauf = true
  if (!cfg.testlauf) return [{ json: { abbruch: `Homebox-Export fehlgeschlagen. ${grund}` } }];
}
const inHomebox = new Set([...String(hb.data || '').matchAll(/paperless-(\d+)-\d+/g)].map(m => Number(m[1])));
const gelesen = $getWorkflowStaticData('global').gelesen || {};
const neu = (docs.results || []).filter(d => !inHomebox.has(d.id) && !gelesen[d.id]);
return neu.slice(0, cfg.maxProLauf).map(d => ({ json: { id: d.id, rest: Math.max(0, neu.length - cfg.maxProLauf) } }));
