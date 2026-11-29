#!/usr/bin/env bash
# Restore-Drill (Review 2026-11-28, #2): neuesten DB-Dump einer App aus B2 holen, in eine
# Wegwerf-Postgres einspielen und die Kerntabelle zählen. Läuft auf dem Mac (Docker), liest
# nur aus B2. Ergebnis in docs/backup/restore.md (Drill-Protokoll) eintragen.
#
#   op run --env-file=docs/nas-backup/restic-prune.env.tpl -- scripts/restore-drill.sh keycloak
set -euo pipefail

usage() { echo "usage: $0 keycloak|paperless|n8n|plane" >&2; exit 2; }
[ $# -eq 1 ] || usage
case "$1" in
  keycloak)  table=user_entity ;;
  paperless) table=documents_document ;;
  n8n)       table=workflow_entity ;;
  plane)     table=issues ;;
  *) usage ;;
esac
app=$1
: "${RESTIC_REPOSITORY:?RESTIC_REPOSITORY fehlt (op run --env-file=docs/nas-backup/restic-prune.env.tpl)}"
: "${RESTIC_PASSWORD:?RESTIC_PASSWORD fehlt}" "${B2_ACCOUNT_ID:?B2_ACCOUNT_ID fehlt}" "${B2_ACCOUNT_KEY:?B2_ACCOUNT_KEY fehlt}"

for c in docker zstd; do command -v "$c" >/dev/null || { echo "FEHLER: $c fehlt (brew install $c)" >&2; exit 1; }; done

RESTIC_IMAGE="restic/restic:0.20.0"   # Renovate-tracked, gleiche Version wie backup-offsite.sh
PG_IMAGE="postgres:17"
# Arbeitsordner außerhalb des Repos (die Dumps sind entschlüsselte Produktivdaten), am Ende weg.
work=$(mktemp -d "${TMPDIR:-/tmp}/restore-drill-$app.XXXXXX"); pg="drill-pg-$app"
cleanup() { docker rm -f "$pg" >/dev/null 2>&1 || true; rm -rf -- "${work:?}"; }
trap cleanup EXIT
start=$(date +%s)

echo "== 1/3 neuesten $app-Dump aus B2 holen"
docker run --rm -e RESTIC_REPOSITORY -e RESTIC_PASSWORD -e B2_ACCOUNT_ID -e B2_ACCOUNT_KEY \
  -v "$work:/restore" "$RESTIC_IMAGE" restore latest --host nas --tag nas-offsite \
  --target /restore --include "/data/dumps/$app"
dump=$(find "$work/data/dumps/$app" -name '*.sql.zst' | sort | tail -1)
[ -n "$dump" ] || { echo "FEHLER: kein Dump für $app im neuesten Snapshot" >&2; exit 1; }
echo "   $dump ($(du -h "$dump" | cut -f1))"

echo "== 2/3 in Wegwerf-Postgres einspielen"
docker rm -f "$pg" >/dev/null 2>&1 || true
docker run -d --name "$pg" -e POSTGRES_PASSWORD=drill "$PG_IMAGE" >/dev/null
until docker exec "$pg" pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done
sleep 2
# Fehler zu fehlenden Rollen (Owner/GRANTs aus dem Original) sind erwartbar und harmlos.
# Nur die übrigen Fehler zeigen, sonst gehen echte Probleme in der Menge unter.
zstd -dc "$dump" | docker exec -i "$pg" psql -q -U postgres -d postgres >"$work/psql.log" 2>&1 || true
all=$(grep -c ERROR "$work/psql.log" || true)
other=$(grep ERROR "$work/psql.log" | grep -vc 'role ".*" does not exist' || true)
echo "   psql: $all ERROR, davon $(( all - other )) fehlende Rolle (harmlos), $other andere"
if [ "$other" -gt 0 ]; then
  echo "   andere Fehler (erste 5):"
  grep ERROR "$work/psql.log" | grep -v 'role ".*" does not exist' | head -5 | sed 's/^/     /'
fi

echo "== 3/3 prüfen"
rows=$(docker exec "$pg" psql -U postgres -d postgres -tAc "SELECT count(*) FROM $table" 2>/dev/null || echo 0)
echo "   $table: $rows Zeilen, Dauer $(( $(date +%s) - start )) s"
[ "${rows:-0}" -gt 0 ] || { echo "FEHLER: $table leer oder fehlt" >&2; exit 1; }
echo "== $app ok — Zeile fürs Drill-Protokoll: $(date +%F) · $app · $(( $(date +%s) - start )) s · $rows Zeilen $table · $other andere psql-Fehler"
