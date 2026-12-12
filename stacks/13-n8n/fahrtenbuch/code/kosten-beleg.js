// Ergebnis des Paperless-Uploads an die Kosten hängen. post_document antwortet mit der Task-ID (UUID) als
// JSON-String; schlägt der Upload fehl, werden die Kosten trotzdem gespeichert.
const k = $('Telegram prüfen').isExecuted ? $('Telegram prüfen').first().json : $('Kosten prüfen').first().json;
const r = $input.first().json;
const id = typeof r === 'string' ? r : (r.data ?? r.task_id ?? null);
const ok = typeof id === 'string' && /^[0-9a-f-]{36}$/i.test(id.replace(/"/g, ''));
return [{ json: { payload: { ...k.payload, beleg: ok ? id.replace(/"/g, '') : null }, belegOk: ok, beleg: k.beleg, chatId: k.chatId } }];
