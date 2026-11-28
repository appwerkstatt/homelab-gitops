#!/usr/bin/env bash
# restic-prune.sh darf nicht prunen, wenn die Snapshot-Liste verdächtig kurz ist: ein
# kompromittiertes NAS könnte Snapshots verstecken, und Prune machte das endgültig.
# Ein Stub für docker protokolliert die restic-Aufrufe.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d)
trap 'rm -rf -- "${tmp:?}"' EXIT
cat > "$tmp/docker" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$*" in
  *" snapshots "*--json*) n=${STUB_SNAPS:-3}; printf '['; for i in $(seq "$n"); do [ "$i" -gt 1 ] && printf ','; printf '{"id":"%s","time":"2026-01-01T00:00:00Z"}' "$i"; done; printf ']\n' ;;
esac
exit 0
STUB
chmod +x "$tmp/docker"
run() { env -i PATH="$tmp:$PATH" STUB_LOG="$tmp/log" STUB_SNAPS="$1" PRUNE_YES=1 \
  RESTIC_REPOSITORY=b2:x:nas RESTIC_PASSWORD=x B2_ACCOUNT_ID=x B2_ACCOUNT_KEY=x \
  bash docs/nas-backup/restic-prune.sh >"$tmp/out" 2>&1; }

: > "$tmp/log"; run 3; rc=$?
[ "$rc" -ne 0 ] || { echo "FAIL: 3 Snapshots -> trotzdem weiter"; cat "$tmp/out"; exit 1; }
grep -q "forget" "$tmp/log" && { echo "FAIL: forget trotz zu weniger Snapshots aufgerufen"; exit 1; }

: > "$tmp/log"; run 30; rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL: 30 Snapshots -> rc=$rc"; cat "$tmp/out"; exit 1; }
grep -q " unlock" "$tmp/log" || { echo "FAIL: kein unlock vor forget"; exit 1; }
[ "$(grep -n ' unlock' "$tmp/log" | cut -d: -f1 | head -1)" -lt "$(grep -n 'forget' "$tmp/log" | cut -d: -f1)" ] \
  || { echo "FAIL: unlock muss vor forget laufen"; exit 1; }
echo ok
