#!/usr/bin/env bash
# Nur für den Neuaufbau ohne laufendes OpenBao: schreibt die Dateien einzelner Gruppen direkt aus 1Password aufs NAS.
#   scripts/secrets-von-hand.sh traefik keycloak keycloak-db keycloak-config zot      # auf dem Mac, mit op und SSH als root
# Danach übernimmt bao-agent. Vorhandene Dateien bleiben unberührt.
set -euo pipefail
cd "$(dirname "$0")/.."
nas="${NAS_SSH:-root@192.168.80.50}"
[ $# -gt 0 ] || { echo "usage: $0 <gruppe>..." >&2; exit 2; }

ssh -n "$nas" 'mountpoint -q /mnt/fast/secrets' || { echo "/mnt/fast/secrets ist kein eigenes Dataset (die Werte landeten in Snapshots von fast): docs/dienste/openbao.md" >&2; exit 1; }
ssh -n "$nas" 'chown root:root /mnt/fast/secrets && chmod 0700 /mnt/fast/secrets'

# gruppe/name quelle verweis, eine Zeile je Wert unter nas:
liste=$(awk '
  /^[a-z]/ { nas = ($1 == "nas:"); next }
  nas && /^  [a-z0-9-]+:/ { g = $1; sub(/:$/, "", g); next }
  nas && /^    [a-z0-9-]+:/ {
    n = $1; sub(/:$/, "", n); q = $2; gsub(/[{:]/, "", q); v = $3; sub(/}.*/, "", v); print g "/" n, q, v
  }' stacks/24-openbao/config/secrets.yaml)

for gruppe in "$@"; do
  werte=$(printf '%s\n' "$liste" | awk -v g="$gruppe/" 'index($1, g) == 1 { print $1 }')
  [ -n "$werte" ] || { echo "Gruppe $gruppe steht nicht in secrets.yaml" >&2; exit 1; }
  for ziel in $werte; do
    von=$ziel
    while :; do
      read -r quelle verweis < <(printf '%s\n' "$liste" | awk -v z="$von" '$1 == z { print $2, $3 }') || { echo "$von fehlt in secrets.yaml" >&2; exit 1; }
      [ "$quelle" = same ] || break
      von=$verweis
    done
    [ "$quelle" = onepassword ] || { echo "$ziel: entsteht erst mit bao-sync, übersprungen"; continue; }
    wert=$(op read -n "op://$verweis")
    [ -n "$wert" ] || { echo "$ziel: leer in 1Password" >&2; exit 1; }
    printf '%s' "$wert" | ssh "$nas" "set -e; d=/mnt/fast/secrets/$gruppe; f=/mnt/fast/secrets/$ziel; umask 022; mkdir -p \$d
      if [ -s \$f ]; then echo '$ziel: schon da'; else cat > \$f.neu; chmod 0444 \$f.neu; mv \$f.neu \$f; echo '$ziel: geschrieben'; fi"
  done
done
