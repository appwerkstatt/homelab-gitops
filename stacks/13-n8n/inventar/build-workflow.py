#!/usr/bin/env python3
"""Baut stacks/13-n8n/workflows/inventar.json aus prompt.txt und code/*.js.

Den Workflow hier ändern, nicht im JSON: scripts/tests/inventar.sh prüft, dass das JSON zum Generator passt.
  python3 stacks/13-n8n/inventar/build-workflow.py
"""
import json
import pathlib

HIER = pathlib.Path(__file__).resolve().parent
ZIEL = HIER.parent / "workflows" / "inventar.json"

CONFIG = [
    ("testlauf", True),                               # True = nur Telegram-Nachricht, nichts in Homebox, nichts gemerkt
    ("mindestpreis", 50),                             # Euro je Stück; darunter kommt nichts ins Inventar
    ("maxProLauf", 15),                               # Rechnungen pro Lauf, neueste zuerst (Bestand arbeitet sich so ab)
    ("ort", "Noch ohne Raum"),                        # Ort in Homebox für neue Einträge, wird angelegt
    ("kategorien", "Elektronik, Haushaltsgerät, Möbel, Wohnen, Werkzeug, Garten, Fahrrad, Sport, Musik, Schmuck, Kleidung, Sonstiges"),
    ("paperlessUrl", "https://docs.lab.appsfab.org"),
    ("homeboxUrl", "https://inventar.lab.appsfab.org"),
    ("ollamaUrl", "http://192.168.80.30:11434"),
    ("model", "qwen2.5:14b"),                         # dasselbe wie paperless-ai, ist also meist schon geladen
    ("maxZeichen", 20000),                            # Rechnungstext darüber wird abgeschnitten
    ("chatId", "TELEGRAM_HOUSEHOLD_CHAT_ID"),
]

nodes = []


def node(name, typ, version, params, x, y=0, **extra):
    nodes.append({
        "parameters": params,
        "id": f"c5000000-0000-4000-8000-{len(nodes) + 1:012d}",
        "name": name, "type": f"n8n-nodes-base.{typ}", "typeVersion": version, "position": [x * 220, y], **extra,
    })


def code(name, datei, x, y=0):
    js = (HIER / "code" / f"{datei}.js").read_text()
    js = js.replace("__PROMPT__", json.dumps((HIER / "prompt.txt").read_text(), ensure_ascii=False))
    node(name, "code", 2, {"jsCode": js}, x, y)


def cfg(ausdruck):
    return f"={{{{ $('Config').first().json.{ausdruck} }}}}"


def http(name, url, cred, x, y=0, query=(), params=None, **extra):
    p = {"url": url, "options": {"timeout": 60000}, **(params or {})}
    if cred:
        p |= {"authentication": "genericCredentialType", "genericAuthType": "httpHeaderAuth"}
        extra["credentials"] = {"httpHeaderAuth": {"name": cred}}
    if query:
        p |= {"sendQuery": True, "queryParameters": {"parameters": [{"name": k, "value": v} for k, v in query]}}
    node(name, "httpRequest", 4.2, p, x, y, **extra)


def wenn(name, ausdruck, x, y=0):
    node(name, "if", 2.2, {
        "conditions": {
            "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
            "conditions": [{"id": "b0", "leftValue": ausdruck, "rightValue": "",
                            "operator": {"type": "boolean", "operation": "true", "singleValue": True}}],
            "combinator": "and"},
        "looseTypeValidation": True, "options": {}}, x, y)


NOCHMAL = {"retryOnFail": True, "maxTries": 3, "waitBetweenTries": 5000}
TEXT = {"options": {"timeout": 60000, "response": {"response": {"responseFormat": "text", "outputPropertyName": "data"}}}}

node("Täglich 20:30", "scheduleTrigger", 1.2,
     {"rule": {"interval": [{"field": "cronExpression", "expression": "30 20 * * *"}]}}, 0)
node("Config", "set", 3.4, {"assignments": {"assignments": [
    {"id": f"c{i}", "name": k, "value": v,
     "type": "boolean" if isinstance(v, bool) else "number" if isinstance(v, int) else "string"}
    for i, (k, v) in enumerate(CONFIG, 1)]}, "options": {}}, 1)
http("Felder", cfg("paperlessUrl") + "/api/custom_fields/", "Paperless lesen", 2, query=[("page_size", "100")], **NOCHMAL)
# Rechnungen erkennt man am Feld „Betrag“, das der Paperless-Workflow „Rechnung: Felder“ anhängt (deutsche und englische Tags).
http("Rechnungen", cfg("paperlessUrl") + "/api/documents/", "Paperless lesen", 3, query=[
    ("custom_field_query", '["Betrag", "exists", true]'), ("fields", "id"), ("ordering", "-created"), ("page_size", "5000"),
], **NOCHMAL)
http("Homebox-Bestand", cfg("homeboxUrl") + "/api/v1/entities/export", "Homebox", 4, params=TEXT,
     onError="continueRegularOutput", **NOCHMAL)
code("Auswählen", "auswaehlen", 5)
wenn("Abbruch?", "={{ !!$json.abbruch }}", 6)
http("Dokument", cfg("paperlessUrl") + "/api/documents/{{ $json.id }}/", "Paperless lesen", 7, 100,
     onError="continueRegularOutput", **NOCHMAL)
code("Anfrage", "anfrage", 8, 100)
# Eine Rechnung nach der anderen; das Modell braucht je nach Länge 10 bis 60 Sekunden.
http("Ollama", cfg("ollamaUrl") + "/api/chat", None, 9, 100, params={
    "method": "POST", "sendBody": True, "specifyBody": "json", "jsonBody": "={{ JSON.stringify($json.payload) }}",
    "options": {"timeout": 300000, "batching": {"batch": {"batchSize": 1, "batchInterval": 0}}},
}, onError="continueRegularOutput")
code("Auswerten", "auswerten", 10, 100)
wenn("Schreiben?", "={{ $json.schreiben }}", 11, 100)
http("Nach Homebox", cfg("homeboxUrl") + "/api/v1/entities/import", "Homebox", 12, 0, params={
    "method": "POST", "sendBody": True, "contentType": "multipart-form-data",
    "bodyParameters": {"parameters": [{"parameterType": "formBinaryData", "name": "csv", "inputDataFieldName": "csv"}]},
    **TEXT,
}, onError="continueRegularOutput")
code("Nachricht bauen", "nachricht", 13, 100)
node("Telegram", "telegram", 1.2, {
    "chatId": cfg("chatId"), "text": "={{ $json.text }}",
    "additionalFields": {"appendAttribution": False, "parse_mode": "HTML", "disable_web_page_preview": True},
}, 14, 100, webhookId="c5000000-0000-4000-8000-000000000901")

connections = {}
for von, nach, ausgang in [
    ("Täglich 20:30", "Config", 0), ("Config", "Felder", 0), ("Felder", "Rechnungen", 0), ("Rechnungen", "Homebox-Bestand", 0),
    ("Homebox-Bestand", "Auswählen", 0), ("Auswählen", "Abbruch?", 0),
    ("Abbruch?", "Nachricht bauen", 0), ("Abbruch?", "Dokument", 1),
    ("Dokument", "Anfrage", 0), ("Anfrage", "Ollama", 0), ("Ollama", "Auswerten", 0), ("Auswerten", "Schreiben?", 0),
    ("Schreiben?", "Nach Homebox", 0), ("Schreiben?", "Nachricht bauen", 1),
    ("Nach Homebox", "Nachricht bauen", 0), ("Nachricht bauen", "Telegram", 0),
]:
    main = connections.setdefault(von, {"main": []})["main"]
    while len(main) <= ausgang:
        main.append([])
    main[ausgang].append({"node": nach, "type": "main", "index": 0})

ZIEL.write_text(json.dumps({
    "name": "Inventar aus Rechnungen",
    "nodes": nodes, "connections": connections,
    "settings": {"executionOrder": "v1", "timezone": "Europe/Berlin"},
    "pinData": {}, "meta": {"templateCredsSetupCompleted": False},
}, ensure_ascii=False, indent=2) + "\n")
print(ZIEL)
