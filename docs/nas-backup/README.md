# Backup-Skripte (midclt-as-code)

Die TrueNAS-Konfiguration für Snapshots, Replikation und Cronjobs lebt nur in der Konfig-Datenbank des NAS und
wäre nach einer Neuinstallation weg. Diese Skripte **sind** deshalb die Quelle der Wahrheit: `deploy.sh` legt
alles idempotent neu an. Was die Stufen bedeuten und wann was läuft, steht unter [Backup](../backup/index.md),
das Zurückholen unter [Wiederherstellung](../backup/restore.md).

| Datei | Läuft wo | Aufgabe |
|---|---|---|
| [`deploy.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/deploy.sh) | NAS, von Hand | legt Snapshot-Tasks, Replikation und die Cronjobs (02:30, 03:30) an, idempotent |
| [`snapshot-tasks.py`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/snapshot-tasks.py) | NAS (über `deploy.sh`) | periodische Snapshots je Dataset (Tabelle `SPECS`), Namensschema `auto-%Y-%m-%d_%H-%M` |
| [`replication-tasks.py`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/replication-tasks.py) | NAS (über `deploy.sh`) | lokale Replikation Tier 1 + 2 nach `backup/replica`, täglich 04:30 |
| [`config-export.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/config-export.sh) | NAS, Cron 02:30 | TrueNAS-Konfig-Export nach `/mnt/backup/dumps/truenas-config/` |
| [`backup-offsite.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/backup-offsite.sh) | NAS, Cron 03:30 | DB-Dumps, restic → B2, sonntags `restic check`, Textfile-Metriken, healthchecks.io-Ping |
| [`restic-prune.sh`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/restic-prune.sh) | Mac, monatlich von Hand | `forget --prune` mit dem Prune-Key aus 1Password, Snapshot-Guard `MIN_SNAPSHOTS` |
| `restic-b2.env.example` | Vorlage | Aufbau von `/mnt/fast/appdata/_secrets/restic-b2.env` (NAS-Key, Repo, Passwort, optional `HC_PING_URL`) |
| [`restic-prune.env.tpl`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-backup/restic-prune.env.tpl) | Mac | `op://`-Referenzen für `op run` (Prune, Restore-Drill, Restore aus B2) |

## Ausrollen

Die Dateien auf dem NAS gehören root, der SSH-Benutzer ist nicht root. Deshalb über `/tmp` und `sudo install`
(vom Mac, im Repo):

```bash
scp -r docs/nas-backup truenas.server:/tmp/
ssh truenas.server 'sudo install -d /mnt/backup/scripts/nas-backup && sudo install -m 755 /tmp/nas-backup/*.sh /tmp/nas-backup/*.py /mnt/backup/scripts/nas-backup/ && sudo bash /mnt/backup/scripts/nas-backup/deploy.sh'
```

Nach einer Neuinstallation von TrueNAS genügt derselbe Aufruf; vorher die Konfiguration aus dem Export
einspielen, wenn sie da ist ([Neuaufbau](../betrieb/neuaufbau.md)).

Prüfen:

```bash
midclt call pool.snapshottask.query | python3 -m json.tool | grep -c dataset    # Snapshot-Tasks
midclt call replication.query | python3 -c "import sys,json;[print(t['name'],t['state']['state']) for t in json.load(sys.stdin)]"
zfs list -r -o name,used,readonly,encryptionroot backup/replica
ls -l /mnt/backup/dumps/truenas-config/ /mnt/backup/dumps/*/ | tail
```

## Stufe 1: lokale Snapshots und Konfig-Export

Snapshot-Tasks nach `SPECS` in `snapshot-tasks.py` (Zeiten und Aufbewahrung: [Backup → Stufen](../backup/index.md#stufen)).
Der Konfig-Export um 02:30 enthält auch den Schlüssel des verschlüsselten Pools `backup`.

## Stufe 2: lokale Replika auf der Disk `backup`

`replication-tasks.py` legt je Tier-1- und Tier-2-Quelle eine lokale PUSH-Replikation nach
`backup/replica/<quelle>` an, täglich **04:30** (nicht 04:00: dann startet ein TrueNAS-Cron `middlewared` neu und
bricht laufende Replikationen ab). Repliziert werden die `auto-`-Snapshots, das Ziel ist `readonly`.

**Verschlüsselung:** `backup` ist verschlüsselt, `fast` und `data` nicht. Jede Replika erbt den Schlüssel des
Pools (`encryption_inherit`); sie ist also nur lesbar, solange `backup` entsperrt ist. Der Schlüssel steckt in der
TrueNAS-Konfiguration und damit im nächtlichen Export.

## Stufe 3: offsite (restic → Backblaze B2)

`backup-offsite.sh` (Cron 03:30) macht app-konsistente Dumps nach `/mnt/backup/dumps/<app>/`: `pg_dump` von
Keycloak, Paperless, Plane und n8n (per `docker exec`) und `forgejo dump`, gepackt mit `zstd --rsyncable`.
Danach sichert restic (Einmal-Container, Version in `RESTIC_IMAGE`, Renovate-gepflegt) Dumps samt
Konfig-Export, Paperless-`media` und -`export`, `data/homes`, `backup/HomeFolders` und die Plane-Uploads nach B2.
Sonntags zusätzlich `restic check --read-data-subset=5%`. Time Machine und Medien bleiben lokal (100-Mbit-Uplink).

Das NAS **pruned nicht** (sein Key darf nicht löschen). Aufbewahrung 14 täglich, 8 wöchentlich, 12 monatlich,
gruppiert nach Host + Tag; das Aufräumen macht `restic-prune.sh` monatlich vom Mac:

```bash
op run --env-file=docs/nas-backup/restic-prune.env.tpl -- docs/nas-backup/restic-prune.sh
```

**Metriken** im Textfile-Verzeichnis `/mnt/fast/appdata/node-exporter/textfile/`:

| Datei | Inhalt | Genutzt von |
|---|---|---|
| `backup.prom` | Zeitpunkt des letzten erfolgreichen Laufs | `OffsiteBackupStale`, `OffsiteBackupStatusMissing` |
| `backup-replica.prom` | neuester Snapshot je Replika unter `backup/replica` | `ReplicaBackupStale` |
| `backup-snapshots.prom` | Snapshot-Anzahl und neuester Snapshot je Dataset, Pool-Größe und -Belegung | `PoolSpace*`, `PoolCapacityMissing`, Backup-Wochenbericht |
| `backup-offsite-stats.prom` | Größe, Upload und Dauer des letzten Laufs; sonntags Check-Zeit und Repo-Größe | Backup-Wochenbericht (n8n) |

Zusätzlich pingt das Skript den healthchecks.io-Check `nas-offsite-backup` (`HC_PING_URL` in `restic-b2.env`).

## Key ohne Löschrecht (umgesetzt 2026-11-28)

Ziel: Ein Angreifer mit Root auf dem NAS kann das Offsite-Backup nicht löschen (Expert-Review 2026-11-28, Befund 1).

| Key | Rechte | Liegt |
|---|---|---|
| `nas-restic-nodelete` | `listBuckets,listFiles,readFiles,writeFiles`, nur dieser Bucket | `restic-b2.env` auf dem NAS + 1Password `homelab-backup` |
| `mac-restic-prune` | alle Rechte | **nur** 1Password `homelab-backup` (`b2-prune-key-id`, `b2-prune-key`, dazu `restic-repository`, `restic-password`) |

Im Bucket hält die Lifecycle-Regel „Keep prior versions for 30 days“ versteckte Dateien 30 Tage vor.

**Spike-Ergebnis (2026-11-28, restic 0.20.0, Wegwerf-Bucket, Key ohne `deleteFiles`):** `init`, zwei `backup`
und `check` (exklusiver Lock) mit rc 0; ein 27-Minuten-Lauf hielt den Lock per Refresh; danach `list locks` leer.
restic **versteckt** statt zu löschen: jede Lock- und jede vergessene Snapshot-Datei steht in `b2 ls --versions`
zweimal (Upload + Hide-Marker); `forget --keep-last 1` lief mit rc 0 und „entfernte“ 2 Snapshots, die als
Versionen erhalten blieben. Ein kompromittiertes NAS kann Snapshots also verstecken, aber nicht löschen; deshalb
hat `restic-prune.sh` den Snapshot-Guard (`MIN_SNAPSHOTS`).

**Prüfen**, ohne das echte Repo anzufassen (kein `restic forget`): im B2-Web die Capabilities des NAS-Keys ansehen,
oder mit dem NAS-Key eine Dummy-Datei hochladen und `b2 delete-file-version` darauf versuchen; das muss scheitern.

## Ersteinrichtung B2 (nur bei einem neuen Bucket)

1. Privaten Bucket anlegen, Lifecycle „Keep prior versions for 30 days“.
2. Die zwei Keys aus der Tabelle oben anlegen, beide in 1Password `homelab-backup`.
3. restic-Passwort erzeugen (`openssl rand -base64 32`), in 1Password `homelab-backup/restic-password`.
4. Auf dem NAS `/mnt/fast/appdata/_secrets/restic-b2.env` aus `restic-b2.env.example` anlegen (root, `chmod 600`).
5. Ausrollen (oben), erster Lauf: `sudo bash /mnt/backup/scripts/nas-backup/backup-offsite.sh`.

## Bewusst nicht

Garage (`data/garage`), Zot, Registry-Cache, Sandbox-VM und `fast/ix-apps` haben kein Backup
([Backup → Stufen](../backup/index.md#stufen)). Die frühere „Phase 4“ (Velero → Garage, Garage-Bucket nach B2) ist
damit gestrichen; der Restore-Drill läuft seit 2026-11-29 quartalsweise ([Restore üben](../backup/restore.md#restore-uben)).
