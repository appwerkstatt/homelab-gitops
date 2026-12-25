// Baut je Rechnung die Anfrage an Ollama. Das JSON-Schema erzwingt die Form der Antwort.
const cfg = $('Config').first().json;
const PROMPT = __PROMPT__;
const text = { type: 'string' };
const schema = {
  type: 'object',
  required: ['haendler', 'kaufdatum', 'gegenstaende'],
  properties: {
    haendler: text,
    kaufdatum: text,
    gegenstaende: {
      type: 'array',
      items: {
        type: 'object',
        required: ['art', 'name', 'kategorie', 'hersteller', 'modell', 'seriennummer', 'menge', 'einzelpreis'],
        properties: {
          art: { type: 'string', enum: ['Gegenstand', 'Verbrauchsmaterial oder Lebensmittel', 'Abo oder Software', 'Dienstleistung oder Gebühr', 'Einbau oder Baumaterial', 'Anderes'] },
          name: text,
          kategorie: { type: 'string', enum: cfg.kategorien.split(',').map(s => s.trim()) },
          hersteller: text,
          modell: text,
          seriennummer: text,
          menge: { type: 'integer' },
          einzelpreis: { type: ['number', 'null'] },
        },
      },
    },
  },
};
return $input.all().map((item, i) => {
  const d = item.json;
  const inhalt = String(d.content || '');
  return {
    json: {
      payload: {
        model: cfg.model,
        stream: false,
        format: schema,
        options: { temperature: 0, num_ctx: 16384 },
        messages: [
          { role: 'system', content: PROMPT },
          { role: 'user', content: `Titel: ${d.title}\n\nText der Rechnung:\n${inhalt.slice(0, cfg.maxZeichen)}` },
        ],
      },
    },
    pairedItem: { item: i },
  };
});
