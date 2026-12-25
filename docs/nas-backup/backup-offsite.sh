#!/usr/bin/env bash
# Offsite backup (NAS backup, Phase 3): app-consistent DB dumps + restic -> Backblaze B2.
# Backs up the Tier-1 set (DB dumps + TrueNAS config-export, paperless docs, homes,
# HomeFolders, Homebox photos) to an encrypted, deduplicated restic repo on B2 = Copy 3 (offsite) of 3-2-1.
# Run by a TrueNAS cron at 03:30 daily. Idempotent; safe to re-run.
set -euo pipefail

# --- secrets: NAS-local, root-600, NOT in git (also in 1Password; covered by the
#     encrypted fast/appdata replica). See restic-b2.env.example. ---
SECRETS=/mnt/fast/appdata/_secrets/restic-b2.env
[ -r "$SECRETS" ] || { echo "ERROR: $SECRETS not found/readable" >&2; exit 1; }
set -a; . "$SECRETS"; set +a
: "${RESTIC_REPOSITORY:?}" "${RESTIC_PASSWORD:?}" "${B2_ACCOUNT_ID:?}" "${B2_ACCOUNT_KEY:?}"

RESTIC_IMAGE="restic/restic:0.20.0"   # Renovate-tracked
DUMPS=/mnt/backup/dumps
ts="$(date +%Y-%m-%d_%H-%M)"
# Homebox-Fotos nur einbinden, wenn es den Ordner gibt: docker -v würde ihn sonst als root anlegen.
HOMEBOX_DIR=/mnt/fast/appdata/homebox
HOMEBOX_MOUNT=(); HOMEBOX_SRC=()
if [ -d "$HOMEBOX_DIR" ]; then
  HOMEBOX_MOUNT=(-v "$HOMEBOX_DIR":/data/homebox:ro)
  HOMEBOX_SRC=(/data/homebox --exclude '/data/homebox/homebox.db*')   # DB kommt als Dump, siehe unten
fi

hc() { [ -n "${HC_PING_URL:-}" ] && curl -fsS -m 10 "${HC_PING_URL}${1:-}" >/dev/null 2>&1 || true; }

restic_run() {   # one-shot restic container with B2 env + the Tier-1 sources (read-only)
  docker run --rm \
    -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY \
    -v "$DUMPS":/data/dumps:ro \
    -v /mnt/data/paperless/media:/data/paperless-media:ro \
    -v /mnt/data/paperless/export:/data/paperless-export:ro \
    -v /mnt/data/homes:/data/homes:ro \
    -v /mnt/backup/HomeFolders:/data/HomeFolders:ro \
    -v /mnt/fast/appdata/plane/uploads:/data/plane-uploads:ro \
    "${HOMEBOX_MOUNT[@]}" \
    "$RESTIC_IMAGE" "$@"
}

hc /start

# --- 0) Frische der lokalen Replikas fürs Alerting (vmalert ReplicaBackupStale): Zeitpunkt des
#     neuesten Snapshots je Replika. Nicht fatal und vor restic, damit der Wert auch kommt, wenn
#     der Offsite-Teil scheitert.
TEXTFILE_DIR=/mnt/fast/appdata/node-exporter/textfile
mkdir -p "$TEXTFILE_DIR"
{
  echo '# HELP homelab_backup_last_success_timestamp_seconds Unix time of the last successful backup run.'
  echo '# TYPE homelab_backup_last_success_timestamp_seconds gauge'
  for r in data/paperless data/homes data/makerlab fast/appdata; do
    t="$(zfs list -Hp -t snapshot -o creation -s creation -d1 "backup/replica/$r" 2>/dev/null | tail -1)"
    [ -n "$t" ] && echo "homelab_backup_last_success_timestamp_seconds{backup=\"replica-${r//\//-}\"} $t"
  done
} > "$TEXTFILE_DIR/.backup-replica.prom.tmp" && mv "$TEXTFILE_DIR/.backup-replica.prom.tmp" "$TEXTFILE_DIR/backup-replica.prom" || true
# Snapshots der Quell-Datasets (Liste wie snapshot-tasks.py) für den n8n-Backup-Wochenbericht.
{
  echo '# HELP homelab_zfs_snapshot_count Number of snapshots directly on the dataset.'
  echo '# TYPE homelab_zfs_snapshot_count gauge'
  echo '# HELP homelab_zfs_snapshot_newest_timestamp_seconds Creation time of the newest snapshot of the dataset.'
  echo '# TYPE homelab_zfs_snapshot_newest_timestamp_seconds gauge'
  for d in data/paperless data/homes backup/HomeFolders backup/dumps fast/appdata data/makerlab data/provisioning data/media; do
    c="$(zfs list -Hp -t snapshot -o creation -s creation -d1 "$d" 2>/dev/null || true)"
    [ -n "$c" ] || continue
    echo "homelab_zfs_snapshot_count{dataset=\"$d\"} $(printf '%s\n' "$c" | wc -l)"
    echo "homelab_zfs_snapshot_newest_timestamp_seconds{dataset=\"$d\"} $(printf '%s\n' "$c" | tail -1)"
  done
  # Pool-Kapazität: node_filesystem_size_bytes des Root-Datasets taugt dafür nicht (zeigt immer ~100 % frei).
  echo '# TYPE homelab_zpool_size_bytes gauge'
  echo '# TYPE homelab_zpool_free_bytes gauge'
  zpool list -Hp -o name,size,free 2>/dev/null | while read -r p size free; do
    echo "homelab_zpool_size_bytes{zpool=\"$p\"} $size"
    echo "homelab_zpool_free_bytes{zpool=\"$p\"} $free"
  done || true
} > "$TEXTFILE_DIR/.backup-snapshots.prom.tmp" && mv "$TEXTFILE_DIR/.backup-snapshots.prom.tmp" "$TEXTFILE_DIR/backup-snapshots.prom" || true
trap 'hc /fail' ERR        # ping the dead-man's-switch on any failure (if configured)

# clean stale temp dumps from a prior aborted run
find "$DUMPS" -type f -name '.*.tmp' -mtime +1 -delete 2>/dev/null || true

# --- 1) app-consistent DB dumps -> $DUMPS/<app>/<ts> (also snapshotted+replicated locally) ---
mkdir -p "$DUMPS/keycloak" "$DUMPS/paperless" "$DUMPS/forgejo" "$DUMPS/plane" "$DUMPS/n8n" "$DUMPS/openbao" "$DUMPS/homebox"

dump_pg() {   # $1=container  $2=app  — uses the container's own POSTGRES_USER/DB (local trust)
  local tmp="$DUMPS/$2/.${ts}.sql.zst.tmp"
  docker exec "$1" sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' | zstd -qc --rsyncable > "$tmp"
  mv "$tmp" "$DUMPS/$2/${ts}.sql.zst"
}
dump_pg keycloak-keycloak-db-1 keycloak
dump_pg paperless-paperless-db-1 paperless
# Arcane-App "plane" (stacks/14-plane); übersprungen, solange der Stack nicht läuft (sonst bricht set -e alles ab)
if docker inspect -f '{{.State.Running}}' plane-plane-db-1 2>/dev/null | grep -q true; then
  dump_pg plane-plane-db-1 plane
fi
# Arcane-App "n8n" (stacks/13-n8n): Workflows liegen auch im Repo, Credentials/Executions nur in
# der DB. Ohne N8N_ENCRYPTION_KEY (1Password homelab-n8n) sind die Credentials im Dump unlesbar.
if docker inspect -f '{{.State.Running}}' n8n-n8n-db-1 2>/dev/null | grep -q true; then
  dump_pg n8n-n8n-db-1 n8n
fi

# Arcane-App "homebox" (stacks/16-homebox): SQLite im laufenden Betrieb über die Backup-API kopieren (ein cp ohne WAL
# wäre unvollständig). Fotos und Anhänge liegen daneben und gehen direkt nach restic (HOMEBOX_MOUNT oben).
if [ -f "$HOMEBOX_DIR/homebox.db" ]; then
  htmp="$DUMPS/homebox/.${ts}.db.tmp"
  python3 -I -c 'import sqlite3, sys
src, dst = sqlite3.connect(sys.argv[1]), sqlite3.connect(sys.argv[2])
src.backup(dst); dst.close(); src.close()' "$HOMEBOX_DIR/homebox.db" "$htmp"
  zstd -qc --rsyncable "$htmp" > "$DUMPS/homebox/.${ts}.db.zst.tmp"
  mv "$DUMPS/homebox/.${ts}.db.zst.tmp" "$DUMPS/homebox/${ts}.db.zst"
  rm -f -- "$htmp"
fi

# Arcane-App "openbao" (stacks/24-openbao): Raft-Snapshot per AppRole "backup" (Policy nur sys/storage/raft/snapshot).
# Secret-ID aus _secrets/openbao-backup-secret-id (wie restic-b2.env: NAS-lokal, root-600, auch in 1Password).
# Der Snapshot ist ohne den Unseal-Schlüssel (1Password homelab-openbao/unseal-key) wertlos. Läuft per docker exec im
# Container (127.0.0.1:8200): vom NAS-Host aus ist bao.lab (macvlan .48) nicht erreichbar.
BAO_SECRET_ID_FILE=/mnt/fast/appdata/_secrets/openbao-backup-secret-id
openbao_failed=""
openbao_snapshot() {   # Fehler hier dürfen restic/Forgejo-Dump nicht verhindern (siehe openbao_failed am Ende)
  local bao_token otmp rc=0
  [ -r "$BAO_SECRET_ID_FILE" ] || { echo "ERROR: $BAO_SECRET_ID_FILE not found/readable" >&2; return 1; }
  # Secret-ID per stdin (nie als Argument), Zeilenende abgeschnitten (op read hängt eins an).
  bao_token="$(tr -d '\r\n' < "$BAO_SECRET_ID_FILE" | docker exec -i -e BAO_ADDR=http://127.0.0.1:8200 openbao-openbao-1 \
    bao write -field=token auth/approle/login role_id=backup secret_id=-)" || return 1
  [ -n "$bao_token" ] || return 1
  otmp="$DUMPS/openbao/.${ts}.snap.tmp"
  # Token nur per exportierter Env (nicht in der Prozessliste des Hosts).
  export BAO_TOKEN="$bao_token"
  docker exec -e BAO_ADDR=http://127.0.0.1:8200 -e BAO_TOKEN openbao-openbao-1 \
    bao operator raft snapshot save /tmp/openbao.snap \
    && docker cp openbao-openbao-1:/tmp/openbao.snap "$otmp" || rc=1
  unset BAO_TOKEN
  docker exec openbao-openbao-1 rm -f /tmp/openbao.snap >/dev/null 2>&1 || true
  [ "$rc" = 0 ] && [ -s "$otmp" ] && mv "$otmp" "$DUMPS/openbao/openbao-${ts}.snap" && return 0
  rm -f "$otmp"; return 1
}
# Läuft der Container nicht, fehlt der Snapshot still (wie bei plane/n8n); dass OpenBao down ist, meldet die Blackbox-Probe.
if docker inspect -f '{{.State.Running}}' openbao-openbao-1 2>/dev/null | grep -q true; then
  openbao_snapshot || { openbao_failed=1; echo "ERROR: OpenBao-Snapshot fehlgeschlagen (Offsite-Backup läuft weiter)" >&2; }
fi

# forgejo (sqlite + repos + config) — its own consistent dump, als unkomprimiertes tar auf
# stdout und erst hier mit zstd --rsyncable gepackt: so bleiben unveränderte Teile auch im
# komprimierten Stream byte-gleich und restic dedupliziert sie. (Mit `--type tar.zst` war
# jeder Tages-Dump für restic komplett neu -> B2 wuchs pro Nacht um die volle Dump-Größe.)
ftmp="$DUMPS/forgejo/.${ts}.tar.zst.tmp"
docker exec -u git forgejo-forgejo-1 forgejo dump --type tar --quiet --file - | zstd -qc --rsyncable > "$ftmp"
mv "$ftmp" "$DUMPS/forgejo/${ts}.tar.zst"

# local dump retention: keep 14 days (offsite retention is restic's, below)
find "$DUMPS" -type f \( -name '*.sql.zst' -o -name '*.tar.zst' -o -name '*.db.zst' -o -name '*.snap' \) -mtime +14 -delete

# --- 2) restic -> B2 (init the repo on first run) ---
restic_run snapshots >/dev/null 2>&1 || restic_run init
# --json: die letzte Zeile (message_type summary) liefert Größe und Dauer für den Wochenbericht.
backup_json="$(restic_run backup --json --host nas --tag nas-offsite \
  /data/dumps /data/paperless-media /data/paperless-export /data/homes /data/HomeFolders /data/plane-uploads "${HOMEBOX_SRC[@]}")"
summary="$(printf '%s\n' "$backup_json" | grep '"message_type":"summary"' | tail -1 || true)"
# Kein forget/prune hier: der B2-Key des NAS hat absichtlich kein deleteFiles, damit ein
# kompromittiertes NAS das Offsite-Backup nicht löschen kann (Review 2026-11-28, #1).
# Aufbewahrung macht docs/nas-backup/restic-prune.sh monatlich vom Mac mit eigenem Key.

# sonntags Integritätsprüfung inkl. 5 % der Daten (Rest rotiert über die Wochen). Schlägt
# sie fehl, bricht set -e ab -> kein Erfolgs-Zeitstempel -> OffsiteBackupStale.
# Danach Repo-Größe in B2 (stats liest nur den Index). Beides nur sonntags.
checked=""; stats=""
if [ "$(date +%u)" = 7 ]; then
  restic_run check --read-data-subset=5%
  checked="$(date +%s)"
  stats="$(restic_run stats --mode raw-data --json 2>/dev/null || true)"
fi

# OpenBao-Snapshot fehlgeschlagen: Offsite-Backup selbst lief durch (Erfolgs-Zeitstempel unten bleibt), aber Fehler melden.
if [ -n "$openbao_failed" ]; then hc /fail; else hc; fi   # success ping

# Erfolg für das Alerting festhalten (node-exporter Textfile-Collector -> vmalert
# OffsiteBackupStale). Atomar via tmp+mv, damit node-exporter nie eine halbe Datei liest.
printf '# HELP homelab_backup_last_success_timestamp_seconds Unix time of the last successful backup run.\n# TYPE homelab_backup_last_success_timestamp_seconds gauge\nhomelab_backup_last_success_timestamp_seconds{backup="offsite"} %s\n' "$(date +%s)" \
  > "$TEXTFILE_DIR/.backup.prom.tmp" && mv "$TEXTFILE_DIR/.backup.prom.tmp" "$TEXTFILE_DIR/backup.prom"
# Zahlen des Laufs für den n8n-Backup-Wochenbericht (backup-offsite-stats.prom). Nicht fatal; Werte
# vom letzten Check/stats bleiben stehen, wenn heute kein Sonntag ist.
SUMMARY="$summary" STATS="$stats" CHECKED="$checked" OUT="$TEXTFILE_DIR/backup-offsite-stats.prom" python3 - <<'PY' || true
import json, os, re
out = os.environ["OUT"]
old = {}
try:
    for l in open(out):
        m = re.match(r'^(\w+)\{backup="offsite"\} (\S+)$', l.strip())
        if m: old[m[1]] = m[2]
except OSError:
    pass
val = dict(old)
try:
    s = json.loads(os.environ.get("SUMMARY") or "{}")
    for k in ("data_added", "data_added_packed", "total_bytes_processed", "total_files_processed", "files_new", "files_changed", "total_duration"):
        if k in s: val["homelab_backup_offsite_" + k] = s[k]
except ValueError:
    pass
try:
    st = json.loads(os.environ.get("STATS") or "{}")
    if "total_size" in st: val["homelab_backup_offsite_repo_size_bytes"] = st["total_size"]
    if "snapshots_count" in st: val["homelab_backup_offsite_snapshots"] = st["snapshots_count"]
except ValueError:
    pass
if os.environ.get("CHECKED"): val["homelab_backup_offsite_check_success_timestamp_seconds"] = os.environ["CHECKED"]
with open(out + ".tmp", "w") as f:
    for k in sorted(val):
        f.write('# TYPE %s gauge\n%s{backup="offsite"} %s\n' % (k, k, val[k]))
os.replace(out + ".tmp", out)
PY
echo "offsite backup complete: $ts"
[ -z "$openbao_failed" ] || { echo "WARNING: OpenBao-Snapshot fehlte in diesem Lauf" >&2; exit 1; }
