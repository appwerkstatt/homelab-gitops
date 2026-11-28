#!/usr/bin/env bash
# normalize_ref (scripts/check-images.sh): skopeo kann "name:tag@sha256:…" nicht lesen. Mit
# Renovate-pinDigests stehen Images so im Compose -> Tag vor dem Digest streichen.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
# shellcheck source=../check-images.sh
source scripts/check-images.sh
fail=0
t() { got=$(normalize_ref "$1"); [ "$got" = "$2" ] || { echo "FAIL: $1 -> $got (erwartet $2)"; fail=1; }; }
t "prom/alertmanager:v0.35.0@sha256:abc" "docker.io/prom/alertmanager@sha256:abc"
t "prom/alertmanager:v0.35.0"             "docker.io/prom/alertmanager:v0.35.0"
t "ghcr.io/a/b:t@sha256:x"                "ghcr.io/a/b@sha256:x"
t "traefik:v3.7"                          "docker.io/traefik:v3.7"
t "quay.io/keycloak/keycloak:26.8.2"      "quay.io/keycloak/keycloak:26.8.2"
t "registry.lab:5000/x/y@sha256:d"          "registry.lab:5000/x/y@sha256:d"
t "registry.lab:5000/x/y:1@sha256:d"        "registry.lab:5000/x/y@sha256:d"
[ $fail = 0 ] && echo ok || exit 1
