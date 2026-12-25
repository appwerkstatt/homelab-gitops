# Skripte

Alle Hilfsskripte im Repo auf einen Blick: wo sie laufen und wofür. Details stehen jeweils im Kopf der Datei.

## Auf dem Mac (braucht meist die 1Password-CLI `op`)

| Skript | Aufgabe | Mehr |
|---|---|---|
| [`scripts/secrets-einrichten.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/scripts/secrets-einrichten.sh) | Zugänge von `bao-agent`, `bao-sync` und der Labor-Konsole anlegen oder wechseln | [OpenBao](../dienste/openbao.md#dateien-fur-die-nas-dienste) |
| [`scripts/secrets-openbao.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/scripts/secrets-openbao.sh) | die drei Secrets, die OpenBao selbst zum Start braucht, auf das NAS legen | [OpenBao](../dienste/openbao.md#unseal) |
| [`scripts/secrets-von-hand.sh <gruppe>…`](https://github.com/appwerkstatt/homelab-gitops/blob/main/scripts/secrets-von-hand.sh) | nur beim Neuaufbau: Dateien einzelner Gruppen aus 1Password anlegen, solange OpenBao fehlt | [Neuaufbau](neuaufbau.md) |
| [`scripts/render-n8n-workflows.sh [name]`](https://github.com/appwerkstatt/homelab-gitops/blob/main/scripts/render-n8n-workflows.sh) | n8n-Workflow-Vorlagen mit echten Telegram-Chat-IDs nach `~/Downloads/n8n-workflows/` | [n8n](../dienste/n8n.md#workflows-im-repo) |
| [`scripts/restore-drill.sh <app>`](https://github.com/appwerkstatt/homelab-gitops/blob/main/scripts/restore-drill.sh) | neuesten Dump aus B2 in eine Wegwerf-Postgres, Kerntabelle zählen (`keycloak`, `paperless`, `n8n`, `plane`) | [Restore üben](../backup/restore.md#restore-uben) |
| [`docs/nas-backup/restic-prune.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/restic-prune.sh) | monatliches `restic forget --prune` mit dem Prune-Key | [Backup-Skripte](../nas-backup/README.md) |
| [`stacks/11-paperless/setup/paperless-setup.py`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/11-paperless/setup/paperless-setup.py) | Paperless-Felder, Tags, Workflows, Ansichten, Mail-Konto, Benutzer `n8n` über die API | [Paperless](../dienste/paperless.md#automatisierung) |
| [`stacks/20-observability/build-dashboards.py`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/20-observability/build-dashboards.py) | erzeugt die Grafana-Dashboards im Ordner *Homelab* (Skript **und** JSON committen) | [Monitoring](../monitoring/index.md#dashboards) |
| [`stacks/20-observability/fetch-dashboards.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/20-observability/fetch-dashboards.sh) | holt die Community-Dashboards von grafana.com | [Monitoring](../monitoring/index.md#dashboards) |

## Auf dem NAS

| Skript | Läuft | Mehr |
|---|---|---|
| `docs/nas-backup/deploy.sh` | von Hand nach Änderungen; legt Snapshot-, Replikations- und Cronjobs an | [Backup-Skripte](../nas-backup/README.md#ausrollen) |
| `docs/nas-backup/config-export.sh` | Cron 02:30 | [Backup](../backup/index.md#nachtlicher-ablauf) |
| `docs/nas-backup/backup-offsite.sh` | Cron 03:30 | [Backup](../backup/index.md#offsite-im-detail) |
| `docs/nas-firewall/nas-firewall.sh` | beim Booten und alle 10 min | [NAS-Firewall](../nas-firewall/README.md) |
| `docs/nas-smart/nas-smart.py` | Cron: Messwerte alle 30 min, Selbsttests mittwochs 05:00 | [Plattenüberwachung](../nas-smart/README.md) |

Die NAS-Skripte liegen unter `/mnt/backup/scripts/nas-backup/` bzw. `/mnt/fast/appdata/nas-firewall/` und
`/mnt/fast/appdata/nas-smart/` und gehören root. Ausrollen immer über `scp` nach `/tmp` und `sudo install`.

## In der CI (`validate`)

| Skript | Prüft |
|---|---|
| `scripts/check-env.sh` | jede `${VAR}` aus einem `compose.yaml` steht in `.env.example` (nutzt `scripts/env-vars.sh`) |
| `scripts/check-images.sh` | neu eingetragene Image-Tags existieren für `linux/amd64` (`--all` bei manuellem Lauf) |
| `scripts/check-plane-patch.sh` | der Plane-Keycloak-Patch passt zu den Upstream-Dateien (`--update` nach Anpassung) |
| `scripts/check-n8n-sso-hook.sh` (+ `.mjs`) | n8n startet mit dem SSO-Hook, Login und Negativfälle im echten Browser |
| `scripts/check-paperless-setup.sh` (+ `.py`) | frisches Paperless, `paperless-setup.py` samt Rechten und n8n-Abfragen |
| `scripts/tests/*.sh` | kleine Regressionstests: Alertmanager-Rendern, Renovate-Automerge-Liste, Plane-Tag mit Digest, restic-Prune-Guard und -Versionen, Restore-Drill, Watchdog überall ausgeblendet, `nas-smart.py` liest SMART-Werte richtig, `secrets.yaml` passt zu den Stacks, `verteilen.sh` schreibt atomar, `secrets-einrichten.sh` und die Rechte der Konsole gegen ein echtes OpenBao, Benutzerdatei von vmauth aus `bao-agent` |

Was `validate` sonst noch prüft: [Deploy & Updates](deploy.md#der-weg-einer-anderung).
