#!/usr/bin/env bash
# Setzt die Telegram-Chat-IDs aus 1Password in die n8n-Workflow-Vorlagen ein, damit nach dem Import
# kein Node mehr von Hand angepasst werden muss.
#   scripts/render-n8n-workflows.sh                 # alle Vorlagen nach ~/Downloads/n8n-workflows/
#   scripts/render-n8n-workflows.sh morgenbrief     # nur Vorlagen, deren Name passt
#   OUT=/tmp/wf scripts/render-n8n-workflows.sh     # anderes Zielverzeichnis
# Die Dateien enthalten danach echte Chat-IDs: nur in n8n importieren, nicht ins Repo kopieren.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v op >/dev/null || { echo "op (1Password CLI) fehlt: https://developer.1password.com/docs/cli/" >&2; exit 1; }
command -v perl >/dev/null || { echo "perl fehlt" >&2; exit 1; }

out=${OUT:-$HOME/Downloads/n8n-workflows}
filter=${1:-}

TELEGRAM_CHAT_ID=$(op read op://AppsFab/homelab-alerting/telegram-chat-id)
TELEGRAM_FAMILY_CHAT_ID=$(op read op://AppsFab/homelab-alerting/telegram-family-chat-id)
TELEGRAM_HOUSEHOLD_CHAT_ID=$(op read op://AppsFab/homelab-alerting/telegram-household-chat-id)
for v in "$TELEGRAM_CHAT_ID" "$TELEGRAM_FAMILY_CHAT_ID" "$TELEGRAM_HOUSEHOLD_CHAT_ID"; do
  [[ $v =~ ^-?[0-9]+$ ]] || { echo "Chat-ID aus 1Password ist keine Zahl: '$v'" >&2; exit 1; }
done
export TELEGRAM_CHAT_ID TELEGRAM_FAMILY_CHAT_ID TELEGRAM_HOUSEHOLD_CHAT_ID

mkdir -p "$out"
n=0
for f in stacks/13-n8n/workflows/*.json; do
  name=$(basename "$f")
  [[ -z $filter || $name == *"$filter"* ]] || continue
  perl -pe 's/\b(TELEGRAM_(?:FAMILY_|HOUSEHOLD_)?CHAT_ID)\b/$ENV{$1}/g' "$f" > "$out/$name"
  if grep -q 'TELEGRAM_[A-Z_]*CHAT_ID' "$out/$name"; then
    echo "WARN: $name enthält noch einen Platzhalter" >&2
  fi
  echo "$out/$name"
  n=$((n + 1))
done
[ "$n" -gt 0 ] || { echo "keine Vorlage passt zu '$filter'" >&2; exit 2; }
