# Roadmap und offene Punkte

Stand: 2026-11-29 (nach Expert-Review 2026-11-28, Plan `docs/plans/2026-11-28-review-massnahmen.md`, und erstem Restore-Drill). Was hier steht, ist **nicht** umgesetzt. Erledigtes wandert in die jeweilige Seite.

## Geplant oder angeboten

| Thema | Worum es geht | Nächster Schritt |
|---|---|---|
| Cluster aufbauen | konfigurierbarer Pi-Cluster (k0s oder Talos über die Labor-Konsole) | Zot-Pull-Auth für k0s/Talos, `zot-pull-password` auf die Control-Freigabe ([Cluster](extern/cluster.md)) |
| Homepage für den Cluster | Cluster-Dienste melden sich selbst (Discovery), Status aus der Konsole | Stufe 2 oder 3 aus dem [Konzept](ideas/2026-12-10-homepage-cluster.md) |
| Nächster Restore-Drill | quartalsweise, zuletzt 2026-11-29 | um 2027-02: `scripts/restore-drill.sh` auf dem Mac, Ergebnis in [Restore üben](backup/restore.md#restore-uben) |
| Plattenwarnung | SMART, Scrub und Temperatur melden, bevor ein Pool degradiert | TrueNAS-Alarmdienst Telegram ([Alarme](monitoring/alerts.md#truenas-eigene-alarme)); Einrichtung im Repo nicht nachvollziehbar, „Send Test Alert“ prüfen |
| USV | sauberer Shutdown bei Stromausfall | klären, ob eine da ist; sonst NUT in TrueNAS |
| Kante bei Cloudflare | Rate-Limit für `auth`, Geo-Filter | Regeln stehen in [cloudflared](dienste/cloudflared.md#schutz-an-der-cloudflare-kante); im Dashboard anlegen bzw. mit dem `429`-Test prüfen |
| TrueNAS härten | 2FA, HTTPS-Umleitung, SSH ohne Passwort (`SECURITY.md` K) | in TrueNAS einschalten, Prüfschritte im Review-Plan (Teil 2) |
| UniFi-Regeln | Sandbox-VM nur ins Internet, Cluster-VLAN nur zu den nötigen NAS-Ports (`SECURITY.md` I, L) | vor dem Cluster-Neuaufbau |
| Mac-Studio-pf | Ollama/LM Studio nur fürs NAS (`SECURITY.md` J) | zurückgestellt; [Runbook](mac-studio-llm.md#2-firewall-nur-das-nas-darf-auf-11434) |
| Alte SOPS-Secrets | stehen verschlüsselt in der Git-Historie des öffentlichen Repos (`SECURITY.md` M) | age-Key vernichten oder die Werte rotieren |
| Passkeys neu registrieren | alte Passkeys von `auth.lab` gelten nicht mehr | in der Account-Konsole löschen und neu anlegen; SSO der Cluster-Dienste testen, sobald ein Cluster läuft |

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

## Erledigt (Auszug)

| Thema | Wann | Wo beschrieben |
|---|---|---|
| B2-Key ohne Löschrecht, Prune nur vom Mac | 2026-11-28 | [Backup](backup/index.md#offsite-im-detail) |
| Dead-Man's-Switch (healthchecks.io) | 2026-11-28 | [Alarme](monitoring/alerts.md#wenn-gar-nichts-mehr-kommt-dead-mans-switch) |
| Erster Restore-Drill | 2026-11-29 | [Drill-Protokoll](backup/restore.md#drill-protokoll) |

## Bewusst nicht

| Thema | Grund |
|---|---|
| Backup für Garage (`data/garage`) | Cluster wird neu aufgebaut, alte Cluster-Backups sind wertlos (Entscheidung 2026-11-21) |
| Backup für Zot | Images sind aus Forgejo neu baubar |
| Cloud-LLM für n8n | alles lokal auf dem Mac Studio |
| Karakeep, Lern-Dienste (Anki, Open WebUI fürs Studium) | kein Bedarf |
