# NAS Backup — operational scripts (midclt-as-code)

Reproducible TrueNAS backup config for the homelab. These scripts ARE the source of
truth: TrueNAS middleware config (snapshot tasks, cron, shares) lives only in the
config DB and is lost on an OS reinstall — re-running `deploy.sh` recreates it.

See the strategy: [`../specs/2026-06-05-nas-backup-strategy-design.md`](../specs/2026-06-05-nas-backup-strategy-design.md).

## Phase 1 — local snapshots + config export

Deploy (or re-deploy after a reinstall):

```bash
# from a machine that can reach the NAS:
scp -r docs/nas-backup root@192.168.80.50:/mnt/backup/scripts/
ssh root@192.168.80.50 'bash /mnt/backup/scripts/nas-backup/deploy.sh'
```

What it creates (all idempotent):
- **Periodic Snapshot Tasks** per `snapshot-tasks.py` (`SPECS` table) — naming `auto-%Y-%m-%d_%H-%M`.
- **Nightly cron 02:30** running `config-export.sh` → `/mnt/backup/dumps/truenas-config/`.

Verify:
```bash
midclt call pool.snapshottask.query | python3 -m json.tool   # tasks present
zfs list -t snapshot -o name | grep auto-                    # snapshots materialising
ls -l /mnt/backup/dumps/truenas-config/                      # config tarballs
```

## Alerts

Channel: **Telegram** via Alertmanager (stack `20-observability`, 2026-11). `backup-offsite.sh`
writes `homelab_backup_last_success_timestamp_seconds` to the node-exporter textfile dir
(`/mnt/fast/appdata/node-exporter/textfile/backup.prom`); vmalert fires `OffsiteBackupStale`
after 36 h without a successful run. It also writes `backup-offsite-stats.prom` (size, upload, duration of the
last run; on Sundays restic check time and repo size) and `backup-snapshots.prom` (snapshot count and newest
snapshot per source dataset) for the n8n Backup-Wochenbericht. After updating the script, re-copy it to
`/mnt/backup/scripts/nas-backup/` (see Deploy above). ZFS pool health and pool space are
alerted from node-exporter as well. TrueNAS' own alert UI stays as a second line.

## Phase 2 — local cross-disk replication

`replication-tasks.py` (run by `deploy.sh`) creates one LOCAL PUSH replication task per
Tier 1+2 source on the `fast`/`data` mirrors → `backup/replica/<source>` on the separate
6 TB `backup` disk (Copy 2 of 3-2-1), daily at 04:30 (not 04:00: the daily middlewared-restart cron runs then and kills running replications), replicating the Phase-1 `auto-`
snapshots, destination `readonly`.

**Encryption:** the `backup` pool is encrypted and `data`/`fast` are not, so each replica
is created encrypted, **inheriting the backup-pool key** (`encryption_inherit`). The key
lives in the TrueNAS config (and is captured by the nightly config-export), so the replicas
unlock automatically with the pool. Restore note: a replica is only readable while the
`backup` pool is unlocked.

Verify:
```bash
midclt call replication.query | python3 -c "import sys,json;[print(t['name'],t['state']['state']) for t in json.load(sys.stdin)]"
zfs list -r -o name,used,readonly,encryptionroot backup/replica
```

## Phase 3 — offsite (restic → Backblaze B2)

`backup-offsite.sh` (TrueNAS cron, 03:30 daily) takes app-consistent dumps —
`pg_dump` of keycloak + paperless + plane + n8n (via `docker exec`, local trust) and `forgejo dump`
(tar.zst) into `/mnt/backup/dumps/<app>/` — then runs `restic` (`docker run --rm
restic/restic`) to back up the **Tier-1 set** (`/mnt/backup/dumps` incl. the TrueNAS
config-export, `/mnt/data/paperless/{media,export}`, `/mnt/fast/appdata/plane/uploads`, `/mnt/data/homes`,
`/mnt/backup/HomeFolders`) to B2. Encrypted + deduplicated; retention 14 daily / 8 weekly
/ 12 monthly, grouped by host+tag (adding a source doesn't orphan old snapshots). Dumps are
packed with `zstd --rsyncable` so restic can dedupe them across days. Sundays also run
`restic check --read-data-subset=5%`. Bulk (Time Machine, media) stays local by design (100-Mbit uplink).

### One-time B2 setup
1. Create a **private B2 bucket** (e.g. `appsfab-nas-offsite`).
2. Create an **application key restricted to that bucket** (read+write). Note `keyID` + `applicationKey`.
3. Generate a long restic passphrase (`openssl rand -base64 32`); store it in 1Password.
4. On the NAS, create `/mnt/fast/appdata/_secrets/restic-b2.env` (root, `chmod 600`) from
   `restic-b2.env.example` with the real values. (Also in 1Password.)
5. Deploy: `bash /mnt/backup/scripts/nas-backup/deploy.sh` (registers the cron); first run:
   `bash /mnt/backup/scripts/nas-backup/backup-offsite.sh`.

### Restore (sketch)
```bash
# with the same env file present:
docker run --rm -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY \
  -v /restore/target:/restore restic/restic:0.18.0 restore latest --target /restore
# DB: zstd -d keycloak/<ts>.sql.zst | docker exec -i keycloak-keycloak-db-1 psql -U "$POSTGRES_USER" -d keycloak
```

### Key ohne Löschrecht (Review 2026-11-28, #1)

Das NAS pruned nicht mehr. Umstellung, einmalig:

1. **Spike** mit Wegwerf-Bucket (Plan `docs/plans/2026-11-28-review-massnahmen.md`, Task A1) und einem
   Key ohne `deleteFiles`. Erst wenn alles davon passt, den echten Key tauschen:
    - zwei `restic backup` nacheinander → beide Exit 0;
    - `restic check` → Exit 0 (braucht einen exklusiven Lock);
    - ein Lauf über 25 min (Lock-Refresh alle 5 min ersetzt die Lock-Datei);
    - danach `restic list locks` → keine liegengebliebenen Locks (sonst scheitern spätere Läufe);
    - `restic forget --keep-last 1`: scheitert es, oder versteckt restic die Dateien nur (B2 *hide*)?
   Ergebnis hier eintragen.
2. Im echten Bucket Lifecycle „Keep prior versions for 30 days“ setzen.
3. Neuer NAS-Key: `listBuckets,listFiles,readFiles,writeFiles`, nur dieser Bucket → 1Password
   `homelab-backup` + `/mnt/fast/appdata/_secrets/restic-b2.env`. Alten Key in B2 löschen.
4. Prune-Key mit allen Rechten → nur 1Password (`homelab-backup/b2-prune-key-id`, `…/b2-prune-key`),
   dazu `restic-repository` und `restic-password` im selben Eintrag.
5. Skripte ausrollen (`deploy.sh`), monatliche Erinnerung für `restic-prune.sh`.
6. Prüfen: **nicht** mit `restic forget` am echten Repo (kann Snapshots verstecken oder einen Lock
   zurücklassen). Stattdessen im B2-Web die Capabilities des NAS-Keys ansehen, oder mit dem NAS-Key eine
   Dummy-Datei hochladen und `b2 delete-file-version` darauf versuchen → muss verweigert werden.

**Spike-Ergebnis (2026-11-28, restic 0.20.0, Bucket `appsfab-restic-spike`, Key ohne `deleteFiles`):**
`init`, zwei `backup` und `check` (exklusiver Lock) mit rc 0; ein 27-Minuten-Lauf hielt den Lock per Refresh;
danach `list locks` leer. restic **versteckt** statt zu löschen: jede Lock- und jede vergessene
Snapshot-Datei steht in `b2 ls --versions` zweimal (Upload + Hide-Marker); `forget --keep-last 1` lief mit
rc 0 und „entfernte“ 2 Snapshots, die als Versionen erhalten blieben. Folge: Variante „Key ohne
Löschrecht + Lifecycle 30 Tage“ funktioniert. Ein kompromittiertes NAS kann Snapshots verstecken, aber
nicht löschen; deshalb hat `restic-prune.sh` den Snapshot-Guard (`MIN_SNAPSHOTS`).

## Later phases (separate plans)
- Phase 4 — Velero→Garage + fold `velero` bucket into B2 + first restore drill.

(Phases 1–3 are implemented above: snapshots + config-export, local cross-disk replication, and offsite restic→B2.)
