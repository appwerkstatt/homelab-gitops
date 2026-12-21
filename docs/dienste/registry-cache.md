# 23-registry-cache

| | |
|---|---|
| **Zweck** | Pull-Through-Caches für Docker Hub, ghcr.io, quay.io und registry.k8s.io (spart Rate-Limit, Bandbreite und Zeit beim Aufbau der Labor-Cluster) |
| **Adressen** | `https://mirror.lab.appsfab.org` (Docker Hub), `https://ghcr-mirror.lab.appsfab.org`, `https://quay-mirror.lab.appsfab.org`, `https://k8s-mirror.lab.appsfab.org`; NAS-Daemon nur Docker Hub über `127.0.0.1:5001` |
| **Login** | keiner, aber nur aus VLAN 80 und 10 (`MIRROR_ALLOWED_CIDRS`), sonst 403 |
| **Daten** | `data/registry-cache`, `data/registry-cache-ghcr`, `-quay`, `-k8s` (Cache, 7 Tage TTL) |
| **Backup** | bewusst keins |
| **Quelle** | [`stacks/23-registry-cache/compose.yaml`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/23-registry-cache/compose.yaml) |

Je Quelle läuft eine eigene Instanz von `registry` im proxy-Modus; eine Instanz kann nur eine Quelle (Spike 2026-06,
[Spec](../specs/2026-06-06-registry-cache-redesign-design.md)). Nur der Docker-Hub-Cache meldet sich an der Quelle an
(Token `homelab-dockerhub`), die anderen ziehen anonym. Alles ist strikt von Zot getrennt. Die Arcane-App heißt `registry-cache`.

## Nutzer

- **Labor-Pis (k0s):** containerd bekommt per cloud-init eine `hosts.toml` je Quelle (labor-katalog, Profil k0s,
  `/etc/k0s/containerd.d/certs.d/<quelle>/hosts.toml`). Antwortet ein Cache nicht, zieht containerd direkt von der Quelle.
- **Mac-Runner und NAS-Daemon:** nur Docker Hub (`registry-mirrors`).

## Prüfen

```sh
curl -s -o /dev/null -w '%{http_code}\n' https://ghcr-mirror.lab.appsfab.org/v2/   # 200 aus VLAN 80/10
ssh truenas.server 'sudo -n docker logs registry-cache-ghcr-1 2>&1 | tail -20'   # Pulls der Pis
```

Die blackbox-Probes `http://<dienst>:5000/v2/` (Job `probe-http`) melden einen ausgefallenen Cache im Dashboard „Homelab · Dienste“.
