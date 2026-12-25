# n8n-Workflows (Import-Vorlagen)

Arcane deployt diese Dateien nicht in n8n. Sie liegen hier zum Versionieren und werden von Hand importiert:
n8n → *Workflows → Create → ⋯ → Import from File*.

## Telegram-Chats

Alle Workflows nutzen denselben Bot (Credential *Telegram API*, Token `homelab-alerting/telegram-bot-token`), aber
drei Chats. Die `chatId` steht im Node **Config** bzw. **Telegram**; der Platzhalter beim Import zeigt, welcher Chat gemeint ist.

| Chat | 1Password (`homelab-alerting/…`) | Platzhalter | Workflows |
|---|---|---|---|
| **Admin** (nur Christian) | `telegram-chat-id` | `TELEGRAM_CHAT_ID` | Tagesbericht, Backup-Wochenbericht, GitHub-PRs, Alert-Erklärer, Alertmanager, Fahrtenbuch (Belege, eigener Bot) |
| **Familie** (Gruppe mit allen) | `telegram-family-chat-id` | `TELEGRAM_FAMILY_CHAT_ID` | Morgenbrief, Lokalnachrichten, Fahrtenbuch |
| **Haushalt** (Christian + Frau) | `telegram-household-chat-id` | `TELEGRAM_HOUSEHOLD_CHAT_ID` | Paperless-Fristen, Paperless-Monatsbericht, Inventar aus Rechnungen |

Haushalt passt zum Rechtekonzept: Paperless-Rechnungen und -Verträge sehen nur Christian und seine Frau, nicht die Kinder.
Homelab-Meldungen und Alerts bleiben im Admin-Chat.

Gruppe anlegen: in Telegram Gruppe erstellen, Mitglieder und den Bot einladen, in der Gruppe einmal `/start` schreiben,
dann die (negative) Chat-ID holen und in 1Password ablegen:

```bash
curl -s "https://api.telegram.org/bot$(op read op://AppsFab/homelab-alerting/telegram-bot-token)/getUpdates" \
  | python3 -c 'import sys,json; [print(u["message"]["chat"]["id"], u["message"]["chat"].get("title")) for u in json.load(sys.stdin)["result"] if "message" in u]'
```

Bei bestehenden Workflows reicht es, die `chatId` im Node **Config** zu ändern und zu speichern.

### Import mit eingesetzten Chat-IDs

Statt die Platzhalter nach dem Import in jedem Node zu ersetzen, setzt ein Skript auf dem Mac die IDs aus 1Password ein:

```bash
scripts/render-n8n-workflows.sh               # alle Vorlagen nach ~/Downloads/n8n-workflows/
scripts/render-n8n-workflows.sh morgenbrief   # nur eine
```

Dann in n8n *Import from File* mit der Datei aus `~/Downloads/n8n-workflows/` (nicht die Datei im Repo, dort stehen
nur Platzhalter). Nur noch die Credentials zuordnen; der Schritt „`chatId` eintragen“ in den Anleitungen unten entfällt.
Bei einem Update den alten Workflow mit gleichem Namen vorher **löschen**, sonst verwechselt man die beiden leicht.
Die erzeugten Dateien enthalten echte Chat-IDs: nach dem Import löschen und nicht ins Repo kopieren.

## tagesbericht.json — täglicher Alert- und Renovate-Bericht

Jeden Morgen um 7:30 kommt eine Telegram-Nachricht mit diesen Inhalten:

- **Alerts der letzten 24 h**: was gerade aktiv ist und was wieder gelöst ist, jeweils mit Dauer.
  Die Daten stammen aus der `ALERTS`-Serie, die vmalert in VictoriaMetrics schreibt. n8n liest sie über
  das Lese-Gateway `http://vmauth:8427` (Netz `edge-n8n`, nur mit Token, siehe unten).
- **Renovate**: der letzte Lauf, gemergte PRs (24 h), offene PRs, Majors, die auf Freigabe
  warten, Updates, die auf das Zeitfenster warten, Fehler und Repository-Probleme. Quelle ist die
  GitHub-API ohne Token, weil das Repo öffentlich ist (60 Anfragen pro Stunde, der Bericht braucht 4).
- **Renovate-Digest**: jede offene Renovate-PR bewertet LM Studio auf dem Mac Studio (`prism-ml/bonsai-27b`,
  kein Cloud-Modell) einmal als 🔴 hoch, 🟠 mittel oder 🟢 niedrig, mit einem kurzen Grund. Grundlage sind Titel,
  Update-Tabelle und Release Notes aus dem PR-Text. Die PRs stehen nach Risiko sortiert im Bericht. Bewertungen
  merkt sich der Workflow (*Static Data*, je PR und Commit, nur bei aktiven Läufen); bekommt eine PR neue Commits,
  wird sie neu bewertet. Pro Lauf höchstens `maxRatePerRun` (8) neue Bewertungen, der Rest kommt am nächsten Tag.
  Ist LM Studio aus, steht bei den PRs „noch nicht bewertet“, der Bericht kommt trotzdem. Die Bewertung ist eine
  Lesehilfe: Automerge (Patch, Digest) läuft unabhängig davon weiter.

Einrichtung nach dem Import:

0. In den Nodes **Alerts 24h** und **Alerts jetzt** das Credential **Observability lesen** wählen
   (siehe [Zugriff auf Metriken und Logs](#zugriff-auf-metriken-und-logs)).
1. Im Node **Telegram** ein Credential *Telegram API* anlegen. Der Bot-Token steht in
   1Password `homelab-alerting/telegram-bot-token` (derselbe Bot wie bei Alertmanager).
2. Im Node **Config** `chatId` auf `homelab-alerting/telegram-chat-id` setzen. Bei Gruppen ist der
   Wert negativ.
3. Mit *Execute workflow* einmal testen, dann den Workflow auf **Active** stellen.

Uhrzeit ändern: Node **Täglich 7:30** (Cron, Zeitzone Europe/Berlin).

Update auf den Renovate-Digest: neue Fassung importieren, Credentials (Observability lesen, Telegram) und `chatId`
wie oben setzen, aktivieren und den alten Workflow deaktivieren. LM Studio braucht kein Credential.

## github-prs.json: neue PRs nach Telegram

Bei jedem neuen PR in `appwerkstatt/homelab-gitops` kommt sofort eine Telegram-Nachricht. Das gilt auch, wenn
ein PR wieder geöffnet oder aus dem Draft-Status freigegeben wird. Drafts, Pushes und Schließen werden
ignoriert. Renovate-PRs stummschalten: im Node **Nachricht bauen** `SKIP_RENOVATE = true` setzen.

Der Node **GitHub Trigger** legt den Webhook im Repo beim Aktivieren selbst an und löscht ihn beim
Deaktivieren wieder. Die Adresse ist `https://hooks.appsfab.org/webhook/<id>/webhook`, öffentlich über
den Tunnel.

Einrichtung nach dem Import:

1. Auf GitHub einen **Fine-grained Token** anlegen (*Settings → Developer settings → Fine-grained tokens*).
   Unter *Repository access* nur `homelab-gitops` wählen, unter *Permissions* **Webhooks: Read and write**
   (Metadata: Read kommt automatisch dazu). Ablauf z. B. 1 Jahr. Den Token in 1Password unter
   `homelab-n8n/github-webhook-token` ablegen.
2. Im Node **GitHub Trigger** ein Credential *GitHub API* anlegen: User `appwerkstatt`, Access Token = der Token.
3. Im Node **Telegram** das vorhandene Telegram-Credential wählen und die `chatId` eintragen.
4. Workflow auf **Active** stellen. Unter *Repo → Settings → Webhooks* steht jetzt ein Hook mit grünem Haken
   (der erste `ping` kommt an, wird aber nicht gemeldet).

Weitere Repos: Workflow duplizieren und im Trigger das Repository ändern.

## alert-erklaerer.json: Alert-Erklärer (Loki + LM Studio → Telegram)

Bei jedem Alert mit severity warning oder critical schickt Alertmanager zusätzlich zur normalen
Telegram-Meldung einen Webhook an n8n (`https://n8n.lab.appsfab.org/webhook/alert-erklaerer`, intern über Traefik).
Der Workflow läuft dann so:

1. Er holt die passenden Container-Logs aus Loki, ab 15 min vor Alert-Beginn. Bei cadvisor-Alerts ist das
   der Container aus dem Label `name`. Bei Probes ist es der Dienstname aus `instance`. Sonst sind es die
   Fehlerzeilen aller Container. Die Logs schickt Alloy (`20-observability`) nach Loki.
   Labor-Alerts (Label `cluster`) holen die Logs aus dem Cluster: mit `pod` oder `namespace` alle Zeilen
   (Fehler stehen oft ohne Fehlerwort im Log), sonst nur Fehlerzeilen. Bekanntes Rauschen
   (csi-snapshotter, konnectivity-agent) nennt der Prompt ausdrücklich als „nie Ursache“.
   Mit `namespace` holt der Node **Loki-Events** zusätzlich die Kubernetes-Events vom Typ Warning
   (`job="events"`, mit `pod` nur die zu diesem Pod) und der Prompt zeigt sie als eigenen Block vor den Logs
   (höchstens `maxEventLines`, 15); die Logs-Abfrage schließt `job="events"` aus.
2. LM Studio auf dem Mac Studio (`prism-ml/bonsai-27b`) erklärt in drei Abschnitten, was los ist, was die
   wahrscheinliche Ursache ist und was die nächsten Schritte sind.
3. Die Antwort kommt als zweite Telegram-Nachricht mit 🧠.

Ein Alert wird höchstens alle 12 h erklärt (`dedupeHours`), auch wenn Alertmanager ihn wiederholt.
Ist LM Studio nicht erreichbar, kommt die Meldung trotzdem, nur ohne Erklärung.

Einrichtung, **vor** dem Merge des zugehörigen PRs, damit Alertmanager nicht ins Leere sendet:

1. 1Password: `op item edit homelab-alerting --vault AppsFab "n8n-webhook-token[password]=$(openssl rand -hex 32)"`
2. Workflow importieren. Im Node **Alert-Webhook** ein Credential *Header Auth* anlegen:
   Name `Authorization`, Value `Bearer <Token aus Schritt 1>`.
3. Im Node **Telegram** das Telegram-Credential wählen, im Node **Config** die `chatId` eintragen.
4. Workflow auf **Active** stellen.
   Bei einem Update (alten Workflow löschen, neu importieren) das *Header Auth*-Credential im Node
   **Alert-Webhook** erneut prüfen: Passt es nicht zum Token in 1Password, lehnt n8n den Alertmanager mit 403 ab
   und es kommen keine Erklärungen mehr (so geschehen im Dezember 2026, sichtbar im Alertmanager-Log).
5. Neues Token in 1Password: höchstens 17 min auf die Datei warten, dann `observability-alertmanager-1` neu starten.

Testen ohne echten Alert (vom NAS aus, Token einsetzen):

```bash
docker exec "$(docker ps -qf name=n8n-n8n)" wget -qO- --header "Authorization: Bearer <Token>" \
  --header "Content-Type: application/json" --post-data '{"alerts":[{"status":"firing","fingerprint":"test1",
  "startsAt":"'"$(date -u +%FT%TZ)"'","labels":{"alertname":"ContainerRestartLoop","severity":"warning",
  "name":"n8n"},"annotations":{"summary":"Test"}}]}' http://localhost:5678/webhook/alert-erklaerer
```

## paperless-fristen.json und paperless-monatsbericht.json: Paperless → Telegram

- **Fristen** (täglich 08:00): Rechnungen mit *Fällig am* in den nächsten 7 Tagen oder überfällig, die nicht als
  *Bezahlt* markiert sind, Verträge mit *Kündigen bis* in 30 bzw. *Vertragsende* in 60 Tagen und Garantien
  (*Garantie bis*) in 30 Tagen. Steht nichts an,
  kommt keine Nachricht. Tage ändern: Node **Config**.
- **Monatsbericht** (am 1., 08:15): Rechnungen des Vormonats (nach Ausstellungsdatum) mit Summe und den fünf
  größten, offene Rechnungen, Vertragsfristen in 90 Tagen, Zahl der Steuerdokumente fürs Vorjahr und wie viele noch
  kein Steuerjahr haben.

n8n erreicht `https://docs.lab.appsfab.org` über den Traefik-Alias `docs.lab` im Netz `edge-n8n`
(`stacks/00-traefik/compose.yaml`); fehlt er, meldet der HTTP-Node „The host is unreachable“.

Beide lesen nur die Custom Fields aus `stacks/11-paperless/setup/paperless-setup.py`. Der Paperless-Benutzer `n8n`
sieht nur Dokumente mit Tag Rechnung, Vertrag, Versicherung oder Steuer (Handbuch: Dienste → Paperless →
Automatisierung). Die Abfragen prüft die CI gegen ein echtes Paperless (`scripts/check-paperless-setup.py`,
Funktion `queries`, muss zu den Code-Nodes **Abfragen** passen).

Einrichtung nach dem Import:

1. `paperless-setup.py --n8n-user` gelaufen, Token in 1Password `homelab-paperless/n8n-api-token`.
2. In n8n als **Owner** ein Credential *Header Auth* anlegen: Name **Paperless lesen**, Header `Authorization`,
   Value `Token <n8n-api-token>` (das Wort `Token`, Leerzeichen, Token). Nicht mit anderen Benutzern teilen.
3. In allen HTTP-Nodes dieses Credential wählen, im Node **Telegram** das Telegram-Credential, im Node **Config**
   die `chatId`.
4. Einmal *Execute workflow* (bei den Fristen kommt nur eine Nachricht, wenn etwas ansteht), dann **Active**.

## lokalnachrichten.json: Lokalnachrichten Ramelsloh + Seevetal

Jeden Morgen um 7:00 kommt eine Telegram-Nachricht mit den neuen Meldungen über Ramelsloh und Seevetal:
oben eine Zusammenfassung nach Themen (LM Studio auf dem Mac Studio, `prism-ml/bonsai-27b`, kein Cloud-Modell),
darunter die nummerierten Links. Die Links kommen immer aus den Feeds, nie vom LLM.

Quellen (Node **Config**, alles ohne Konto oder Token):

- **Google News** je Suchbegriff (`terms`, kommagetrennt), Meldungen der letzten `searchDays` Tage. Darüber
  laufen Kreiszeitung Wochenblatt, Kreiszeitung, Abendblatt, NDR und Co.
- **SearXNG** (`http://searxng:8080`, News-Suche im Stack 13-n8n). Leer lassen, um es abzuschalten.
- **Feste Feeds** (`feeds`, durch Leerzeichen getrennt), Standard `harburg-aktuell.de`. Davon bleiben nur Meldungen,
  die einen Suchbegriff nennen.

Jede Meldung kommt nur einmal: gleiche Links oder ähnliche Überschriften (≥ 70 % gleiche Wörter, weil Google News
oft leicht anders formuliert) werden zusammengelegt, die Originalquelle gewinnt vor Google News. Der Workflow merkt sich
gemeldete Meldungen 14 Tage (*Static Data*, das klappt nur bei aktiven Läufen, nicht bei *Execute workflow*).
Ältere als `maxAgeHours` fallen weg, höchstens `maxItems` kommen in den Bericht. Ist LM Studio aus, kommen nur die
Überschriften mit Links. Antwortet eine Quelle nicht, steht sie unten unter „Nicht erreichbar“. Gibt es nichts Neues,
kommt „Keine neuen Meldungen“ (`sendWhenEmpty = false` schaltet das ab).

Einrichtung nach dem Import:

1. Im Node **Telegram** das Telegram-Credential wählen, im Node **Config** die `chatId` eintragen.
2. Einmal *Execute workflow*, dann **Active**.

Weitere Orte (z. B. Ortsteile wie Hittfeld, Maschen, Meckelfeld): an `terms` anhängen. Uhrzeit: Node **Täglich 7:00**.

## morgenbrief.json: Wetter und Pendeln

Werktags um 6:15 kommt ein Morgenbrief, am Wochenende um 8:00 (dann ohne Verkehr):

- **Wetter** für Ramelsloh von Open-Meteo (DWD-Modell ICON): Tagesspanne, Regen, Böen, je ein Block für morgens
  (6–9 Uhr) und nachmittags (16–19 Uhr), mit „⚠️ Glätte möglich“ bei ≤ 1 °C und Niederschlag oder Nebel.
- **DWD-Warnungen** über Bright Sky (`api.brightsky.dev`) für alle Orte in `places` (Ramelsloh, Stelle, Harburg,
  Hamburg, Stade). Gleiche Warnungen für mehrere Orte stehen nur einmal da.
- **Autobahn** (werktags) aus der API der Autobahn GmbH (`verkehr.autobahn.de`) für `roads` (A1 A7 A39 A253): Staus
  und Warnungen, Sperrungen ab heute und Baustellen, die in den letzten `roadworksNewDays` Tagen begonnen haben.
  Nur Meldungen innerhalb von `bbox` (Süd, West, Nord, Ost), also ungefähr Ramelsloh, Stelle und Harburg.
  Gleiche Maßnahmen in mehreren Fahrtrichtungen oder Zeitfenstern stehen nur einmal da; Sperrungen mit festen
  Zeitfenstern („03.12.26 von 09:00 bis 13:00 Uhr“) nur, wenn eines heute oder morgen liegt.
- **S-Bahn/Regio** (werktags) ab Hamburg-Harburg (P+R, EVA `trainStopEva` 8000147, inklusive S-Bahn-Station 8098147),
  Abfahrten ab `trainTime` für `trainWindowMin` Minuten aus der offiziellen **DB OpenBoards API** (DB API Marketplace,
  Plan *Free*, 10 Anfragen/s): eine POST-Abfrage je 30 Minuten, mit Verspätung, Ausfall, Gleiswechsel und Störungshinweisen
  (je mit Linie; Ausstattungshinweise wie „Ein Wagen fehlt“ oder „Toilette fehlt“ werden weggelassen).
  Nur `trainTypes` (S-Bahn, Regio; kein Fernverkehr). Getrennt nach Richtung über `trainGroups` (Name=Regex auf das Ziel):
  „Stade“ sind Züge, die Stade wirklich erreichen (S5 Stade, metronom RE5 Cuxhaven); S-Bahnen, die in Neugraben enden,
  zählen weder dazu noch zu „Hamburg“. Client-ID und Key gehen nur im eigenen Node **Bahn abrufen** an `apis.deutschebahn.com`.
- Oben **ein bis zwei Sätze von LM Studio** (Glätte, Schirm, früher los, Ausfälle), mit `qwen2.5-14b-instruct`
  (kein Reasoning-Modell, antwortet in Sekunden; `maxTokens` 300). `useLlm = false` schaltet das ab.
  Antwortet LM Studio nicht innerhalb von 90 Sekunden (aus, Modell nicht geladen), fehlt nur dieser Satz.

Wetter, DWD und Autobahn brauchen kein Konto. Antwortet eine Quelle nicht, steht sie unten unter „Nicht erreichbar“.
(`v6.db.transport.rest` gibt es nicht mehr, und die DB Timetables API nimmt seit 2026-11 keine neuen Abos an und wird
etwa Mitte 2027 abgeschaltet; deshalb OpenBoards.)

Einrichtung nach dem Import:

1. DB-Zugang: auf https://developers.deutschebahn.com/db-api-marketplace registrieren, eine Anwendung anlegen
   (z. B. `homelab-n8n`), die API **OpenBoards** im Plan *Free* abonnieren. Client-ID und API-Key in 1Password
   `homelab-n8n/db-api-client-id` und `db-api-key`.
2. In n8n als **Owner** ein Credential *Custom Auth* anlegen, Name **DB API**, JSON:
   `{"headers": {"DB-Client-Id": "<Client-ID>", "DB-Api-Key": "<API-Key>"}}`. Im Node **Bahn abrufen** wählen.
3. Im Node **Telegram** das Telegram-Credential wählen (die `chatId` setzt `scripts/render-n8n-workflows.sh`).
4. `trainTime` auf die Abfahrt der Kinder in Harburg setzen, Uhrzeiten im Node **Werktags 6:15, Wochenende 8:00**.
5. Test am Wochenende: `forceWorkday` (Node **Einstellungen**) auf true, *Execute workflow*, danach wieder false. Dann **Active**.

## backup-wochenbericht.json: Backup-Wochenbericht

Sonntags um 9:00 (nach Backup 03:30 inklusive `restic check` und Replikation 04:30). Oben steht, ob alles grün ist
oder welche Punkte zu prüfen sind, darunter:

- **Offsite (restic → B2)**: letzter Erfolg, erfolgreiche Läufe in 7 Tagen, Repo-Größe in B2 mit Änderung zur
  Vorwoche, Upload und Dauer der letzten Nacht, letzter `restic check`.
- **ZFS lokal**: Alter der Replikas auf `backup/replica`, Snapshots je Quell-Dataset, Zustand und freier Platz der Pools.
- **Backup-Alerts** der Woche (OffsiteBackup*, ReplicaBackup*, Zpool*, PoolSpace*), falls welche liefen.
- **Restore-Drill**: das letzte Datum aus dem [Drill-Protokoll](../../../docs/backup/restore.md#drill-protokoll)
  (liest die Datei aus `main` auf GitHub) plus `drillIntervalDays` (90). Ab 14 Tagen vorher kommt ein ⏰ mit Link.
  Nach einem Drill reicht also der neue Eintrag im Protokoll.

Die Zahlen kommen aus den Textfiles, die `docs/nas-backup/backup-offsite.sh` für node-exporter schreibt, gelesen über
vmauth wie beim Tagesbericht. Größen, Check und Snapshot-Zahlen gibt es erst, wenn die neue Fassung des Skripts auf dem
NAS liegt; bis dahin steht ein Hinweis im Bericht.

Einrichtung:

1. Skript aufs NAS (vom Mac): `scp docs/nas-backup/backup-offsite.sh truenas.server:/tmp/` und dann auf dem NAS
   `sudo install -m 755 /tmp/backup-offsite.sh /mnt/backup/scripts/nas-backup/backup-offsite.sh`.
2. Workflow importieren. Im Node **Metriken** das Credential **Observability lesen** wählen, im Node **Telegram**
   das Telegram-Credential, im Node **Config** die `chatId`.
3. Einmal *Execute workflow*, dann **Active**.

## Zugriff auf Metriken und Logs

VictoriaMetrics, Loki und Alertmanager hängen nicht im Netz `edge-n8n`. n8n liest Metriken und Logs nur über
**vmauth** (`http://vmauth:8427`, Stack 20-observability): nur Lese-Pfade, nur mit Bearer-Token. So kommt ein
n8n-Member (z. B. aus der Gruppe `devs`) nicht an alle Logs und kann keine Alerts stummschalten.

1. 1Password: `op item edit homelab-alerting --vault AppsFab "n8n-obs-read-token[password]=$(openssl rand -hex 32)"`.
   Nach höchstens 17 min gilt das neue Token in vmauth, ohne Neustart; das alte gilt dann nicht mehr.
2. In n8n als **Owner** ein Credential *Header Auth* anlegen: Name **Observability lesen**, Header
   `Authorization`, Value `Bearer <Token>`. **Nicht** mit anderen Benutzern teilen.
3. In den Nodes **Alerts 24h**, **Alerts jetzt** (Tagesbericht), **Metriken** (Backup-Wochenbericht), **Loki-Logs** und **Loki-Events** (Alert-Erklärer) dieses
   Credential wählen. `vmUrl`/`lokiUrl` im Node **Config** sind `http://vmauth:8427`.

## fahrtenbuch.json: Fahrtenbuch der Kinder (Polo und Mini)

iPhone-Kurzbefehle melden Fahrten (Bluetooth verbunden/getrennt) und Kosten an zwei Webhooks, n8n speichert sie im
Schema `fahrtenbuch` der n8n-DB, holt die Mini-km aus Home Assistant und schickt am 1. den Monatsbericht in den
Familien-Chat. Belege für Fixkosten schickt Papa an einen eigenen Fahrtenbuch-Bot (Telegram erlaubt einen Webhook pro Bot,
so verdrängt der Trigger keinen anderen; nur aus dem Admin-Chat). **Nicht im JSON bearbeiten**: Es wird aus `stacks/13-n8n/fahrtenbuch/` gebaut
(`python3 stacks/13-n8n/fahrtenbuch/build-workflow.py`), die CI prüft das (`scripts/tests/fahrtenbuch.sh`).
Rechnung, Einrichtung und Anleitung für die Kurzbefehle: Handbuch → Dienste → 13 n8n: Fahrtenbuch
(`docs/dienste/fahrtenbuch.md`).

## inventar.json: Inventar aus Rechnungen

Täglich um 20:30: neue Rechnungen aus Paperless, Ollama (`qwen2.5:14b`) sucht die Gegenstände heraus, n8n legt sie in Homebox
an und meldet sie im Haushalt-Chat. **Nicht im JSON bearbeiten**: Es wird aus `stacks/13-n8n/inventar/` gebaut
(`python3 stacks/13-n8n/inventar/build-workflow.py`), die CI prüft das (`scripts/tests/inventar.sh`).
Einrichtung und Testlauf: Handbuch → Dienste → 16 Homebox (`docs/dienste/homebox.md`).
