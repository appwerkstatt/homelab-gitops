# Maßnahmen aus dem Expert-Review 2026-11-28 — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Die Befunde 1–11 des Expert-Reviews abarbeiten: Repo-Änderungen als PRs, Handgriffe an B2, TrueNAS, UniFi, Cloudflare und 1Password als geprüfte Checklisten für Christian.

**Architecture:** Fünf Repo-PRs, jeder für sich mergebar (Arcane deployt `main` sofort): (A) B2-Backup unlöschbar, (B) Watchdog-Alarm, (C) Renovate-Digests + Minor-Automerge, (D) Handbuch (Restore-Drill, Notfallbrief, Doku-Drift), (E) Kanten-Härtung dokumentieren. Was nur außerhalb des Repos geht, steht in Teil 2 als Checkliste mit Prüfbefehl.

**Tech Stack:** bash, restic 0.20.0, Backblaze B2, vmalert/Alertmanager v0.35, Renovate 43, MkDocs Material, GitHub Actions (`validate`).

**Spec:** [Expert-Review Homelab (2026-11-28)](https://claude.ai/artifact/EBhRRaYKtFcbUaNknBBWCf) — Befund-Nummern unten beziehen sich darauf.

## Global Constraints

- Branch je PR von `main`; Pflicht-Check `validate` muss grün sein, bevor gemergt wird (Christian: „merge it“).
- Keine Secrets in Git: neue Werte als `op://AppsFab/<item>/<feld>` in `.env.example`, Rendern per `scripts/render-env.sh <stack>`.
- Alle Texte, Kommentare und Handbuchseiten auf Deutsch; Handbuch im selben PR mitpflegen; `mkdocs build --strict` muss bauen.
- NAS-Skripte werden nicht von Arcane deployt: Rollout per `scp` nach `/tmp` + `sudo install` + `deploy.sh` (siehe `docs/backup/index.md#anderungen-ausrollen`).
- Auf dem NAS nie etwas um 04:00 planen (middlewared-Neustart).
- TrueNAS-Web-Shell ist zsh: Befehle für Christian ohne `#`-Kommentare und ohne `$VAR`-Befehlsaufrufe.
- `op` gibt es nur auf Christians Mac.

## Review Focus

1. **Restic ohne Löschrecht:** `restic backup` entfernt am Ende seine Lock-Datei. Ohne `deleteFiles` darf das den Lauf nicht scheitern lassen, sonst feuert `OffsiteBackupStale` jede Nacht → Spike A1 klärt das, bevor A2 gebaut wird.
2. **Watchdog darf nicht in Telegram landen:** ein falsch sortierter Route-Baum schickt alle 5 min eine Nachricht → B1 testet die Route mit `amtool config routes test`.
3. **Digest-Pinning bricht `check-images.sh`:** `skopeo` lehnt `name:tag@sha256:…` ab → C1 normalisiert die Referenz, mit Test.
4. **Minor-Automerge erwischt eine App mit DB-Migration:** die Positivliste darf nur zustandslose Images enthalten → C2 prüft per Test, dass keine der Migrations-Apps darin steht.
5. **Prune vom Mac mit falschem Repo:** `restic-prune.sh` muss ohne `RESTIC_REPOSITORY` sofort abbrechen und vor dem Prune `snapshots` zeigen → A2.

---

## Teil 1: Repo-Änderungen

### PR A — Offsite-Backup unlöschbar (Befund 1)

#### Task A1: Spike — verhält sich restic 0.20 mit B2-Key ohne `deleteFiles`?

Kein Code im Repo. Ergebnis entscheidet A2.

- [ ] **Step 1 (Christian, B2-Web):** Test-Bucket `appsfab-restic-spike` (privat, Lifecycle „Keep prior versions for 30 days“) und Key `spike-nodelete` mit `listBuckets,listFiles,readFiles,writeFiles` (ohne `deleteFiles`) anlegen.
- [ ] **Step 2 (Mac):** mit diesem Key `restic init`, zweimal `restic backup ~/Desktop`, dann `restic forget --keep-last 1 --prune`.

Run:
```bash
docker run --rm -e RESTIC_REPOSITORY=b2:appsfab-restic-spike:t -e RESTIC_PASSWORD=spike -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY -v "$HOME/Desktop:/d:ro" restic/restic:0.20.0 backup /d
```
Expected, um Variante „Key ohne Löschrecht“ zu wählen: `backup` endet mit Exit 0 (eine Warnung zum Lock ist ok), `forget --prune` scheitert. Im B2-Browser sind „gelöschte“ Dateien nur versteckt (hidden), nicht weg.

- [ ] **Step 3:** Ergebnis als Abschnitt „Spike 2026-11“ in `docs/nas-backup/README.md` festhalten (Exit-Codes, Meldungen). Scheitert `backup` an der Lock-Datei: Variante „Object Lock“ (Bucket mit Object Lock, Default-Retention 30 Tage, Modus Governance) im selben Spike nachtesten; restic ≥ 0.17 kommt damit zurecht, solange `prune` erst nach Ablauf der Retention läuft.
- [ ] **Step 4:** Test-Bucket und Key löschen.

#### Task A2: Prune vom NAS auf den Mac verlegen

**Files:**
- Modify: `docs/nas-backup/backup-offsite.sh:85-92` (`forget --prune` entfernen, `check` bleibt)
- Create: `docs/nas-backup/restic-prune.sh`
- Modify: `docs/nas-backup/restic-b2.env.example` (Kommentar: NAS-Key ohne `deleteFiles`)
- Modify: `docs/backup/index.md` (Abschnitt „Offsite im Detail“, Punkt 3 Aufbewahrung), `docs/backup/restore.md` (Hinweis versteckte Versionen wiederherstellen)
- Modify: `.env.example`? Nein — der Prune-Key lebt nur in 1Password (`homelab-backup/b2-prune-key-id`, `…/b2-prune-key`), kein Compose-Wert.

**Interfaces:**
- Produces: `restic-prune.sh` — ohne Argumente; liest `RESTIC_REPOSITORY`, `RESTIC_PASSWORD`, `B2_ACCOUNT_ID`, `B2_ACCOUNT_KEY` aus der Umgebung; Aufruf auf dem Mac per `op run --env-file=docs/nas-backup/restic-prune.env.tpl -- docs/nas-backup/restic-prune.sh`.
- Create: `docs/nas-backup/restic-prune.env.tpl` mit vier `op://`-Zeilen.

- [ ] **Step 1: Failing test** — `scripts/tests/restic-prune.sh` (neu):
```bash
out=$(env -i PATH="$PATH" bash docs/nas-backup/restic-prune.sh 2>&1); rc=$?
[ "$rc" -ne 0 ] && grep -q "RESTIC_REPOSITORY" <<<"$out" || { echo "FAIL: bricht ohne Env nicht ab"; exit 1; }
grep -q -- "--prune" docs/nas-backup/backup-offsite.sh && { echo "FAIL: NAS-Skript pruned noch"; exit 1; }
echo ok
```
- [ ] **Step 2:** `bash scripts/tests/restic-prune.sh` → Expected: FAIL (Datei fehlt).
- [ ] **Step 3:** `restic-prune.sh` schreiben: `set -euo pipefail`, `: "${RESTIC_REPOSITORY:?}"` usw., Image-Variable `RESTIC_IMAGE="restic/restic:0.20.0"   # Renovate-tracked` (gleicher Regex-Manager: `managerFilePatterns` in `renovate.json` um `restic-prune\.sh` erweitern), dann `snapshots --latest 3`, `forget --host nas --tag nas-offsite --group-by host,tags --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune`, `check`. Aus `backup-offsite.sh` den `forget`-Block entfernen; Kommentar dort: „Prune macht restic-prune.sh monatlich vom Mac (Befund 1, Review 2026-11-28)“.
- [ ] **Step 4:** Test als CI-Schritt in `.github/workflows/validate.yml` eintragen (`- name: Shell-Tests` → `for t in scripts/tests/*.sh; do bash "$t"; done`) und lokal laufen lassen → Expected: `ok`. Zusätzlich `shellcheck docs/nas-backup/*.sh` → keine Fehler.
- [ ] **Step 5:** Commit `feat(backup): B2-Key ohne Löschrecht, Prune vom Mac (Review #1)`.
- [ ] **Step 6 (Christian, nach Merge):** in B2 neuen NAS-Key ohne `deleteFiles` + Lifecycle 30 Tage auf dem echten Bucket, Wert in 1Password `homelab-backup` und in `/mnt/fast/appdata/_secrets/restic-b2.env`; alter Key löschen. Prune-Key mit vollen Rechten nur in 1Password. Skript ausrollen (Global Constraints). Monatliche Erinnerung (Kalender) für `restic-prune.sh`.
- [ ] **Step 7: Prüfen** — nächster Lauf 03:30: `OffsiteBackupStale` bleibt still; vom NAS `restic_run forget --keep-last 1` von Hand → muss mit Berechtigungsfehler scheitern.

### PR B — Dead-Man's-Switch (Befund 3)

#### Task B1: Watchdog-Alarm an healthchecks.io

**Files:**
- Modify: `stacks/20-observability/config/alerts.yml` (neue Gruppe `meta`)
- Modify: `stacks/20-observability/config/alertmanager.tmpl.yml` (Route + Receiver `healthchecks`)
- Modify: `stacks/20-observability/compose.yaml:185` (sed um `__HC_WATCHDOG_URL__`), `environment: HC_WATCHDOG_URL: ${HC_WATCHDOG_URL}`
- Modify: `.env.example` (`HC_WATCHDOG_URL=op://AppsFab/homelab-alerting/hc-watchdog-url`)
- Modify: `.github/workflows/validate.yml:77` (Dummy-sed + Routen-Test)
- Modify: `docs/monitoring/alerts.md` (Zeile in der Tabelle + Abschnitt „Wenn gar nichts mehr kommt“)

**Interfaces:**
- Produces: Alarm `Watchdog` mit Label `severity: none`; Receiver-Name `healthchecks`.

- [ ] **Step 1: Failing test** — in `validate.yml` nach `amtool check-config`:
```bash
docker run --rm -v /tmp/am:/c:ro --entrypoint amtool "$am" config routes test --config.file=/c/alertmanager.yml --verify.receivers=healthchecks alertname=Watchdog severity=none
docker run --rm -v /tmp/am:/c:ro --entrypoint amtool "$am" config routes test --config.file=/c/alertmanager.yml --verify.receivers=n8n-alert-explainer,telegram alertname=ServiceDown severity=critical
```
und die Dummy-sed-Zeile um `-e 's|__HC_WATCHDOG_URL__|https://hc-ping.com/dummy|'` ergänzen.
- [ ] **Step 2:** Schritt lokal ausführen (gleiche Befehle wie in CI) → Expected: FAIL beim ersten Test (Receiver `healthchecks` unbekannt).
- [ ] **Step 3:** Regel `Watchdog`: `expr: vector(1)`, `labels: { severity: none }`, Summary „Immer aktiv — Herzschlag an healthchecks.io“. Route als **erste** Kind-Route: `matchers: [alertname="Watchdog"]`, `receiver: healthchecks`, `group_wait: 0s`, `group_interval: 1m`, `repeat_interval: 5m`, kein `continue`. Receiver `healthchecks`: `webhook_configs: - url: "__HC_WATCHDOG_URL__"`, `send_resolved: false`.
- [ ] **Step 4:** Tests erneut → Expected: beide `amtool`-Aufrufe ohne Fehler, `vmalert -dryRun` ok.
- [ ] **Step 5:** Commit `feat(alerting): Watchdog an healthchecks.io (Review #3)`.
- [ ] **Step 6 (Christian):** healthchecks.io-Check „homelab-watchdog“ (Period 5 min, Grace 10 min) mit Telegram-Integration; Ping-URL in 1Password `homelab-alerting/hc-watchdog-url`; zweiter Check „nas-offsite-backup“ (Period 1 Tag, Grace 3 h) → URL als `HC_PING_URL` in `restic-b2.env` (Hook existiert schon in `backup-offsite.sh:19`). Env in Arcane neu rendern.
- [ ] **Step 7: Prüfen** — healthchecks.io zeigt „up“; Alertmanager-Container 15 min stoppen → Telegram-Nachricht von healthchecks.io kommt; wieder starten.

### PR C — Renovate: Digests und Minor-Automerge (Befunde 7, 8)

#### Task C1: `check-images.sh` versteht `tag@sha256`

**Files:**
- Modify: `scripts/check-images.sh` (Funktion `normalize_ref`)
- Create: `scripts/tests/check-images-normalize.sh`

**Interfaces:**
- Produces: `normalize_ref <image>` → stdout; `name:tag@sha256:x` → `docker.io/name@sha256:x`, `name:tag` → `docker.io/name:tag`, `ghcr.io/a/b:t@sha256:x` → `ghcr.io/a/b@sha256:x`. `check-images.sh` muss sich per `source` ohne Ausführung laden lassen (`[ "${BASH_SOURCE[0]}" = "$0" ] || return 0` nach den Funktionen).

- [ ] **Step 1: Failing test** — `scripts/tests/check-images-normalize.sh`: `source scripts/check-images.sh` und die drei Fälle oben mit `[ "$(normalize_ref …)" = "…" ]` prüfen.
- [ ] **Step 2:** `bash scripts/tests/check-images-normalize.sh` → Expected: FAIL (`normalize_ref: command not found`).
- [ ] **Step 3:** `normalize_ref` implementieren (bestehende `docker.io/`-Logik aus Zeile 25 hineinziehen; bei `@` den `:tag`-Teil vor dem `@` streichen) und in der Schleife statt `ref=…` nutzen.
- [ ] **Step 4:** Test → `ok`; `scripts/check-images.sh --all` lokal (mit skopeo) → alle `ok`.
- [ ] **Step 5:** Commit `fix(ci): check-images versteht Digest-Referenzen`.

#### Task C2: `pinDigests` und Minor-Automerge für zustandslose Images

**Files:**
- Modify: `renovate.json`
- Create: `scripts/tests/renovate-automerge-list.sh`
- Modify: `docs/betrieb/deploy.md` (Update-Regeln), `SECURITY.md` (Punkt F ergänzen)

**Interfaces:**
- Consumes: `normalize_ref` aus C1 (CI prüft danach Digest-PRs).
- Produces: packageRule mit `description` beginnend „Minor zustandslos“.

- [ ] **Step 1: Failing test** — `scripts/tests/renovate-automerge-list.sh` mit `jq`: es gibt genau eine Regel, deren `description` mit „Minor zustandslos“ beginnt, mit `"automerge": true` und `matchUpdateTypes == ["minor"]`; ihre `matchPackageNames` enthalten **keinen** der Namen `quay.io/keycloak/keycloak`, `ghcr.io/paperless-ngx/paperless-ngx`, `n8nio/n8n`, `docker.n8n.io/n8nio/n8n`, `makeplane/**`, `codeberg.org/forgejo/forgejo`, `postgres`, `redis`, `valkey/valkey`, `rabbitmq`; und es gibt eine Regel mit `matchManagers == ["docker-compose"]`, `pinDigests: true` und `matchPackageNames == ["*", "!127.0.0.1:5000/**"]` (die lokale Zot-Registry ist für Renovate nicht erreichbar).
- [ ] **Step 2:** Test → Expected: FAIL.
- [ ] **Step 3:** Regeln ergänzen. Positivliste: `prom/alertmanager`, `prom/blackbox-exporter`, `prom/node-exporter`, `ghcr.io/google/cadvisor`, `victoriametrics/**`, `grafana/alloy`, `ghcr.io/gethomepage/homepage`, `squidfunk/mkdocs-material`, `mkdocs-material`, `tecnativa/docker-socket-proxy`, `searxng/searxng`. `minimumReleaseAge: "3 days"`, `automergeType: "pr"`, `platformAutomerge: true` wie bei Patches. Grafana, Loki und Traefik bleiben manuell (Grafana liest Provisioning nur beim Start, Traefik ist die Kante). Vor dem Eintragen die echten Image-Namen per `grep -h "image:" stacks/*/compose.yaml` abgleichen.
- [ ] **Step 4:** Test → `ok`; `npx --yes --package renovate@43 -- renovate-config-validator --strict` → ok.
- [ ] **Step 5:** Commit `feat(renovate): Digests pinnen, Minor für zustandslose Images automergen (Review #7, #8)`.
- [ ] **Step 6: Prüfen** — nach dem Merge: nächster Renovate-Lauf öffnet einen „Pin dependencies“-PR mit Digests für alle Compose-Images; `validate` grün → automerge; Arcane deployt ohne Image-Wechsel (gleiche Digests). Danach im Dependency Dashboard: die Minor-PRs der Positivliste mergen selbst.

### PR D — Handbuch: Restore-Drill, Notfallbrief, Doku-Drift (Befunde 2, 6, 10, 11)

#### Task D1: Doku-Drift beheben und Review eintragen

**Files:**
- Modify: `docs/backup/index.md` (Zeile „02:00–06:00 Renovate-Zeitfenster“ ersetzen durch „Renovate 4× täglich (01:41, 07:41, 13:41, 19:41 UTC)“)
- Modify: `docs/roadmap.md` (Stand-Datum; „Plane-Login über Forgejo“ streichen, erledigt per Keycloak #160; Restore-Drill von „Ideen“ nach „Geplant“; neue Zeilen für Befunde 4, 5, 9)
- Modify: `SECURITY.md` (Punkt M: Secret Scanning + Push Protection an seit 2026-11-22, offen nur noch alte SOPS-Secrets; neue Punkte N „B2 vom NAS löschbar“ und O „Images per Tag“ unter Verbleibend, werden durch PR A/C behoben)
- Modify: `docs/betrieb/neuer-stack.md` (Abschnitt „Komplexitätsbudget“: neuer Stack nur, wenn er einen ersetzt oder `HostMemoryLow` in 30 Tagen nie feuerte; Ziel ≥ 6 GB RAM frei)

- [ ] **Step 1:** Änderungen schreiben.
- [ ] **Step 2:** `pip install -r docs/requirements.txt && mkdocs build --strict` → Expected: Build ohne Warnung.
- [ ] **Step 3:** `grep -rn "02:00–06:00\|Plane-Login über Forgejo" docs SECURITY.md` → Expected: keine Treffer.
- [ ] **Step 4:** Commit `docs: Doku-Drift aus dem Review 2026-11-28 bereinigt`.

#### Task D2: Restore-Drill als Runbook + Ergebnisprotokoll

**Files:**
- Modify: `docs/backup/restore.md` (Abschnitt „Restore üben“ → konkretes Drill-Runbook + Tabelle „Drill-Protokoll“ Datum · Was · Dauer · Probleme)
- Create: `scripts/restore-drill.sh` (läuft auf dem Mac, nur lesend gegen B2)

**Interfaces:**
- Consumes: `restic-prune.env.tpl` aus A2 (gleiche `op://`-Felder, aber Lese-Key reicht).
- Produces: `restore-drill.sh <app>` mit `app ∈ {keycloak, paperless, n8n, plane}`: holt den neuesten Dump aus B2 nach `./drill/`, startet `postgres:17` als Wegwerf-Container `drill-pg`, spielt ein, gibt Tabellen- und Zeilenzahl der Kerntabelle aus (`keycloak: user_entity`, `paperless: documents_document`, `n8n: workflow_entity`, `plane: issues`), räumt mit `trap` auf. Exit ≠ 0, wenn die Zeilenzahl 0 ist.

- [ ] **Step 1: Failing test** — `scripts/tests/restore-drill.sh`: `bash scripts/restore-drill.sh` ohne Argument → Exit 2 und Usage-Text; `bash scripts/restore-drill.sh foo` → Exit 2.
- [ ] **Step 2:** Test → FAIL.
- [ ] **Step 3:** Skript schreiben.
- [ ] **Step 4:** Test → `ok`; `shellcheck scripts/restore-drill.sh` → sauber.
- [ ] **Step 5:** Commit `feat(backup): Restore-Drill-Skript und Runbook (Review #2)`.
- [ ] **Step 6 (Christian, Mac, ~1 h):** `op run --env-file=docs/nas-backup/restic-prune.env.tpl -- scripts/restore-drill.sh keycloak` und dasselbe für `paperless`, `n8n`; dazu eine Paperless-Datei aus `/data/paperless-media` per `restore.md` Abschnitt 5. Für n8n zusätzlich prüfen, dass `homelab-n8n/encryption-key` in 1Password zum Dump passt (eine Credential in Wegwerf-n8n entschlüsseln ist optional). Ergebnisse in die Protokolltabelle, als Folge-PR.

#### Task D3: Notfallbrief für die Familie

**Files:**
- Create: `docs/betrieb/notfallbrief.md`
- Modify: `mkdocs.yml` (Nav unter „Betrieb“: `Notfallbrief: betrieb/notfallbrief.md`)

Inhalt (eine Druckseite, für Gisa geschrieben, ohne Fachbegriffe): wo die Haushaltsdokumente liegen (Paperless, `docs.lab.appsfab.org`); wie man sie ohne NAS bekommt (Paperless-Export in B2, Schritt-für-Schritt mit 1Password-Eintrag `restic-b2.env`); 1Password-Notfallzugang und wo das Emergency Kit liegt (Platzhalter „Ort: ____“ zum Ausfüllen auf Papier, nicht im öffentlichen Repo); welcher Dienst was ist (Tabelle 6 Zeilen); wen sie anrufen kann (Platzhalter). Keine Adressen, Namen oder Orte im Repo — das Repo ist öffentlich.

- [ ] **Step 1:** Seite schreiben, Nav eintragen.
- [ ] **Step 2:** `mkdocs build --strict` → ok; `grep -niE "@|straße|tel" docs/betrieb/notfallbrief.md` → keine privaten Daten.
- [ ] **Step 3:** Commit `docs: Notfallbrief für die Familie (Review #6)`.
- [ ] **Step 4 (Christian):** 1Password-Notfallzugang für Gisa einrichten, Seite ausdrucken, Platzhalter von Hand ausfüllen.

### PR E — Kante und Plattenwarnung dokumentieren (Befunde 4, 9)

#### Task E1: Handbuch-Seiten für TrueNAS-Alarme, Cloudflare-Regeln und Webhook-Auth

**Files:**
- Modify: `docs/monitoring/alerts.md` (Abschnitt „TrueNAS-eigene Alarme“: Telegram-Dienst, welche Klassen, wie testen)
- Modify: `docs/dienste/cloudflared.md` (Abschnitt „Schutz an der Cloudflare-Kante“: Rate-Limit-Regel für `auth.appsfab.org` Pfad `/realms/AppsFab/login-actions/*`, 10 Anfragen/10 s pro IP; Custom Rule „Land nicht in Europa → Block“ für die drei Hosts)
- Modify: `docs/dienste/n8n.md` (Regel: jeder Webhook-Knoten hinter `hooks.appsfab.org` hat Header-Auth; wie man prüft)

- [ ] **Step 1:** Seiten schreiben.
- [ ] **Step 2:** `mkdocs build --strict` → ok.
- [ ] **Step 3:** Commit `docs: TrueNAS-Alarme, Cloudflare-Regeln, Webhook-Auth (Review #4, #9)`.

---

## Teil 2: Handgriffe außerhalb des Repos (Christian)

Reihenfolge nach Nutzen pro Minute. Jeder Punkt hat einen Prüfschritt.

- [ ] **K — TrueNAS härten (10 min):** System → Advanced → 2FA an (für `truenas_admin` und deinen Benutzer); System → General → „Web Interface HTTP → HTTPS Redirect“ an; SSH-Dienst: „Allow Password Authentication“ aus. *Prüfen (Mac):* `ssh -o PreferredAuthentications=password truenas.server` → „Permission denied“; `curl -sI http://192.168.80.50` → `301`/`302` auf https.
- [ ] **Befund 4 — TrueNAS-Alarme an Telegram (10 min):** System → Alert Settings → Add → Typ Telegram, gleicher Bot und Chat wie Alertmanager (1Password `homelab-alerting`), Level „Warning“. Data Protection: SMART-Tests (kurz wöchentlich, lang monatlich, nicht 04:00) und Scrub-Task je Pool (alle 35 Tage) prüfen. *Prüfen:* „Send Test Alert“ kommt in Telegram an.
- [ ] **Befund 5 — USV:** klären, ob eine da ist. Falls ja: System → Services → UPS (NUT), Modus Master, Shutdown nach 5 min Batterie; Alarm kommt über den TrueNAS-Telegram-Dienst. Falls nein: Anschaffung entscheiden (ca. 600 VA für NAS + Switch + UniFi).
- [ ] **Befund 9 — Cloudflare (15 min):** Regeln aus Task E1 im Dashboard anlegen. *Prüfen:* `for i in $(seq 15); do curl -s -o /dev/null -w "%{http_code} " https://auth.appsfab.org/realms/AppsFab/login-actions/authenticate; done` → ab etwa der 11. Anfrage `429`.
- [ ] **Befund 6 — 1Password-Notfallzugang** für Gisa, Emergency Kit sicher ablegen (siehe D3).
- [ ] **I + L — UniFi, vor dem Cluster-Neuaufbau (30 min):** Regel „Sandbox-VM (VLAN 40, IP fest per DHCP-Reservierung) → nur Internet“; Regel „VLAN 80 Cluster-Pis (.41–.44, .51–.54) → NAS nur 443/2049/5000, Mac Studio blockiert“. *Prüfen:* aus der VM `curl -m 3 http://192.168.80.30:11434` → Timeout.
- [ ] **J — Mac Studio pf:** nach `docs/mac-studio-llm.md`. *Prüfen:* vom Mac im VLAN 10 `curl -m 3 http://192.168.80.30:11434` → Timeout, vom NAS → Antwort.
- [ ] **M — alte SOPS-Secrets:** age-Key vernichten oder die in der Historie verschlüsselten Werte einmal rotieren (Liste per `git log --all -p -- '*.enc.env' | grep -oE '^[+-][A-Z_]+=' | sort -u`).

## Reihenfolge

1. Diese Woche: K, Befund 4 (Teil 2) · PR B · Spike A1, dann PR A.
2. Dieser Monat: PR C · PR D (dann Drill ausführen) · Befund 5, 6, 9.
3. Vor dem Cluster-Neuaufbau: I, L, J.
