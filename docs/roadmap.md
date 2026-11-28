# Roadmap und offene Punkte

Stand: 2026-11-28 (Expert-Review, Plan `docs/plans/2026-11-28-review-massnahmen.md`). Was hier steht, ist **nicht** umgesetzt. Erledigtes wandert in die jeweilige Seite.

## Geplant oder angeboten

| Thema | Worum es geht | Nächster Schritt |
|---|---|---|
| Cluster-Neuaufbau | Pi-Cluster als Lern-Spielwiese neu aufsetzen | Branch `feat/zot-pull-auth` pushen, `zot-pull-password` auf die Control-Freigabe ([Cluster](extern/cluster.md)) |
| Restore-Drill | einmal im Quartal Dump und Datei aus B2 zurückholen | `scripts/restore-drill.sh` auf dem Mac, Ergebnis in [Restore üben](backup/restore.md#restore-uben) |
| B2-Key ohne Löschrecht | Offsite-Backup gegen ein kompromittiertes NAS schützen | Spike + Umstellung nach [`docs/nas-backup/README.md`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/README.md) |
| Plattenwarnung | SMART, Scrub und Temperatur melden, bevor ein Pool degradiert | TrueNAS-Alarmdienst Telegram ([Alarme](monitoring/alerts.md#truenas-eigene-alarme)) |
| USV | sauberer Shutdown bei Stromausfall | klären, ob eine da ist; sonst NUT in TrueNAS |
| Kante bei Cloudflare | Rate-Limit für `auth`, Geo-Filter, Header-Auth für n8n-Webhooks | [cloudflared](dienste/cloudflared.md#schutz-an-der-cloudflare-kante) |
| Passkeys neu registrieren | alte Passkeys von `auth.lab` gelten nicht mehr | in der Account-Konsole löschen und neu anlegen; SSO von ArgoCD/Grafana/Longhorn testen, sobald der Cluster läuft |

## Ideen

| Idee | Wann wieder anschauen |
|---|---|
| [RustFS statt Garage](ideas/2026-11-21-rustfs-statt-garage.md) | beim Cluster-Neuaufbau, oder wenn Object Lock/Versionierung oder eine Web-Konsole gebraucht werden |
| Eigenes UniFi-VLAN „Sandbox“ | NIC 2 der Sandbox-VM aus dem Server-VLAN holen, nur Internet erlauben |
| Echte Client-IP bei Tunnel-Logins | Traefik `CF-Connecting-IP` vertrauen, damit Keycloak und Alarme die Angreifer-IP zeigen |
| Source-Routing auf dem NAS | Antworten für `192.168.40.168` über `enp6s0` statt `enp3s0` schicken |
| kcc-Update | `webAuthnPolicyPasswordlessResidentKey` statt des veralteten Felds, sobald keycloak-config-cli es kennt |
| Zensical statt MkDocs Material | Material for MkDocs wird ab 2027-05-05 nicht mehr gepflegt; Nachfolger Zensical liest dieselbe `mkdocs.yml` |
| OpenTelemetry-Collector | ist im Observability-Stack vorbereitet, aber aus (Config fehlt) |

## Bewusst nicht

| Thema | Grund |
|---|---|
| Backup für Garage (`data/garage`) | Cluster wird neu aufgebaut, alte Cluster-Backups sind wertlos (Entscheidung 2026-11-21) |
| Backup für Zot | Images sind aus Forgejo neu baubar |
| Cloud-LLM für n8n | alles lokal auf dem Mac Studio |
| Karakeep, Lern-Dienste (Anki, Open WebUI fürs Studium) | kein Bedarf |
