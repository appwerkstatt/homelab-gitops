# Kubernetes-Cluster

Ein Kubernetes-Cluster aus Raspberry Pis, gedacht als **Spielwiese zum Lernen, nicht als Produktion**. Er läuft
derzeit nicht (Stand 2026-12-10) und ist kein fester Aufbau mehr, sondern **konfigurierbar**: In der
[Labor-Konsole](../dienste/labor-konsole.md) wählt man pro Pi Basis und Distribution, die Auswahl steht in
[`stacks/31-labor-konsole/profiles.yaml`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/31-labor-konsole/profiles.yaml):

| Profil | Basis | Version |
|---|---|---|
| k0s | RPi OS Lite (Debian 13) | `v1.36.4+k0s.1` |
| Talos | Talos Linux (bringt sein OS mit, nur Pi 4) | `v1.14` |

Welche Komponenten (ArgoCD, Longhorn, Demo-Apps …) laufen, hängt vom Aufbau ab. Die Admin-Startseite zeigt deshalb
nur das Pi-Labor; wie Cluster-Dienste später automatisch dort erscheinen, beschreibt das
[Konzept Homepage für den Cluster](../ideas/2026-12-10-homepage-cluster.md). Der frühere Cluster-Code liegt im
Forgejo-Repo `christian/cluster`, die Konsole in `christian/labor-konsole`.

| Nodes | Adresse |
|---|---|
| 4 × Raspberry Pi 4 | `192.168.80.41–.44` |
| 4 × Raspberry Pi 5 | `192.168.80.51–.54` |

## Was der Cluster vom NAS nutzt

| Dienst | Wofür |
|---|---|
| Keycloak (`auth.appsfab.org`) | SSO für Cluster-Dienste (je nach Aufbau ArgoCD, Grafana, Longhorn, Demo-Apps) |
| Zot (`registry.lab`) | eigene Images, Login mit Robot `pull` |
| Registry-Cache (`mirror.lab`) | Docker-Hub-Images |
| Garage (`s3.lab`) | etcd- und Longhorn-Backups, Velero |
| Labor-Konsole (`konsole.lab`) | Register der Pis, Netboot, PoE-Neustart |
| NFS | Node-Exporte, auf die Node-IPs beschränkt |

## Vor dem nächsten Aufbau offen

- Branch `feat/zot-pull-auth` im Cluster-Repo (lokal auf dem Mac, noch nicht gepusht): `registries.yaml` mit
  Auth für den Zot-Benutzer `pull` (war für k3s gebaut; für k0s/Talos gilt dasselbe Prinzip in deren Registry-Config).
- `zot-pull-password` muss auf die NAS-Freigabe `/mnt/data/provisioning/control`.

Ohne beides können die Nodes nicht aus Zot ziehen.

## Talos auf dem Pi 5

Das Image-Factory-Profil `rpi_5` funktioniert ab Talos 1.12.4. Vorher das EEPROM aktualisieren und zuerst von SD
booten; NVMe-Boot ist noch wackelig.
