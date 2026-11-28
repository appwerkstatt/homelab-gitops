#!/usr/bin/env bash
# Prune (Löschen alter Snapshots) läuft nur noch vom Mac mit eigenem Key (Review 2026-11-28, #1):
# der NAS-Key hat kein deleteFiles. Prüft: NAS-Skript pruned nicht mehr; restic-prune.sh bricht
# ohne Zugangsdaten sofort ab, bevor es irgendetwas aufruft.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
grep -qE '^[^#]*forget.*--prune|^[^#]*--prune' docs/nas-backup/backup-offsite.sh && { echo "FAIL: backup-offsite.sh pruned noch"; exit 1; }
[ -f docs/nas-backup/restic-prune.sh ] || { echo "FAIL: restic-prune.sh fehlt"; exit 1; }
out=$(env -i PATH="$PATH" bash docs/nas-backup/restic-prune.sh 2>&1); rc=$?
[ "$rc" -ne 0 ] && grep -q RESTIC_REPOSITORY <<<"$out" || { echo "FAIL: bricht ohne Env nicht ab (rc=$rc): $out"; exit 1; }
out=$(env -i PATH="$PATH" RESTIC_REPOSITORY=b2:x:nas RESTIC_PASSWORD=x B2_ACCOUNT_ID=x bash docs/nas-backup/restic-prune.sh 2>&1); rc=$?
[ "$rc" -ne 0 ] && grep -q B2_ACCOUNT_KEY <<<"$out" || { echo "FAIL: bricht ohne B2_ACCOUNT_KEY nicht ab"; exit 1; }
grep -q 'RESTIC_IMAGE="restic/restic:' docs/nas-backup/restic-prune.sh || { echo "FAIL: RESTIC_IMAGE fehlt (Renovate)"; exit 1; }
[ "$(grep -o 'restic/restic:[0-9.]*' docs/nas-backup/restic-prune.sh)" = "$(grep -o 'restic/restic:[0-9.]*' docs/nas-backup/backup-offsite.sh)" ] || { echo "FAIL: restic-Versionen weichen ab"; exit 1; }
echo ok
