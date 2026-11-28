#!/usr/bin/env bash
# Aufbewahrung des Offsite-Backups (restic auf B2): alte Snapshots vergessen und Daten prunen.
# Läuft NICHT auf dem NAS, sondern monatlich auf Christians Mac mit dem Prune-Key (volle Rechte,
# nur in 1Password). Der NAS-Key hat kein deleteFiles (Review 2026-11-28, #1).
#
#   op run --env-file=docs/nas-backup/restic-prune.env.tpl -- docs/nas-backup/restic-prune.sh
#
# Braucht Docker. Zeigt vorher die letzten Snapshots, damit ein falsches Repo auffällt.
set -euo pipefail
: "${RESTIC_REPOSITORY:?RESTIC_REPOSITORY fehlt (op run --env-file=restic-prune.env.tpl)}"
: "${RESTIC_PASSWORD:?RESTIC_PASSWORD fehlt}"
: "${B2_ACCOUNT_ID:?B2_ACCOUNT_ID fehlt}"
: "${B2_ACCOUNT_KEY:?B2_ACCOUNT_KEY fehlt}"

RESTIC_IMAGE="restic/restic:0.20.0"   # Renovate-tracked, gleiche Version wie backup-offsite.sh

r() { docker run --rm -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY "$RESTIC_IMAGE" "$@"; }

MIN_SNAPSHOTS="${MIN_SNAPSHOTS:-20}"   # normal sind ~34 (14 täglich + 8 wöchentlich + 12 monatlich)

echo "== Repo: $RESTIC_REPOSITORY — neueste Snapshots:"
r snapshots --host nas --tag nas-offsite --latest 3
# Schutz gegen versteckte Snapshots: ein kompromittiertes NAS kann (ohne deleteFiles) Dateien
# verstecken; ein Prune machte das endgültig. Zu wenige Snapshots -> nicht prunen, erst nachsehen.
n=$(r snapshots --host nas --tag nas-offsite --json | grep -o '"id":' | wc -l | tr -d ' ')
if [ "$n" -lt "$MIN_SNAPSHOTS" ]; then
  echo "ABBRUCH: nur $n Snapshots (erwartet >= $MIN_SNAPSHOTS). Im B2-Web nach versteckten Dateien sehen," >&2
  echo "         bevor irgendetwas gepruned wird (docs/backup/restore.md). Bewusst weiter: MIN_SNAPSHOTS=$n" >&2
  exit 1
fi
echo "== $n Snapshots."
if [ "${PRUNE_YES:-}" != 1 ]; then
  printf 'Jetzt vergessen und prunen? [y/N] '; read -r ok
  [ "$ok" = y ] || { echo "abgebrochen"; exit 1; }
fi
# Verwaiste Locks entfernen: der NAS-Key darf seine eigenen Lock-Dateien evtl. nicht löschen.
r unlock
# --group-by host,tags: restic gruppiert sonst nach host+paths. Jede neue Quelle (z. B.
# plane-uploads, 2026-11) eröffnet dann eine neue Gruppe, und die alte behält ihre
# 14+8+12 Snapshots für immer.
r forget --host nas --tag nas-offsite --group-by host,tags \
  --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune
r check
echo "== fertig"
