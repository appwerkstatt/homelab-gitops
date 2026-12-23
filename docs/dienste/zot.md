# 22-harbor (Zot)

| | |
|---|---|
| **Zweck** | Private OCI-Registry für eigene Images (labor-konsole, labor-bootd u. a.). **Kein** Harbor, Ordnername historisch |
| **Adresse** | `https://registry.lab.appsfab.org`; NAS-lokal `localhost:5000` (so heißt auch der Arcane-Registry-Eintrag) |
| **Login** | kein anonymer Zugriff. UI per Keycloak; CLI per Zot-API-Key; Robots `ci` (Push) und `pull` (Lesen) per htpasswd |
| **Daten** | `data/harbor/zot` (Ordner, kein Dataset) |
| **Backup** | **bewusst keins**: die Images sind aus Forgejo neu baubar |
| **Quelle** | [`stacks/22-harbor/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/22-harbor) |

**Aufräumen:** Retention in `zot.json` behält pro Repo die 10 neuesten Tags plus alles, was in den letzten
30 Tagen gepullt wurde; der Rest wird gelöscht und per GC freigegeben (täglich). So füllt Zot die Platte nicht.

Extras: Suche, Trivy-CVE-Scan, scrub. Arcane-Projekt `registryzot`, Container `registryzot-zot-1`.
Docker-Hub-Images cached der getrennte [Registry-Cache](registry-cache.md).

## Rechte

| Wer | Wie | Rechte |
|---|---|---|
| Keycloak `lab-admins` | UI (OIDC) / API-Key | lesen, schreiben, löschen |
| Keycloak `devs` | UI (OIDC) / API-Key | lesen |
| `ci` | htpasswd | Push |
| `pull` | htpasswd | lesen (NAS über Arcane-Registry-Credentials, Cluster über `registries.yaml`) |

Einrichtung und Rollback: [README](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/22-harbor/README.md).

## Stolperfallen

- Das Client-Secret lesen Zot (Gruppe `zot`) und Keycloak (Gruppe `keycloak-config`) als Datei aus OpenBao, beide aus demselben 1Password-Feld.
- Zot liest das htpasswd nur beim Start.
