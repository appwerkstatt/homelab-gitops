#!/usr/bin/env bash
# scripts/restore-drill.sh: Argumente prüfen, bevor irgendetwas aus B2 geholt wird.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
[ -f scripts/restore-drill.sh ] || { echo "FAIL: scripts/restore-drill.sh fehlt"; exit 1; }
out=$(bash scripts/restore-drill.sh 2>&1); rc=$?
[ "$rc" = 2 ] && grep -q "usage" <<<"$out" || { echo "FAIL: ohne Argument rc=$rc: $out"; exit 1; }
out=$(bash scripts/restore-drill.sh foo 2>&1); rc=$?
[ "$rc" = 2 ] || { echo "FAIL: unbekannte App rc=$rc"; exit 1; }
out=$(env -i PATH="$PATH" bash scripts/restore-drill.sh keycloak 2>&1); rc=$?
[ "$rc" != 0 ] && grep -q RESTIC_REPOSITORY <<<"$out" || { echo "FAIL: ohne Env rc=$rc: $out"; exit 1; }
for a in keycloak paperless n8n plane; do
  grep -q "^ *$a)" scripts/restore-drill.sh || { echo "FAIL: App $a fehlt"; exit 1; }
done
# Entschlüsselte Dumps dürfen nie im (öffentlichen) Repo-Checkout landen.
stub=$(mktemp -d); trap 'rm -rf -- "${stub:?}"' EXIT
printf '#!/bin/sh\nexit 0\n' > "$stub/docker"; printf '#!/bin/sh\nexit 0\n' > "$stub/zstd"; chmod +x "$stub/docker" "$stub/zstd"
env -i PATH="$stub:$PATH" RESTIC_REPOSITORY=x RESTIC_PASSWORD=x B2_ACCOUNT_ID=x B2_ACCOUNT_KEY=x \
  bash scripts/restore-drill.sh keycloak >/dev/null 2>&1
[ ! -e drill ] || { echo "FAIL: restore-drill.sh legt drill/ im Repo an"; exit 1; }
grep -qx 'drill/' .gitignore || { echo "FAIL: drill/ fehlt in .gitignore"; exit 1; }
echo ok
