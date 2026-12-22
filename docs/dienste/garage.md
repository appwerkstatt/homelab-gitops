# 21-garage

| | |
|---|---|
| **Zweck** | S3-kompatibler Objektspeicher, vor allem für den Cluster |
| **Adresse** | `https://s3.lab.appsfab.org` (path-style), Admin-API `https://garage-admin.lab.appsfab.org` nur für die Labor-Konsole |
| **Login** | S3-Access-Keys je Bucket; Verwaltung per CLI |
| **Daten** | Metadaten `fast/appdata/garage/meta` (LMDB), Objekte `data/garage/data` |
| **Backup** | **bewusst keins** für die Objekte (Entscheidung 2026-11-21, Cluster wird neu aufgebaut) |
| **Quelle** | [`stacks/21-garage/compose.yaml`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/21-garage/compose.yaml) |

Buckets: `velero`, `artifacts`, `k3s-etcd-backups`, `longhorn-backup`, `loki` (ungenutzt, Loki speichert lokal).
Single-Node, `replication_factor = 1`.

## Betrieb

```bash
docker exec garages3-garage-1 /garage status        # Projekt heißt garages3, nicht garage
docker exec garages3-garage-1 /garage bucket list
```

Nie `docker compose up` ohne `-p garages3`: zwei Garage-Prozesse auf derselben LMDB zerstören die Metadaten.

## Admin-API für die Labor-Konsole

Die Konsole legt je Aufbau einen S3-Schlüssel an und löscht ihn beim Abbau. Zwei Grenzen gelten unabhängig voneinander:

- **Traefik** lässt nur `192.168.80.47` durch und nur diese Aufrufe unter `/v2/`: `CreateBucket`, `GetBucketInfo`, `ListBuckets`,
  `UpdateBucket`, `CreateKey`, `ListKeys`, `DeleteKey`, `AllowBucketKey`. Andere Adressen bekommen 403, andere Pfade 404.
- **Admin-Token `labor-konsole`** hat genau denselben Umfang. `GetKeyInfo` fehlt mit Absicht: Es gibt die Secrets aller Schlüssel aus.

Die Grenze gilt je Aufruf, nicht je Bucket: Wer das Token hat, kann sich jeden Bucket öffnen.

`scripts/secrets-einrichten.sh` legt das Token auf dem NAS an (`/mnt/fast/secrets/_konsole/garage-admin-token`), `--rotate garage`
erneuert es. Bricht das Skript nach dem Anlegen ab, sagt es, wie das übrige Token wegkommt.

```bash
docker exec garages3-garage-1 /garage admin-token list
```

Ein Wechsel zu RustFS ist als [Idee](../ideas/2026-11-21-rustfs-statt-garage.md) dokumentiert.
