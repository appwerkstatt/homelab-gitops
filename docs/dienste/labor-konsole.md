# 30-labor-boot · 31-labor-konsole

| | |
|---|---|
| **Zweck** | Pi-Labor: Hardware-Register, Discovery per Netboot, PoE-Neustart über UniFi, MCP für Agenten (Custom-App, ersetzt `30-netboot`) |
| **Adresse** | Konsole `https://konsole.lab.appsfab.org` (`.47`); Proxy-DHCP + bootd `192.168.80.49` |
| **Login** | Keycloak-OIDC (Client `labor-konsole`); destruktive Aktionen nur `lab-admins`. MCP `/mcp` per Client-Credentials (Client `claude-code`) |
| **Daten** | `fast/appdata/labor-konsole` (SQLite, Ereignis-Log), `data/provisioning/labor-boot` (Netboot-Set, Cache) |
| **Backup** | Litestream repliziert die DB laufend nach Garage (Bucket `labor-konsole`); Tier 2 für das Dataset (Snapshots + lokale Replika). Kein Offsite: Garage selbst wird nicht gesichert |
| **Quelle** | Code: `git.appsfab.org/christian/labor-konsole`; Stacks: [`stacks/30-labor-boot/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/30-labor-boot), [`stacks/31-labor-konsole/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/31-labor-konsole) |

## Bausteine

| Dienst | Aufgabe |
|---|---|
| dnsmasq (labor-boot) | nur Proxy-DHCP auf `.49`, die IP vergibt weiter der CGU |
| bootd (labor-boot) | TFTP/HTTP im Netz-Namespace von dnsmasq. Fragt die Konsole über `http://192.168.80.47:8080/internal`, cached die Antwort, ohne Konsole bootet der Pi von seiner Disk |
| konsole (labor-konsole) | Go-Web-App unter Litestream. Register per Event Sourcing in SQLite, Datastar-UI, MCP-Endpunkt |

Beide Stacks hängen nur im macvlan `vlan80`. Traefik (`.48`) erreicht die Konsole dort, `/internal` ist im
Router ausgeschlossen. Secrets kommen als Dateien aus OpenBao: `bao-agent` schreibt sie nach `/mnt/fast/secrets/<gruppe>`, jeder
Container bindet nur seinen Ordner als `/run/secrets` ein ([OpenBao](openbao.md#dateien-fur-die-nas-dienste)). Die alten Werte bleiben bis zum
Gate E2a in der Arcane-Env. Rückweg bis dahin: den Umstellungs-PR zurücknehmen.
Images aus Zot (`localhost:5000/library/labor-*`, Git-SHA-Tag). Forgejo Actions baut sie bei jedem Merge auf `main`
des Code-Repos (`.forgejo/workflows/images.yml`, Runner-Label `docker`, Push als Robot `ci`).

## Einrichten

1. 1Password-Item `homelab-labor-konsole` mit den Feldern aus `stacks/24-openbao/config/secrets.yaml` anlegen
   (Garage-Key nur für den Bucket). `internal-token` und `session-key` erzeugt `bao-sync` selbst:
   ```sh
   garage bucket create labor-konsole
   garage key create labor-konsole
   garage bucket allow --read --write --owner labor-konsole --key labor-konsole
   ```
2. Auf dem NAS: `mkdir -p /mnt/fast/appdata/labor-konsole && chown 10001:10001 /mnt/fast/appdata/labor-konsole`
   und `mkdir -p /mnt/data/provisioning/labor-boot` (Netboot-Set unter `discovery/`).
3. Inventar einmalig importieren (idempotent, nur `inventory.yaml`, keine Secrets):
   ```sh
   cp inventory.yaml /mnt/fast/appdata/labor-konsole/
   docker run --rm -u 10001 -v /mnt/fast/appdata/labor-konsole:/data --entrypoint konsole \
     localhost:5000/library/labor-konsole:<tag> import-inventory -db /data/konsole.db -actor user:christian /data/inventory.yaml
   ```
4. Arcane: **traefik** und **keycloak** deployen (Env von keycloak neu rendern), dann Gitsync-Apps
   **labor-konsole** und **labor-boot** anlegen, Env nur `LAB_DOMAIN`. Vorher müssen die Dateien unter `/mnt/fast/secrets/{labor-konsole,katalog-sync,labor-boot}`
   liegen, sonst legt Docker leere Ordner an und die Konsole startet nicht.
   Vorher den M0-Stack `m0-netboot` stoppen, er belegt `.49`.
5. Prüfen: Login klappt, Rack zeigt alle Pis, Lampe „UniFi“ grün; `curl http://192.168.80.47:8080/internal/boot/x`
   ohne Token → 401; über `konsole.lab` → 404; `garage bucket info labor-konsole` zeigt Objekte unter `konsole/`.

## Baukasten-Editor (M3-5 B1) einrichten

Die Konsole öffnet PRs in `labor-katalog` über ein eigenes Forgejo-Konto. Sie mergt nie. Einmalig:

1. Forgejo: lokales Konto `labor-konsole`. Als Mitarbeiter mit **Schreiben** nur in `labor-katalog` eintragen.
   Branch-Schutz auf `main`: Push- und Merge-Whitelist nur `christian`.
2. Token: Die Web-Anmeldung läuft über Keycloak, Basic-Auth ist aus. Deshalb per CLI im Container erzeugen und
   direkt nach 1Password legen (Feld `katalog-write-token` im Item `homelab-labor-konsole`):
   `ssh truenas.server "sudo docker exec -u git forgejo-forgejo-1 forgejo admin user generate-access-token --username labor-konsole --token-name <name> --scopes write:repository --raw"`.
   Das Token ist nicht auf ein Repo begrenzt. Die Grenze ist allein das Mitarbeiter-Recht, deshalb `labor-konsole`
   nirgends sonst eintragen.
3. Warten, bis `/mnt/fast/secrets/labor-konsole/katalog-write-token` da ist (höchstens 17 min), dann die Konsole neu starten.

## Cluster bauen (M2a) einrichten

Die Konsole baut Cluster aus dem Katalog-Repo `labor-katalog` (Entwürfe, Profile, Bausteine). Einmalig:

1. Forgejo: Token für `christian` mit **nur** `read:repository` anlegen, als Feld `katalog-token` in das
   1Password-Item `homelab-labor-konsole` legen. `bao-sync` und `bao-agent` bringen es auf das NAS (höchstens 17 min).
2. **Erst `labor-konsole`, dann `labor-boot` deployen.** Die Konsole legt `/mnt/fast/appdata/labor-konsole/install-cache`
   an; `labor-boot` mountet den Ordner nur lesend. In der anderen Reihenfolge legt Docker ihn als root an und
   „Image holen“ scheitert (Abhilfe: `chown 10001:10001` auf den Ordner).
3. Den SSH-Schlüssel für die Nodes erzeugt die Konsole beim ersten Start selbst
   (`/mnt/fast/appdata/labor-konsole/ssh/`). Er bleibt auf dem NAS; geht er verloren, entsteht ein neuer und die
   Cluster werden neu gebaut.
4. Netboot-Sets mit dem neuen Agenten bauen und kopieren (im Repo `labor-konsole`): `make initramfs`, dann `out/discovery/`
   und `out/install/` nach `/mnt/data/provisioning/labor-boot/`. Danach je Pi 5 einmal „Neu erkennen“, damit das
   Register die Seriennummern der Disks kennt.
5. Prüfen: Seite „Cluster“ zeigt die Entwürfe mit Katalog-Commit; `docker logs labor-konsole-katalog-sync-1` zeigt
   einen erfolgreichen Sync; nach „Image holen“ liefert `curl -I http://192.168.80.49:8080/files/install/cache/<datei>` 200.

Wo was liegt (alles unter `/mnt/fast/appdata/labor-konsole`): `katalog/` (Checkout), `install-cache/` (Images),
`ssh/` (Schlüssel), `kubeconfig/` und `build/` (je Cluster). Litestream sichert davon nur `konsole.db`.

## Status für die Homepage

`GET /api/status` liefert nur Zahlen und Zustände (Cluster-Profil, Version, Zustand `aus`/`baut`/`laeuft`/`gestoert`,
Pis gesamt/online/übernommen, Abweichungen, UniFi). Auth per eigenem Bearer-Token aus `KONSOLE_STATUS_TOKEN_FILE`
(1Password `homelab-labor-konsole/status-token`); ohne Token-Datei
antwortet der Endpunkt 404, mit falschem Token 401. `homepage-admin` nutzt denselben Wert als
`HOMEPAGE_VAR_KONSOLE_TOKEN` für das Widget an der Kachel Labor-Konsole. „Online“ heißt: UniFi misst Strom am PoE-Port.
Bis M2a ist kein Pi einem Cluster zugeordnet, deshalb meldet die API dort immer `aus`.

## Claude Code als MCP-Client

Standard ist die Anmeldung per OAuth über den öffentlichen Client `claude-code-mcp` (Realm AppsFab, PKCE,
Callback `http://localhost:33418/callback`). Einmal eintragen:

```sh
claude mcp add --scope user --transport http --client-id claude-code-mcp --callback-port 33418 labor-konsole https://konsole.lab.appsfab.org/mcp
```

Dann in Claude Code `/mcp` → `labor-konsole` → „Anmelden“; der Browser öffnet den Login von Keycloak, Claude Code
erneuert das Token danach selbst. Die Konsole findet den Realm über `/.well-known/oauth-protected-resource/mcp` und
lässt nur Mitglieder von `lab-admins` (`KONSOLE_ADMIN_GROUP`) zu. Aktionen stehen im Ereignis-Log als
`agent:claude-code-mcp/<benutzername>`. Voraussetzung: ein Konsolen-Tag mit OAuth für `/mcp` und `claude-code-mcp` in
`KONSOLE_MCP_CLIENTS`.

Für Skripte bleibt der Weg über Client Credentials (Client `claude-code`, Service-Account):

```sh
TOKEN=$(curl -s -d grant_type=client_credentials -d client_id=claude-code \
  -d client_secret="$(op read 'op://AppsFab/homelab-labor-konsole/mcp-claude-code-secret')" \
  https://auth.appsfab.org/realms/AppsFab/protocol/openid-connect/token | jq -r .access_token)
claude mcp add --transport http labor-konsole https://konsole.lab.appsfab.org/mcp --header "Authorization: Bearer $TOKEN"
```

Das Token gilt 8 Stunden. Aktionen über MCP stehen im Ereignis-Log als `agent:claude-code`.

## Stolperfallen

- Die Arcane-Registry muss exakt `localhost:5000` heißen, sonst findet Arcane keine Credentials für den Pull.
- Neues Image: Den Tag aus dem Forgejo-Lauf in `stacks/31-labor-konsole/compose.yaml` per PR hochziehen (bootd nur,
  wenn sich `cmd/bootd` geändert hat); `check-images.sh` überspringt `localhost:*`.
- Ein geänderter Wert liegt nach höchstens 17 min als Datei auf dem NAS. Beim Start gelesene Werte wirken erst nach einem Neustart
  des Containers, **nie während eines laufenden Aufbaus**.
- blackbox sitzt im Bridge-Netz und erreicht `.47` im macvlan nicht (Hairpin). Die Probe `probe-konsole` läuft deshalb
  über Traefik (Alias `konsole.lab` in `edge-obs`), Alarm `ServiceDown`. bootd/dnsmasq auf `.49` haben keine Probe.
- Die DB nie von Hand löschen, solange Litestream nicht repliziert hat: beim Start ohne DB holt `start.sh` sie aus Garage.
