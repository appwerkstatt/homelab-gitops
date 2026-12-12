#!/usr/bin/env bash
# Listet die Variablen, die compose-Dateien per ${VAR} / ${VAR:-default} oder als Secret
# (`environment: VAR`) lesen (eine pro Zeile).
#   scripts/env-vars.sh                      # alle Stacks
#   scripts/env-vars.sh stacks/02-keycloak   # ein Stack
set -euo pipefail
cd "$(dirname "$0")/.."
if [ $# -eq 0 ]; then set -- stacks/*/; fi
# Zusätzlich: Secrets mit `environment: VAR` (Compose legt den Wert als Datei unter /run/secrets ab).
for d in "$@"; do cat "${d%/}/compose.yaml"; done \
  | sed 's/#.*//' \
  | { grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*|environment:[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\}?[[:space:]]*$' || true; } \
  | sed -E -e 's/^\$\{//' -e 's/^environment:[[:space:]]*([A-Za-z0-9_]+).*/\1/' | sort -u
