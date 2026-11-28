#!/usr/bin/env bash
# check-plane-patch.sh muss die Plane-Version auch aus "plane-backend:v1.5.1@sha256:…" lesen
# (Renovate pinDigests), sonst fragt es GitHub nach dem Digest statt nach dem Tag.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
printf '    image: makeplane/plane-backend:v1.5.1@sha256:%s\n    image: makeplane/plane-backend:v1.5.1@sha256:%s\n' "$(printf 'a%.0s' {1..64})" "$(printf 'a%.0s' {1..64})" > "$tmp/c.yaml"
# shellcheck source=../check-plane-patch.sh
source scripts/check-plane-patch.sh
got=$(plane_tag "$tmp/c.yaml")
[ "$got" = v1.5.1 ] || { echo "FAIL: plane_tag -> '$got' (erwartet v1.5.1)"; exit 1; }
printf '    image: makeplane/plane-backend:v1.5.1\n' > "$tmp/c.yaml"
[ "$(plane_tag "$tmp/c.yaml")" = v1.5.1 ] || { echo "FAIL: ohne Digest"; exit 1; }
echo ok
