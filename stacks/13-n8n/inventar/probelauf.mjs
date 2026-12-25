#!/usr/bin/env node
// Probelauf auf dem Mac: liest Rechnungen aus Paperless, fragt Ollama und zeigt, was ins Inventar käme. Schreibt nichts.
// Nutzt dieselben Code-Nodes wie der Workflow, gut zum Ausprobieren von prompt.txt (vorher build-workflow.py laufen lassen).
//   PAPERLESS_TOKEN=$(op read op://AppsFab/homelab-paperless/n8n-api-token) node stacks/13-n8n/inventar/probelauf.mjs 8
//   … probelauf.mjs 123 456      Dokument-IDs statt Anzahl (ab zwei Zahlen)
import fs from 'node:fs';

const wf = JSON.parse(fs.readFileSync(new URL('../workflows/inventar.json', import.meta.url), 'utf8'));
const node = name => wf.nodes.find(n => n.name === name);
const cfg = Object.fromEntries(node('Config').parameters.assignments.assignments.map(a => [a.name, a.value]));
const token = process.env.PAPERLESS_TOKEN;
if (!token) { console.error('PAPERLESS_TOKEN fehlt (Aufruf siehe Dateikopf)'); process.exit(2); }

const wrap = items => ({ first: () => items[0], all: () => items });
const run = (name, nodes, input) => new Function('$', '$input', '$getWorkflowStaticData', node(name).parameters.jsCode)(
  n => wrap(nodes[n].map(json => ({ json }))), wrap(input.map(json => ({ json }))), () => ({}));
const paperless = async pfad => {
  const r = await fetch(cfg.paperlessUrl + pfad, { headers: { Authorization: `Token ${token}` } });
  if (!r.ok) throw new Error(`Paperless ${pfad}: HTTP ${r.status}`);
  return r.json();
};

const args = process.argv.slice(2).map(Number);
const felder = await paperless('/api/custom_fields/?page_size=100');
let ids = args;
if (args.length < 2) {
  const q = encodeURIComponent('["Betrag", "exists", true]');
  const alle = await paperless(`/api/documents/?custom_field_query=${q}&fields=id&ordering=-created&page_size=5000`);
  ids = alle.results.slice(0, args[0] || 5).map(d => d.id);
  console.log(`${alle.results.length} Rechnungen in Paperless, geprüft werden ${ids.length}`);
}
for (const id of ids) {
  const doc = await paperless(`/api/documents/${id}/`);
  const [{ json: { payload } }] = run('Anfrage', { Config: [cfg] }, [doc]);
  const start = Date.now();
  const antwort = await fetch(`${cfg.ollamaUrl}/api/chat`, { method: 'POST', body: JSON.stringify(payload) })
    .then(r => r.json(), error => ({ error: String(error) }));
  const [{ json: a }] = run('Auswerten', { Config: [cfg], Felder: [felder], Dokument: [doc], 'Auswählen': [{ id, rest: 0 }] }, [antwort]);
  console.log(`\n#${id} ${doc.title} (${doc.content.length} Zeichen, ${Math.round((Date.now() - start) / 1000)} s)`);
  if (a.fehler.length) console.log('  FEHLER', JSON.stringify(antwort).slice(0, 300));
  else {
    const roh = JSON.parse(antwort.message.content).gegenstaende.length;
    if (!a.eintraege.length) console.log(`  nichts fürs Inventar (${roh} Zeilen aussortiert)`);
  }
  for (const e of a.eintraege) console.log(`  ${e.menge} × ${e.name} | ${e.preis ?? '?'} €${e.netto ? ` (netto ${e.netto})` : ''} | ${e.kategorie} | ${e.haendler} | ${e.kaufdatum} | SN ${e.seriennummer || '-'}${e.hinweise.length ? ` | PRÜFEN: ${e.hinweise.join(', ')}` : ''}`);
}
