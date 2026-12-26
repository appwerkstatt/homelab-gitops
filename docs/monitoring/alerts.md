# Alarme

Alle Alarme gehen über **Alertmanager an Telegram** (Admin-Chat, siehe [Telegram-Chats](index.md#berichte-und-telegram-chats)). Für `warning` und `critical` ruft Alertmanager zusätzlich
den n8n-Workflow **Alert-Erklärer** auf: Er holt die passenden Logs aus Loki, lässt LM Studio auf dem Mac Studio
eine Erklärung schreiben und schickt sie als zweite Nachricht (🧠). Pro Alarm höchstens alle 12 h.

Regeln: [`config/alerts.yml`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/20-observability/config/alerts.yml) (vmalert) und
[`config/loki-rules/fake/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/20-observability/config/loki-rules/fake) (Loki-Ruler: `keycloak.yml`, `n8n.yml`, `labor.yml`).
Gruppierung nach `alertname` + `instance`, Wiederholung alle 12 h; `info`-Alarme gesammelt nach `alertname`, höchstens alle 24 h.

## Übersicht und erste Schritte

| Alarm | Schwere | Bedeutung | Erste Schritte |
|---|---|---|---|
| `ServiceDown` | critical | Healthcheck eines Dienstes seit 5 min rot | Container in Arcane prüfen, Logs in Grafana *Homelab · Logs* |
| `TargetDown` | warning | Scrape-Ziel seit 5 min weg | Exporter-Container läuft? Netz `obs` / `edge-*`? |
| `LlmHostDown` | warning | Ollama oder LM Studio seit 10 min weg | Mac Studio an? Nach Neustart mit FileVault wartet er aufs Passwort ([Runbook](../mac-studio-llm.md)) |
| `CertExpiringSoon` | warning | TLS-Zertifikat läuft bald ab | Traefik-Log nach `acme` durchsuchen, Cloudflare-Token gültig? |
| `CertProbeFailing` | warning | TLS-Check seit 15 min fehlerhaft | Traefik läuft? Zertifikat in `acme.json`? |
| `ZpoolUnhealthy` | critical | ZFS-Pool nicht `ONLINE` | TrueNAS → Storage, `zpool status -v`, Disk tauschen |
| `PoolSpaceLow` / `PoolSpaceCritical` | warning / critical | Pool wird voll (Werte aus `zpool list`, täglich 03:30) | großen Verbraucher finden (`zfs list -o space`), alte Snapshots |
| `PoolCapacityMissing` | warning | keine Pool-Kapazität seit 30 h | läuft `backup-offsite.sh` in der neuen Fassung? (`/mnt/fast/appdata/node-exporter/textfile/backup-snapshots.prom`) |
| `SmartHealthFailed` | critical | Platte meldet selbst einen drohenden Ausfall (SMART „FAILED“ oder NVMe Critical Warning) | Backup prüfen, Platte sofort ersetzen ([Platten](../nas-smart/README.md#wenn-ein-alarm-kommt)) |
| `SmartDiskErrors` / `SmartDiskErrorsGrowing` | warning / critical | defekte, wartende oder nicht korrigierbare Sektoren bzw. Media Errors; critical, wenn es in 7 Tagen mehr werden | Ersatz besorgen bzw. Platte ersetzen |
| `SmartSelftestFailed` | critical | letzter SMART-Selbsttest nicht bestanden | Platte ersetzen |
| `SmartSelftestOverdue` | warning | kurzer Test über 17 bzw. langer über 45 Tage her (in Betriebsstunden) | Cronjob `nas-smart: SMART-Selbsttests`, `smartctl -a /dev/<platte>` |
| `SmartCrcErrorsGrowing` | warning | neue Übertragungsfehler zwischen Platte und Controller | Platte im Einschub neu einsetzen |
| `NvmeWearHigh` | warning | NVMe zu 80 % abgenutzt | Ersatz einplanen |
| `DiskTemperatureHigh` | warning | Festplatte über 55 °C oder NVMe über 70 °C | Lüfter, Staub, Luftweg |
| `SmartReadFailed` / `SmartMetricsMissing` | warning | keine SMART-Werte von einer bzw. von allen Platten | Cronjob `nas-smart: SMART-Metriken`, Skript von Hand starten |
| `HostMemoryLow` | warning | weniger als 10 % RAM verfügbar (freigebbarer ZFS-Cache zählt als verfügbar) | Dashboard *Container & Stacks*, wer frisst RAM? |
| `ContainerRestartLoop` | warning | Container startet ständig neu | Logs des Containers, meist Konfig oder fehlende Env |
| `ContainerOOMKilled` | warning | Container hat `mem_limit` gesprengt | Limit im `compose.yaml` anheben, wenn der Bedarf echt ist |
| `OffsiteBackupStale` | critical | seit 36 h kein erfolgreiches Offsite-Backup | Cron-Log in TrueNAS, `backup-offsite.sh` von Hand starten |
| `OffsiteBackupStatusMissing` | warning | Backup-Skript liefert keinen Status | Skript auf dem NAS aktuell? ([Backup](../backup/index.md#anderungen-ausrollen)) |
| `ReplicaBackupStale` | warning | lokale Replika zu alt | TrueNAS → Data Protection → Replication, Pool `backup` entsperrt? |
| `BaoSyncStale` | warning | seit 2 h kein Abgleich 1Password → OpenBao | Log von `bao-sync` ([Fehlersuche](../dienste/openbao.md#fehlersuche)); laufende Dienste sind nicht betroffen |
| `BaoSyncValueMissing` | warning | ein Feld aus `secrets.yaml` fehlt in 1Password | Namen im Log von `bao-sync`, Feld anlegen oder Verweis korrigieren |
| `BaoAgentFilesStale` | warning | Dateien unter `/mnt/fast/secrets` sind nicht aktuell | Log von `bao-agent` |
| `AlertmanagerNotificationsFailing` | warning | Telegram nicht erreichbar | Bot-Token und Chat-ID in 1Password `homelab-alerting` |
| `KeycloakLoginFailures` | warning | gehäufte Fehl-Logins in 15 min | in Loki bei `compose_service="keycloak"` nach `LOGIN_ERROR` suchen |
| `KeycloakUserLockedOut` | warning | Konto per Brute-Force-Schutz gesperrt (15 min) | Warst du es nicht, läuft ein Angriff. Quelle in Loki prüfen |
| `Watchdog` | none | feuert **immer**; Herzschlag an healthchecks.io, nie an Telegram | nichts tun. Kommt von healthchecks.io „DOWN“, siehe unten |
| `N8nSsoHookDisabled` | warning | n8n-Keycloak-Login nach Start abgeschaltet, nur noch n8n-Passwort | Grund in Loki (`compose_service="n8n"`, `keycloak-sso`), [n8n](../dienste/n8n.md#keycloak-login) |

!!! note "Quell-IP bei Internet-Logins"
    Logins über den Tunnel zeigen die IP von cloudflared, nicht die des Angreifers (siehe [Roadmap](../roadmap.md)).

## Wenn gar nichts mehr kommt (Dead-Man's-Switch)

Alertmanager läuft auf dem NAS. Fällt das NAS, der Strom oder das Internet aus, kann er nichts melden.
Deshalb feuert der Alarm `Watchdog` ständig, und Alertmanager schickt ihn alle 5 min an
[healthchecks.io](https://healthchecks.io) (Receiver `healthchecks`, URL aus 1Password
`homelab-alerting/hc-watchdog-url`). Bleibt der Ping 10 min aus, schickt healthchecks.io selbst eine
Telegram-Nachricht.

- Check `homelab-watchdog`: Period 5 min, Grace 10 min, Integration Telegram.
- Check `nas-offsite-backup`: Period 1 Tag, Grace 3 h; `backup-offsite.sh` pingt ihn über `HC_PING_URL`
  in `restic-b2.env` (Start, Erfolg, Fehler).
- Alle Abfragen der `ALERTS`-Serie (Dashboards, Homepage, n8n-Tagesbericht) filtern
  `alertname!="Watchdog"`; der CI-Test `scripts/tests/watchdog-hidden.sh` hält das fest.

**Reihenfolge beim Einrichten:** erst den Check bei healthchecks.io anlegen und `hc-watchdog-url` im
1Password-Item `homelab-alerting` setzen (kommt über [OpenBao](../dienste/openbao.md) als Datei), dann
deployen. Fehlt die Datei, startet Alertmanager trotzdem (Platzhalter-URL),
nur der Herzschlag fehlt und healthchecks.io meldet „DOWN“.

Meldet healthchecks.io „DOWN“: NAS per Ping/SSH prüfen, dann Arcane → Stack `observability` → Alertmanager-Log.

Erste Prüfung im Alertmanager: Kennt er den Watchdog überhaupt?

```
sudo docker exec observability-alertmanager-1 wget -qO- localhost:9093/api/v2/alerts | grep -o '"alertname":"[^"]*"' | sort | uniq -c
```

Fehlt `Watchdog`, liegt es an vmalert. vmalert liest `alerts.yml` jede Minute neu (`-configCheckInterval=1m`),
weil Arcane den Container bei reinen Datei-Änderungen nicht neu erstellt. Alertmanager dagegen rendert seine
Config nur beim Start: Nach Änderungen an `alertmanager.tmpl.yml` den Container `observability-alertmanager-1`
von Hand neu starten.

## TrueNAS-eigene Alarme

Plattenfehler, Selbsttests und Temperatur melden die `Smart*`-Regeln oben ([Plattenüberwachung](../nas-smart/README.md)).
Was nur TrueNAS weiß (Scrub-Ergebnisse, fehlgeschlagene Replikationen, Quotas, Updates), schickt sein eigener Alarmdienst
**Telegram** ab Level *Warning* an denselben Chat, unabhängig von Alertmanager und Docker. Den Dienst legt
`nas-smart.py einrichten` an. Prüfen: *System → Alert Settings → Telegram → Send Test Alert*.

## Labor-Cluster

Die k0s-Cluster der Labor-Konsole schreiben über Alloy nach `vm-labor`. `vmalert-labor` wertet dort
`config/alerts-labor.yml` aus und setzt an jeden Alert `quelle=labor`. Was nur im Log steht, prüft der Loki-Ruler
mit `config/loki-rules/fake/labor.yml`, dort steht `quelle: labor` in der Regel. Alertmanager gruppiert diese Alerts je
Cluster; warning/critical gehen wie gewohnt an den n8n-Alert-Erklärer (mit Logs des Clusters: mit Namespace oder Pod alle Zeilen, clusterweit nur Fehlerzeilen; mit Namespace dazu die Kubernetes-Events vom Typ Warning) und an Telegram,
die Meldung beginnt mit `[cluster]`.

| Alert | Wann |
|---|---|
| `LaborNodeNotReady` | Node seit 10 min nicht Ready (critical) |
| `LaborPodCrashLoop` | Container seit 15 min in CrashLoopBackOff |
| `LaborWorkloadUnvollstaendig` | Deployment/StatefulSet/DaemonSet seit 20 min mit fehlenden Replikas |
| `LaborPVCFast` | PVC über 85 % belegt, 15 min |
| `LaborBackupAlt` | letztes CNPG-Backup älter als 36 h (erst nach dem ersten Backup) |
| `LaborRestoreTestFehlgeschlagen` | letzter RestoreTest ist fehlgeschlagen; bleibt bis zum nächsten erfolgreichen Lauf |
| `LaborRestoreTestAusgeblieben` | täglicher RestoreTest (`…-daily`) lief seit über 26 h nicht |
| `LaborTelemetrieStumm` | Konsole sagt „alarmbereit“, aber seit 15 min keine Node-Metriken aus dem Cluster |
| `LaborKonsoleStumm` | vm-labor erreicht `/metrics` der Konsole nicht (Label `cluster: konsole`) |
| `LaborGatewayOperatorAus` | `cilium-operator` hat beim Start die Gateway API nicht gefunden (Log, Loki-Ruler). Neue und geänderte Routen wirken nicht, bestehende laufen weiter. `kubectl -n kube-system rollout restart deploy/cilium-operator`. Die Entwarnung kommt nach 6 h von selbst und belegt keine Reparatur |

**Ruhe:** Die Konsole meldet je Cluster `labor_cluster_alarmbereit`. Während Aufbau, Abbau, Abgleich, einer
gesetzten Ruhe und 10 min danach ist der Wert 0. Dann feuert `LaborRuhig` (geht an keinen Empfänger) und hemmt
alle anderen Labor-Alerts desselben Clusters. Ein Cluster ohne Aufbau ist immer ruhig. Für eine Wartung am
Cluster daher in der Konsole Ruhe setzen, nicht in Alertmanager stummschalten.

## Stummschalten

Alertmanager-UI ist nicht veröffentlicht. Für eine Wartung vom NAS aus:

```bash
docker exec "$(docker ps -qf name=alertmanager)" amtool --alertmanager.url=http://localhost:9093 \
  silence add alertname=ServiceDown --duration=2h --comment="Wartung"
```

## Neue Regel

1. Regel in `config/alerts.yml` (Metrik, NAS), `config/alerts-labor.yml` (Labor-Cluster, mit Label `cluster`) oder `config/loki-rules/fake/` (Log) ergänzen, mit `severity` und
   deutscher `summary`.
2. PR: die CI prüft die Regeln mit `vmalert -dryRun`.
3. Diese Tabelle ergänzen.
