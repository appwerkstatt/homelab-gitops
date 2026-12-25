# Deploy & Updates

## Der Weg einer Änderung

```mermaid
sequenceDiagram
  participant Dev as Branch / PR
  participant CI as GitHub Actions (validate)
  participant Main as main
  participant Arcane
  participant NAS as Container
  Dev->>CI: Push
  CI-->>Dev: grün / rot
  Dev->>Main: Merge
  Arcane->>Main: Gitsync (Änderung erkannt)
  Arcane->>NAS: docker compose -p <slug> up
```

1. Änderung auf einem Branch, PR gegen `main`.
2. **`validate`** muss grün sein (Pflicht-Check). Er prüft:
    - `renovate.json` gültig,
    - jede Compose-Variable steht in `.env.example` (`scripts/check-env.sh`),
    - jedes `compose.yaml` interpoliert ohne Warnung,
    - neu eingetragene Image-Tags existieren für `linux/amd64` (`scripts/check-images.sh`),
    - vmalert-Regeln, Alertmanager-, Blackbox-, Alloy- und Loki-Config sind gültig, Watchdog geht nur an
      healthchecks.io,
    - Shell-Tests in `scripts/tests/` (Alertmanager-Rendern, Renovate-Automerge-Liste, restic-Prune-Guard, Restore-Drill,
      Watchdog ausgeblendet, Plane-Digests, `secrets.yaml` passt zu den Stacks, Dateien von OpenBao, Benutzerdatei von vmauth),
    - das Handbuch baut mit `mkdocs build --strict`,
    - Grafana-Dashboards passen zu `build-dashboards.py`,
    - der Plane-Keycloak-Patch passt noch zu den Upstream-Dateien (`scripts/check-plane-patch.sh`),
    - nur wenn sich der Stack ändert: n8n startet mit dem SSO-Hook und der Login klappt im Browser
      (`scripts/check-n8n-sso-hook.sh`), Paperless startet frisch und `paperless-setup.py` samt n8n-Abfragen läuft
      (`scripts/check-paperless-setup.sh`).
3. **Merge**: Christian merged (im Projekt-Chat mit „merge it“).
4. **Arcane deployt `main` sofort.** Jede Gitsync-App deployt neu, wenn sich ihr `compose.yaml` geändert hat.

## Was Arcane nicht automatisch macht

| Fall | Was zu tun ist |
|---|---|
| neue oder geänderte Env-Variable | Zeile aus `.env.example` → Arcane → Environment → Redeploy |
| Secret in 1Password geändert | Datei kommt nach höchstens 17 min von selbst, dann den Dienst neu starten ([Secrets](../sicherheit/secrets.md#ablaufe)) |
| neuer Stack | Gitsync-App von Hand anlegen, Name = `name:` im compose |
| nur eine gemountete Datei geändert | Zähler hochzählen (`KCC_REALM_REV`, `CF_INGRESS_REV`) oder Container von Hand neu starten |
| `agent.hcl` (24-openbao) geändert | `AGENT_CONFIG_REV` hochzählen |
| Grafana-Provisioning geändert | Grafana neu starten |
| Backup-Skripte geändert | auf das NAS kopieren ([Backup](../backup/index.md#anderungen-ausrollen)) |
| n8n-Workflow geändert | in n8n neu importieren ([Workflows](../dienste/n8n.md#workflows-im-repo)) |
| Alertmanager-Config (`alertmanager.tmpl.yml`) geändert | `observability-alertmanager-1` von Hand neu starten |
| Plane-Patch (`patches/gitea.py`) oder n8n-Hook geändert | `plane-api` bzw. n8n von Hand neu starten |
| NAS-Firewall-Skript geändert | aufs NAS kopieren ([NAS-Firewall](../nas-firewall/README.md#installation)) |
| `nas-smart.py` geändert | aufs NAS kopieren ([Plattenüberwachung](../nas-smart/README.md#ausrollen)) |
| Ordner/Datasets für einen neuen Dienst | vorher von Hand anlegen (Befehle im compose-Kommentar oder README) |

## Reihenfolge bei abhängigen Änderungen

Wenn ein PR mehrere Stacks berührt, in dieser Reihenfolge deployen: **traefik → keycloak → betroffener Stack →
observability → homepage / cloudflared**. Traefik zuerst, weil es Netze und Aliase anlegt; Keycloak vor dem
Dienst, damit Client und Secret schon existieren.

## Renovate

- GitHub-App, der Workflow läuft **4× täglich** (01:41, 07:41, 13:41, 19:41 UTC; GitHub startet ihn oft
  Stunden später). Es gibt **kein Zeitfenster** in `renovate.json`: Jeder Lauf darf PRs anlegen und
  aktualisieren. Ein Nachtfenster passt nicht zum verspäteten Cron, Updates blieben sonst wochenlang unter
  *Awaiting Schedule* liegen.
- **Patch und Digest** werden nach grünem `validate` automatisch gemergt und damit sofort deployt, aber erst
  **3 Tage nach dem Upstream-Release** (`minimumReleaseAge`, gegen manipulierte Releases). Einen dringenden
  Sicherheits-Patch holt man früher über das Häkchen im Dependency-Dashboard.
- Den Status-Check `renovate/stability-days` setzt Renovate bewusst **nicht**
  (`statusCheckNames.minimumReleaseAge: ""`). Ohne Schreibrecht der App auf *Commit statuses* bricht Renovate
  sonst den ganzen Lauf mit `Repository has changed during renovation` ab (siehe [Fehlersuche](fehlersuche.md#renovate-legt-keine-prs-mehr-an)).
- Manueller Lauf: *Actions → renovate → Run workflow*, bei Problemen mit `log_level: debug`.
- GitHub Actions sind auf Commit-Digests gepinnt (`helpers:pinGitHubActionDigests`).
- **Compose-Images werden per Digest gepinnt** (`image: name:tag@sha256:…`, Regel `pinDigests`). Ein neu
  gepushter Tag landet so nie ungesehen auf dem NAS; jede Änderung ist ein Renovate-Commit. Ausnahme: die
  lokale Zot-Registry (`127.0.0.1:5000/…`), die Renovate nicht erreicht. Stand 2026-11-29: Die Umstellung aller
  Images kommt mit dem offenen Renovate-PR *pin dependencies*; bis zu dessen Merge haben nur Plane und
  Alertmanager einen Digest.
- **Minor** für zustandslose Images (Exporter, VictoriaMetrics, Alloy, Homepage, Handbuch, Socket-Proxy,
  SearXNG) wird wie Patch automatisch gemergt. Alle anderen Minors als PR zum Prüfen: Apps mit
  DB-Migration, Datenbanken, Traefik, Grafana, Loki. Die Liste hält `scripts/tests/renovate-automerge-list.sh` fest.
- **Major** erst nach Freigabe im Dependency-Dashboard.
- **PR-Limit:** höchstens 6 neue PRs pro Stunde (`prHourlyLimit`, Standard wäre 2). GitHub lässt geplante
  Renovate-Läufe oft aus (real eher 1–2 statt 4 am Tag); mit 2 stauten sich Updates tagelang unter *Rate-Limited*.
- Einmal pro Woche 15 Minuten fürs Dependency-Dashboard (Issue #11) einplanen. Die tägliche Prüfung um 7:42
  (Claude, Thread „Auto-merge safe Renovate PRs daily“) mergt sichere Renovate-PRs und meldet den Rest.
- **Postgres und Redis**: Majors sind abgeschaltet (Datenmigration nötig, Vorfall 2026-06-05).
- Gruppen: alle `makeplane/*`-Images gemeinsam, mkdocs-material (Image in `15-doku` und `docs/requirements.txt`)
  gemeinsam. SearXNG und Silo (MinIO-Fork in Plane) haben ein eigenes Versionsschema (Regex).
- Das restic-Image in `backup-offsite.sh`, `restic-prune.sh` und `scripts/restore-drill.sh` wird über einen
  Regex-Manager mitgepflegt.

Den Stand fasst der Tagesbericht um 07:30 zusammen.

## Rückgängig machen

Ein schlechter Deploy wird per **Revert-PR** zurückgenommen, nicht durch Eingriffe in Arcane. Bei Datenbanken
kann ein Image-Rollback allein scheitern, wenn die neue Version das Schema migriert hat. Dann Snapshot von
`fast/appdata/<dienst>` aus der Zeit vor dem Deploy nehmen ([Wiederherstellung](../backup/restore.md#2-ganzes-dataset-zuruckrollen)).
