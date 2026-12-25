# 13-n8n

| | |
|---|---|
| **Zweck** | Workflow-Automatisierung: Tagesbericht, PR-Meldungen, Alert-Erklärer, Lokalnachrichten, [Fahrtenbuch](fahrtenbuch.md), eigene Automationen |
| **Adresse** | Editor `https://n8n.lab.appsfab.org`; Webhooks öffentlich `https://hooks.appsfab.org/webhook/…` |
| **Login** | `sso-devs@docker` (Gruppe `devs`, siehe [Rechtekonzept](../sicherheit/rechtekonzept.md)), danach automatisch im n8n-Konto mit derselben E-Mail ([Keycloak-Login](#keycloak-login)) |
| **Daten** | `fast/appdata/n8n/{data,db}` |
| **Backup** | Tier 2 + `pg_dump` offsite |
| **Abhängig von** | Mac Studio (Ollama `:11434`, LM Studio `:1234`), VM `n8n-sandbox`, vmauth (Metriken/Logs lesen, nur mit Token), Paperless-API (Benutzer `n8n`, nur Lesen) |
| **Quelle** | [`stacks/13-n8n/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n) |

## Bausteine

- **n8n** + **n8n-db** (Postgres 17). Ausführungen werden nach 14 Tagen gelöscht.
- **searxng**: Metasuche für den n8n-Assistenten, nur im Stack-Netz.
- **Assistent (Instance AI)**: Modell über LM Studio auf dem Mac Studio (OpenAI-kompatibel), kein Cloud-Modell.
  Code führt er in der [Sandbox-VM](../extern/n8n-sandbox.md) aus.
- **Ollama-Credential**: Die Base-URL ist im Stack fest vorgegeben (`CREDENTIALS_OVERWRITE_DATA`).

## Keycloak-Login

Die Community-Edition hat kein OIDC (das ist eine lizenzpflichtige Funktion, die wir **nicht** freischalten).
Stattdessen übernimmt ein eigener External Hook,
[`hooks/keycloak-sso.js`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/hooks/keycloak-sso.js),
die Identität, die Keycloak schon geprüft hat:

```mermaid
sequenceDiagram
    participant B as Browser
    participant T as Traefik
    participant O as oauth2-proxy
    participant N as n8n + Hook
    B->>T: GET n8n.lab/rest/login
    T->>O: sso-devs (Gruppe devs?)
    O-->>T: ok, X-Auth-Request-Email
    T->>N: + X-Auth-Request-Email + X-N8n-Sso-Secret
    N->>N: Secret-Hash prüfen, n8n-Konto zur E-Mail suchen
    N-->>B: n8n-Session-Cookie (an browser-id gebunden)
```

- Angemeldet wird nur ein **schon vorhandenes** n8n-Konto mit derselben E-Mail wie in Keycloak. Neue Konten
  legt der Hook nicht an, Rollen (Owner/Member) bleiben in n8n. Gibt es kein Konto, erscheint die normale
  n8n-Anmeldung.
- Den Header `X-N8n-Sso-Secret` setzt Traefik nur auf dem Editor-Router (hinter `sso-devs`). n8n kennt nur den
  SHA-256 (1Password `homelab-n8n`: `sso-secret` und `sso-secret-sha256`). Ein Workflow, der n8n über
  `localhost` aufruft, oder ein anderer Container in `edge-n8n` kann sich damit nicht als jemand anderes
  anmelden. Auf den Webhook-Routern entfernt Traefik beide Header (`n8n-strip-sso`).
- **Abmelden:** „Sign out“ in n8n meldet sofort wieder an, solange die Keycloak-Sitzung läuft. Ganz abmelden:
  `https://n8n.lab.appsfab.org/oauth2/sign_out`.
- **n8n-Updates:** Der Hook nutzt n8n-Interna (`AuthService`, Express-Router). Die CI startet bei jedem PR, der
  `stacks/13-n8n/` ändert (also auch bei Renovate), die neue n8n-Version mit dem Hook und prüft den Login samt
  Negativfällen im echten Browser (`scripts/check-n8n-sso-hook.sh`). Passt im Betrieb trotzdem etwas nicht,
  schaltet sich der Hook ab, loggt `keycloak-sso: DEAKTIVIERT: …` und der Alarm `N8nSsoHookDisabled` kommt.
  n8n läuft dann mit dem eigenen Passwort-Login weiter.

### Einrichten

1. Secret erzeugen und in 1Password `homelab-n8n` speichern:
   ```bash
   s=$(openssl rand -hex 32); printf '%s\n' "$s"; printf %s "$s" | sha256sum | cut -d' ' -f1
   ```
   Erste Zeile → Feld `sso-secret`, zweite → `sso-secret-sha256`.
2. Traefik (Middleware) und n8n (Hash) bekommen die Werte als Dateien aus [OpenBao](openbao.md), höchstens 17 min nach
   1Password. Traefik lädt seine Datei selbst neu, n8n danach neu starten. Bei einem Wechsel klappt der Login dazwischen kurz nicht.
3. Im n8n-Log steht `keycloak-sso: aktiv`. Die E-Mail jedes n8n-Kontos muss der Keycloak-E-Mail entsprechen
   (n8n → *Settings → Personal*), und in Keycloak muss „Email verified“ an sein.

## Webhooks

| Pfad | LAN (`n8n.lab`) | Internet (`hooks.appsfab.org`) |
|---|---|---|
| `/webhook/`, `/webhook-test/` | ja, ohne SSO | ja, mit Rate-Limit |
| `/webhook-waiting/` | ja | nein (404) |
| Editor, API | nur mit SSO | nein (404) |

Jeder öffentliche Webhook sichert sich selbst ab (Header-Auth oder Signaturprüfung im Webhook-Node).

**Regel:** Kein Workflow mit Webhook-Node wird aktiviert, bevor dort *Authentication* auf *Header Auth*
steht (oder der Workflow die Signatur des Absenders prüft, etwa GitHubs `X-Hub-Signature-256`).
Prüfen: n8n → *Workflows*, jeden aktiven Workflow mit Webhook öffnen und die Einstellung ansehen; von außen
muss ein Aufruf ohne Header `403` liefern:

```bash
curl -s -o /dev/null -w "%{http_code}\n" -X POST https://hooks.appsfab.org/webhook/<pfad>
```

## Workflows im Repo

Die JSON-Dateien in [`stacks/13-n8n/workflows/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/workflows) werden **von Hand** importiert;
Arcane deployt sie nicht. Einrichtung steht im [README](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/workflows/README.md).
Zum Import `scripts/render-n8n-workflows.sh [name]` auf dem Mac ausführen: Es setzt die Telegram-Chat-IDs aus 1Password
ein und legt importfertige Dateien in `~/Downloads/n8n-workflows/` ab (danach löschen, echte IDs). Vor einem Update den
alten Workflow gleichen Namens in n8n löschen.
Telegram hat drei Chats: **Admin** (Homelab, Alerts), **Familie** (Morgenbrief, Lokalnachrichten) und **Haushalt**
(Christian + Frau: Paperless-Fristen und -Monatsbericht, Inventar), siehe README → *Telegram-Chats*.

| Workflow | Was er tut |
|---|---|
| `tagesbericht.json` | 07:30 Telegram-Bericht: Alarme der letzten 24 h + Renovate-Digest (offene PRs mit Risiko von LM Studio) |
| `github-prs.json` | meldet neue PRs in `homelab-gitops` nach Telegram |
| `alert-erklaerer.json` | holt bei jedem Alarm die Logs aus Loki und lässt LM Studio erklären, Antwort als zweite Telegram-Nachricht |
| `paperless-fristen.json` | 08:00 Telegram: fällige/überfällige Rechnungen (7 Tage) und Vertragsfristen aus Paperless, nur wenn etwas ansteht |
| `paperless-monatsbericht.json` | am 1. um 08:15: Rechnungen des Vormonats mit Summe, offene Rechnungen, Fristen in 90 Tagen, Steuer-Stand |
| `inventar.json` | 20:30: liest neue Rechnungen aus Paperless, Ollama sucht die Gegenstände heraus, Eintrag in Homebox und Nachricht in den Haushalt-Chat ([Homebox](homebox.md#inventar-aus-rechnungen)) |
| `lokalnachrichten.json` | 07:00 Telegram: neue Meldungen über Ramelsloh und Seevetal (Google News, SearXNG, harburg-aktuell.de), von LM Studio nach Themen zusammengefasst |
| `morgenbrief.json` | werktags 06:15 (Wochenende 08:00): Wetter Ramelsloh, DWD-Warnungen, Autobahn A1/A7/A39/A253, S-Bahn ab Harburg (DB OpenBoards API), ein Satz von LM Studio (`qwen2.5-14b-instruct`) |
| `backup-wochenbericht.json` | sonntags 09:00: restic → B2, ZFS-Snapshots und Replikation, Pools, nächster Restore-Drill |

## Stolperfallen

- **Encryption-Key** (`homelab-n8n/encryption-key`) nie neu erzeugen, solange die DB existiert, sonst sind
  alle gespeicherten Credentials unlesbar.
- Ist der Mac Studio aus, schlagen LLM-Nodes fehl; Workflows sollten Retry und einen Error-Workflow haben
  ([Mac-Studio-Runbook](../mac-studio-llm.md#6-plan-b-wenn-der-mac-aus-ist)).
