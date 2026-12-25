# Wiederherstellung

Von schnell nach aufwendig: erst Snapshot, dann lokale Replika, dann B2.

!!! warning "Vor jedem Restore"
    Den betroffenen Stack in Arcane **stoppen**, bevor Daten oder Datenbanken überschrieben werden.
    Nie einen zweiten Stack per `docker compose up` ohne `-p <slug>` starten
    ([Konventionen](../architektur/konventionen.md#arcane-setzt-den-projektnamen)).

## 1. Einzelne Datei aus einem Snapshot

Snapshots sind unter `.zfs/snapshot` read-only lesbar:

```bash
ls /mnt/data/paperless/.zfs/snapshot/
cp -a /mnt/data/paperless/.zfs/snapshot/auto-2026-11-22_12-00/media/<pfad> /tmp/restore/
```

Bei SMB-Freigaben geht das unter Windows/macOS auch über „Vorherige Versionen“, sofern in TrueNAS aktiviert.

## 2. Ganzes Dataset zurückrollen

Nur wenn alles nach dem Snapshot verworfen werden darf:

```bash
zfs list -t snapshot -o name,creation -s creation fast/appdata/n8n | tail
zfs rollback -r fast/appdata/n8n@auto-2026-11-22_03-00     # -r löscht neuere Snapshots!
```

Sicherer ist ein Klon zum Nachsehen: `zfs clone <snap> fast/restore-tmp`, Daten kopieren, Klon zerstören.

## 3. Aus der lokalen Replika

Wenn ein Pool oder Dataset weg ist. Die Replika ist nur lesbar, solange der Pool `backup` entsperrt ist.

```bash
zfs list -r -o name,used,readonly backup/replica
zfs send backup/replica/fast/appdata@auto-<datum> | zfs recv -F fast/appdata-restore
```

Danach die Daten an ihren Ort bringen (oder das Dataset umbenennen) und den Stack starten.

## 4. Datenbank aus einem Dump

Lokale Dumps (14 Tage) liegen in `/mnt/backup/dumps/<app>/`. Beispiel Keycloak:

```bash
# Stack stoppen bis auf die DB, dann:
docker exec -i keycloak-keycloak-db-1 sh -c 'dropdb -U "$POSTGRES_USER" keycloak && createdb -U "$POSTGRES_USER" keycloak'
zstd -dc /mnt/backup/dumps/keycloak/<ts>.sql.zst | docker exec -i keycloak-keycloak-db-1 sh -c 'psql -U "$POSTGRES_USER" -d keycloak'
```

| App | DB-Container | Hinweis |
|---|---|---|
| Keycloak | `keycloak-keycloak-db-1` | |
| Paperless | `paperless-paperless-db-1` | Dokumente kommen aus `data/paperless` |
| Plane | `plane-plane-db-1` | Uploads aus `fast/appdata/plane/uploads` |
| n8n | `n8n-n8n-db-1` | Credentials nur mit dem originalen `encryption-key` lesbar |
| Homebox | – | SQLite: Stack stoppen, `zstd -d` des Dumps nach `fast/appdata/homebox/homebox.db`, alte `homebox.db-wal`/`-shm` löschen, Besitzer 65532. Fotos aus der Replika oder aus restic (`/data/homebox`) |
| Forgejo | – | `forgejo dump`-Archiv (`tar.zst`), Restore nach Forgejo-Doku |

## 5. Aus Backblaze B2 (restic)

Wenn NAS und `backup`-Disk verloren sind. Braucht nur 1Password (Eintrag `homelab-backup`: Repo, Passwort,
Prune-Key) und einen Rechner mit Docker, im Repo-Checkout:

```bash
op run --env-file=docs/nas-backup/restic-prune.env.tpl -- sh -c '
  rs() { docker run --rm -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY \
    -v "$HOME/restore-b2:/restore" restic/restic:0.20.0 "$@"; }
  rs snapshots --host nas --tag nas-offsite
  rs restore latest --host nas --tag nas-offsite --target /restore --include /data/dumps'
```

`~/restore-b2` danach löschen, es sind entschlüsselte Produktivdaten (bewusst nicht im Repo-Checkout). Funktion statt `alias r`: in zsh ist
`r` ein eingebauter Befehl.

Wurden Dateien im Bucket „gelöscht“ (etwa von einem kompromittierten NAS), sind sie nur versteckt: im
B2-Web unter *Browse Files* → *Show all versions* die Version vor dem Verstecken wiederherstellen
(Lifecycle hält sie 30 Tage).

Pfade im Repository: `/data/dumps`, `/data/paperless-media`, `/data/paperless-export`, `/data/homes`,
`/data/HomeFolders`, `/data/plane-uploads`. Die restic-Version im Befehl an die in `backup-offsite.sh` angleichen.

## 6. Komplettes NAS

Siehe [Neuaufbau (DR)](../betrieb/neuaufbau.md).

## Restore üben

Ein Restore ist erst sicher, wenn er geübt wurde. Einmal pro Quartal, auf dem Mac (Docker + `zstd`):

```bash
op run --env-file=docs/nas-backup/restic-prune.env.tpl -- scripts/restore-drill.sh keycloak
op run --env-file=docs/nas-backup/restic-prune.env.tpl -- scripts/restore-drill.sh paperless
op run --env-file=docs/nas-backup/restic-prune.env.tpl -- scripts/restore-drill.sh n8n
op run --env-file=docs/nas-backup/restic-prune.env.tpl -- scripts/restore-drill.sh plane   # noch nie geübt
```

Das Skript holt den neuesten Dump aus B2, spielt ihn in eine Wegwerf-Postgres und zählt die Kerntabelle
(`user_entity`, `documents_document`, `workflow_entity`, `issues`). Es liest nur; der Container wird am Ende
gelöscht, die geholten Dateien liegen nur in einem Temp-Ordner außerhalb des Repos und werden am Ende gelöscht.

Dazu von Hand:

1. Eine Paperless-Datei aus B2 zurückholen und öffnen (danach vom Schreibtisch löschen):

    ```bash
    op run --env-file=docs/nas-backup/restic-prune.env.tpl -- sh -c 'rs() { docker run --rm -i -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY restic/restic:0.20.0 "$@"; }
      f=$(rs ls --recursive latest --host nas --tag nas-offsite /data/paperless-media | grep -m1 "originals/.*\.pdf$"); echo "Datei: $f"
      [ -n "$f" ] && rs dump latest --host nas --tag nas-offsite "$f" > "$HOME/Desktop/restore-test.pdf" && open "$HOME/Desktop/restore-test.pdf"'
    ```

    `restic ls` mit Pfad listet ohne `--recursive` nur die oberste Ebene.
2. Prüfen, dass `homelab-n8n/encryption-key` in 1Password existiert; ohne ihn sind n8n-Credentials aus dem
   Dump unbrauchbar.
3. Ergebnis unten eintragen, auch was gehakt hat.

### Drill-Protokoll

| Datum | Was | Dauer | Ergebnis / Probleme |
|---|---|---|---|
| 2026-11-29 | erster Drill: keycloak | 19 s | ok, 8 User. 101 psql-Fehler, alle `role "keycloak" does not exist` (Owner/GRANTs aus dem Original, harmlos) |
| 2026-11-29 | paperless | 24 s | ok, 86 Dokumente (nur DB, ohne Dateien). 75 Rollenfehler, harmlos |
| 2026-11-29 | n8n | 16 s | ok, 4 Workflows. 205 Rollenfehler, harmlos |
| 2026-11-29 | Datei + n8n-Key | | `originals/0000001.pdf` aus B2 geholt, öffnet sich korrekt. `homelab-n8n/encryption-key` in 1Password vorhanden |
| 2026-11-29 | Befund | | `restic-repository`/`restic-password` lagen nur auf dem NAS, nicht in 1Password; nachgetragen. Ohne sie wäre B2 nach NAS-Totalverlust unlesbar gewesen. Skript zählt Rollenfehler jetzt getrennt |
