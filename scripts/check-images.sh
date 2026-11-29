#!/usr/bin/env bash
# CI-Check: jedes Image, das ein PR in stacks/*/compose.yaml neu einträgt, muss in der Registry
# existieren und ein linux/amd64-Image haben (das NAS ist x86). Fängt Renovate-Bumps auf Tags
# ab, die (noch) nicht existieren oder nur für arm64 gebaut sind — bevor Automerge + Arcane sie
# ausrollen (Arcane deployt main sofort).
#   scripts/check-images.sh <base-ref>          # nur im Diff geänderte Images (PR)
#   scripts/check-images.sh --all               # alle Images (manuell)
# Images aus der lokalen NAS-Registry (127.0.0.1:…) werden übersprungen.
# Referenz für skopeo: Docker-Hub-Präfix ergänzen; bei "name:tag@sha256:…" (Renovate pinDigests)
# den Tag streichen, skopeo kann Tag + Digest zusammen nicht lesen.
normalize_ref() {
  local img="$1" name digest=""
  case "$img" in *@*) digest="@${img#*@}"; img="${img%%@*}"
    case "${img##*/}" in *:*) img="${img%:*}" ;; esac ;; esac   # Tag nur im letzten Pfadteil (nicht :port)
  case "$img" in
    */*) case "${img%%/*}" in *.*|*:*|localhost) name="$img" ;; *) name="docker.io/$img" ;; esac ;;
    *)   name="docker.io/$img" ;;
  esac
  printf '%s%s\n' "$name" "$digest"
}

# Beim source (scripts/tests/check-images-normalize.sh) nur die Funktionen laden.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
set -euo pipefail
cd "$(dirname "$0")/.."
command -v skopeo >/dev/null || { echo "skopeo fehlt" >&2; exit 2; }
[ $# -eq 1 ] || { echo "usage: $0 <base-ref>|--all" >&2; exit 2; }

extract() { grep -oE '^[+ ]?[[:space:]]*image:[[:space:]]*[^[:space:]#]+' | sed -E 's/.*image:[[:space:]]*//'; }
if [ "$1" = "--all" ]; then
  images=$(cat stacks/*/compose.yaml | extract | sort -u)
else
  images=$(git diff -U0 "$1"...HEAD -- 'stacks/*/compose.yaml' | { grep '^+' || true; } | { grep -v '^+++' || true; } | { extract || true; } | sort -u)
fi
[ -n "$images" ] || { echo "Keine geänderten Images."; exit 0; }

fail=0
for img in $images; do
  case "$img" in 127.0.0.1:*|localhost:*) echo "skip  $img (lokale NAS-Registry)"; continue ;; esac
  ref=$(normalize_ref "$img")
  if arch=$(skopeo inspect --retry-times 3 --override-os linux --override-arch amd64 \
              --format '{{.Os}}/{{.Architecture}}' "docker://$ref" 2>/tmp/skopeo.err); then
    if [ "$arch" = "linux/amd64" ]; then echo "ok    $img ($arch)"
    else echo "::error::$img: kein linux/amd64-Image (gefunden: $arch)"; fail=1; fi
  else
    echo "::error::$img: nicht abrufbar — $(tail -1 /tmp/skopeo.err)"; fail=1
  fi
done
exit $fail
