#!/usr/bin/env python3
"""Baut stacks/13-n8n/workflows/fahrtenbuch.json aus schema.sql und code/*.js.

Den Workflow hier ändern, nicht im JSON: scripts/tests/fahrtenbuch.sh prüft, dass das JSON zum Generator passt.
  python3 stacks/13-n8n/fahrtenbuch/build-workflow.py
"""
import json
import pathlib

HIER = pathlib.Path(__file__).resolve().parent
ZIEL = HIER.parent / "workflows" / "fahrtenbuch.json"


def js(name):
    return (HIER / "code" / f"{name}.js").read_text()


_n = 0


def node(name, typ, version, pos, params, **extra):
    global _n
    _n += 1
    d = {
        "parameters": params,
        "id": f"fb000000-0000-4000-8000-{_n:012d}",
        "name": name,
        "type": typ,
        "typeVersion": version,
        "position": pos,
    }
    d.update(extra)
    return d


def wert(i, name, value):
    typ = "number" if isinstance(value, (int, float)) else "string"
    return {"id": f"c{i}", "name": name, "value": value, "type": typ}


def ist_gelaufen(knoten):
    return {
        "leftValue": f"={{{{ $('{knoten}').isExecuted }}}}",
        "rightValue": "",
        "operator": {"type": "boolean", "operation": "true", "singleValue": True},
    }


def bedingung(*conds):
    return {
        "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
        "conditions": [dict(c, id=f"b{i}") for i, c in enumerate(conds)],
        "combinator": "and",
    }


def wenn(name, pos, cond):
    return node(name, "n8n-nodes-base.if", 2.2, pos,
                {"conditions": bedingung(cond), "looseTypeValidation": True, "options": {}})


def wahr(ausdruck):
    return {"leftValue": ausdruck, "rightValue": "",
            "operator": {"type": "boolean", "operation": "true", "singleValue": True}}


def pg(name, pos, query, params=None, **extra):
    p = {"operation": "executeQuery", "query": query, "options": {}}
    if params:
        p["options"]["queryReplacement"] = params
    return node(name, "n8n-nodes-base.postgres", 2.6, pos, p,
                credentials={"postgres": {"name": "Fahrtenbuch DB"}}, **extra)


def code(name, pos, datei, each=False):
    p = {"jsCode": js(datei)}
    if each:
        p = {"mode": "runOnceForEachItem", **p}
    return node(name, "n8n-nodes-base.code", 2, pos, p)


def antwort(name, pos, ausdruck):
    return node(name, "n8n-nodes-base.respondToWebhook", 1.1, pos, {
        "respondWith": "text",
        "responseBody": ausdruck,
        "options": {"responseHeaders": {"entries": [{"name": "Content-Type", "value": "text/plain; charset=utf-8"}]}},
    })


def webhook(name, pos, pfad, wid):
    return node(name, "n8n-nodes-base.webhook", 2, pos, {
        "httpMethod": "POST",
        "path": pfad,
        "authentication": "headerAuth",
        "responseMode": "responseNode",
        "options": {"binaryPropertyName": "beleg"},
    }, credentials={"httpHeaderAuth": {"name": "Fahrtenbuch"}}, webhookId=wid)


CONFIG = [
    ("personen", "Tom, Cara"),                         # Kinder, die fahren (Namen wie im Kurzbefehl)
    ("papa", "Papa"),                                  # zahlt Fixkosten und den Mini, ist Gegenstelle beim Saldo
    ("familie", "Familie"),                            # Familienfahrt: km gleichmäßig auf alle personen
    ("autos", "Polo:eingabe, Mini:automatisch"),       # eingabe = km tippen, automatisch = km aus Home Assistant
    ("kostenarten", "Tanken, Laden, Reparatur, Wartung, TÜV, Reifen, Versicherung, Steuer, Sonstiges"),
    ("umlageAuto", "Polo"),                            # dessen Kosten ergeben den Satz pro km
    ("umlageArten", "Tanken, Reparatur, Reifen"),      # werden auf die km der Kinder verteilt
    ("fixArten", "Versicherung, Steuer, Wartung, TÜV"),  # zahlt Papa, nur zur Info im Bericht
    ("fixkostenProJahr", ""),                          # nur falls nicht als Beleg erfasst: "Polo Versicherung=650; Polo Steuer=110"
    ("satzMonate", 12),                                # Satz über die letzten 12 Monate (glättet Reparaturen)
    ("mindestKm", 300),                                # darunter gilt ersatzSatz
    ("ersatzSatz", 0.15),                              # €/km, solange noch zu wenig Daten da sind
    ("maxKmProFahrt", 800),                            # mehr = zur Prüfung markiert
    ("maxBetrag", 2000),
    ("haUrl", "http://192.168.70.113:8123"),
    ("miniKmEntity", "sensor.mini_kilometerstand"),
    ("warteMinuten", 20),                              # so lange nach dem Aussteigen auf den km-Stand vom Mini warten
    ("paperlessUrl", "https://docs.lab.appsfab.org"),
    ("berichtMonat", ""),                              # leer = Vormonat; "2026-11" für einen Test
    ("chatId", "TELEGRAM_FAMILY_CHAT_ID"),            # Monatsbericht
    ("adminChatId", "TELEGRAM_CHAT_ID"),               # nur von hier nimmt der Bot Belege an (Trigger Telegram-Beleg)
    ("timezone", "Europe/Berlin"),
]

# Rückmeldung nach dem Speichern (oder der Fehlertext aus der Prüfung), für Kurzbefehl und Telegram
ANTWORT_TEXT = ("={{ $json.r ? $json.r.text + ($('Beleg merken').isExecuted ? ($('Beleg merken').first().json.belegOk "
                "? ' Beleg ist in Paperless.' : ' ⚠️ Beleg konnte nicht nach Paperless.') : '') : $json.text }}")

TRIGGER = ["Fahrt-Webhook", "Kosten-Webhook", "Mini-km alle 15 min", "Monatlich am 1., 8:30", "Einrichten",
           "Telegram-Beleg"]

nodes = [
    webhook("Fahrt-Webhook", [0, 0], "fahrtenbuch/fahrt", "fb000000-0000-4000-8000-000000000901"),
    webhook("Kosten-Webhook", [0, 200], "fahrtenbuch/kosten", "fb000000-0000-4000-8000-000000000902"),
    node("Mini-km alle 15 min", "n8n-nodes-base.scheduleTrigger", 1.2, [0, 400],
         {"rule": {"interval": [{"field": "minutes", "minutesInterval": 15}]}}),
    node("Monatlich am 1., 8:30", "n8n-nodes-base.scheduleTrigger", 1.2, [0, 600],
         {"rule": {"interval": [{"field": "cronExpression", "expression": "30 8 1 * *"}]}}),
    node("Einrichten", "n8n-nodes-base.manualTrigger", 1, [0, 800], {}),
    # Belege (z. B. Versicherung, Steuer) per Telegram. Telegram kennt nur EINEN Webhook pro Bot, deshalb ein eigener
    # Bot (Credential "Telegram Fahrtenbuch"), damit kein anderer Workflow mit Telegram-Trigger ihn verdrängt oder
    # umgekehrt. Nur Nachrichten aus dem Admin-Chat (private Chat-ID = Telegram-User-ID von Papa).
    node("Telegram-Beleg", "n8n-nodes-base.telegramTrigger", 1.2, [0, 1000], {
        "updates": ["message"],
        "additionalFields": {"download": True, "imageSize": "extraLarge", "chatIds": "TELEGRAM_CHAT_ID"},
    }, webhookId="fb000000-0000-4000-8000-000000000903",
        credentials={"telegramApi": {"name": "Telegram Fahrtenbuch"}}),
    node("Config", "n8n-nodes-base.set", 3.4, [240, 400], {
        "assignments": {"assignments": [wert(i, k, v) for i, (k, v) in enumerate(CONFIG, 1)]},
        "options": {},
    }),
    node("Weiche", "n8n-nodes-base.switch", 3.2, [460, 400], {
        "rules": {"values": [
            {"conditions": bedingung(ist_gelaufen(t)), "renameOutput": True, "outputKey": t} for t in TRIGGER
        ]},
        "options": {},
    }),
    # --- Fahrt ---
    code("Fahrt prüfen", [700, 0], "fahrt-pruefen"),
    wenn("Fahrt gültig?", [920, 0], wahr("={{ $json.gueltig }}")),
    pg("Fahrt melden", [1140, -80], "select fahrtenbuch.melden($1::jsonb) as r", "={{ [$json.payload] }}"),
    antwort("Antwort Fahrt", [1360, 0], "={{ $json.r ? $json.r.text : $json.text }}"),
    # --- Kosten ---
    code("Kosten prüfen", [700, 200], "kosten-pruefen"),
    wenn("Kosten gültig?", [920, 200], wahr("={{ $json.gueltig }}")),
    code("Telegram prüfen", [700, 1000], "telegram-pruefen"),
    wenn("Telegram gültig?", [920, 1000], wahr("={{ $json.gueltig }}")),
    wenn("Beleg dabei?", [1140, 160], wahr("={{ $json.beleg }}")),
    node("Beleg nach Paperless", "n8n-nodes-base.httpRequest", 4.2, [1360, 100], {
        "method": "POST",
        "url": "={{ $('Config').first().json.paperlessUrl }}/api/documents/post_document/",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpHeaderAuth",
        "sendBody": True,
        "contentType": "multipart-form-data",
        "bodyParameters": {"parameters": [
            {"parameterType": "formBinaryData", "name": "document", "inputDataFieldName": "beleg"},
            {"name": "title", "value": "={{ $json.titel }}"},
        ]},
        "options": {"timeout": 60000},
    }, credentials={"httpHeaderAuth": {"name": "Paperless Upload"}}, onError="continueRegularOutput"),
    code("Beleg merken", [1580, 100], "kosten-beleg"),
    pg("Kosten speichern", [1800, 200], "select fahrtenbuch.kosten_melden($1::jsonb) as r", "={{ [$json.payload] }}"),
    wenn("Über Telegram?", [2020, 200], wahr("={{ $('Telegram prüfen').isExecuted }}")),
    antwort("Antwort Kosten", [2240, 280], ANTWORT_TEXT),
    node("Antwort Telegram", "n8n-nodes-base.telegram", 1.2, [2240, 1000], {
        "chatId": "={{ $('Telegram prüfen').first().json.chatId }}",
        "text": ANTWORT_TEXT,
        "additionalFields": {"appendAttribution": False},
    }, credentials={"telegramApi": {"name": "Telegram Fahrtenbuch"}}),
    # --- Mini-km aus Home Assistant ---
    pg("Wartende Mini-Fahrten", [700, 400],
       "select id,\n"
       "  to_char(coalesce(start_at, end_at) at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') as von,\n"
       "  to_char((end_at + make_interval(mins => $1::int)) at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') as bis\n"
       "from fahrtenbuch.fahrten\n"
       "where status = 'warte_km' and end_at < now() - make_interval(mins => $1::int)\n"
       "order by id limit 20",
       "={{ [$('Config').first().json.warteMinuten] }}"),
    node("HA-Verlauf", "n8n-nodes-base.httpRequest", 4.2, [920, 400], {
        "url": "={{ $('Config').first().json.haUrl }}/api/history/period/{{ $json.von }}",
        "authentication": "genericCredentialType",
        "genericAuthType": "httpHeaderAuth",
        "sendQuery": True,
        "queryParameters": {"parameters": [
            {"name": "filter_entity_id", "value": "={{ $('Config').first().json.miniKmEntity }}"},
            {"name": "end_time", "value": "={{ $json.bis }}"},
            {"name": "minimal_response", "value": "1"},
            {"name": "no_attributes", "value": "1"},
        ]},
        "options": {"response": {"response": {"responseFormat": "text", "outputPropertyName": "data"}},
                    "timeout": 30000},
    }, credentials={"httpHeaderAuth": {"name": "Home Assistant"}}, onError="continueRegularOutput"),
    code("km bestimmen", [1140, 400], "mini-km", each=True),
    pg("km setzen", [1360, 400], "select fahrtenbuch.km_setzen($1::bigint, $2::numeric, $3::numeric, $4::numeric) as r",
       "={{ [$json.id, $json.start, $json.ende, $json.max] }}"),
    # --- Monatsbericht ---
    code("Berichtsmonat", [700, 600], "bericht-monat"),
    pg("Zahlen holen", [920, 600], "select fahrtenbuch.bericht($1::jsonb) as r", "={{ [$json.c] }}"),
    code("Bericht bauen", [1140, 600], "bericht-bauen"),
    node("Telegram", "n8n-nodes-base.telegram", 1.2, [1360, 600], {
        "chatId": "={{ $('Config').first().json.chatId }}",
        "text": "={{ $json.text }}",
        "additionalFields": {"appendAttribution": False, "parse_mode": "HTML", "disable_web_page_preview": True},
    }),
    # --- Einrichten: Tabellen und Funktionen anlegen bzw. aktualisieren ---
    pg("Schema anlegen", [700, 800], (HIER / "schema.sql").read_text()),
]


def ver(*paare):
    out = {}
    for von, nach, *idx in paare:
        i = idx[0] if idx else 0
        main = out.setdefault(von, {"main": []})["main"]
        while len(main) <= i:
            main.append([])
        main[i].append({"node": nach, "type": "main", "index": 0})
    return out


connections = ver(
    *[(t, "Config") for t in TRIGGER],
    ("Weiche", "Fahrt prüfen", 0), ("Weiche", "Kosten prüfen", 1), ("Weiche", "Wartende Mini-Fahrten", 2),
    ("Weiche", "Berichtsmonat", 3), ("Weiche", "Schema anlegen", 4), ("Weiche", "Telegram prüfen", 5),
    ("Telegram prüfen", "Telegram gültig?"), ("Telegram gültig?", "Beleg dabei?", 0),
    ("Telegram gültig?", "Antwort Telegram", 1),
    ("Config", "Weiche"),
    ("Fahrt prüfen", "Fahrt gültig?"), ("Fahrt gültig?", "Fahrt melden", 0), ("Fahrt gültig?", "Antwort Fahrt", 1),
    ("Fahrt melden", "Antwort Fahrt"),
    ("Kosten prüfen", "Kosten gültig?"), ("Kosten gültig?", "Beleg dabei?", 0), ("Kosten gültig?", "Antwort Kosten", 1),
    ("Beleg dabei?", "Beleg nach Paperless", 0), ("Beleg dabei?", "Kosten speichern", 1),
    ("Beleg nach Paperless", "Beleg merken"), ("Beleg merken", "Kosten speichern"),
    ("Kosten speichern", "Über Telegram?"), ("Über Telegram?", "Antwort Telegram", 0),
    ("Über Telegram?", "Antwort Kosten", 1),
    ("Wartende Mini-Fahrten", "HA-Verlauf"), ("HA-Verlauf", "km bestimmen"), ("km bestimmen", "km setzen"),
    ("Berichtsmonat", "Zahlen holen"), ("Zahlen holen", "Bericht bauen"), ("Bericht bauen", "Telegram"),
)

workflow = {
    "name": "Fahrtenbuch",
    "nodes": nodes,
    "connections": connections,
    "settings": {"executionOrder": "v1", "timezone": "Europe/Berlin"},
    "pinData": {},
    "meta": {"templateCredsSetupCompleted": False},
}

ZIEL.write_text(json.dumps(workflow, ensure_ascii=False, indent=2) + "\n")
print(ZIEL)
