#!/usr/bin/env bash
# env-vars.sh muss auch Variablen finden, die ein Compose-Secret per `environment: VAR` liest
# (Datei-Secrets aus der Arcane-Env, z. B. 31-labor-konsole). Sonst fehlen sie in render-env.sh
# und check-env.sh merkt nicht, wenn sie in .env.example fehlen.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts" "$tmp/stacks/99-x"
cp scripts/env-vars.sh "$tmp/scripts/"
cat > "$tmp/stacks/99-x/compose.yaml" <<'YAML'
services:
  a:
    image: busybox
    environment:
      PLAIN: ${PLAIN_VAR}
      LITERAL: "nur Text"   # ${KOMMENTAR_VAR} zählt nicht
    secrets: [s1, s2]
secrets:
  s1:   {environment: INLINE_SECRET}
  s2:
    environment: BLOCK_SECRET   # Kommentar
  s3: {file: ./x}
YAML
got=$(bash "$tmp/scripts/env-vars.sh" | tr '\n' ' ')
want="BLOCK_SECRET INLINE_SECRET PLAIN_VAR "
[ "$got" = "$want" ] && echo ok || { echo "FAIL: '$got' (erwartet '$want')"; exit 1; }
