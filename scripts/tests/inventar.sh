#!/usr/bin/env bash
# Inventar-Workflow (stacks/13-n8n/inventar): Code-Nodes mit erfundenen Rechnungen, und das JSON passt zum Generator.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
fail=0
wf=stacks/13-n8n/workflows/inventar.json
alt=$(mktemp); trap 'rm -f -- "$alt"' EXIT
cp "$wf" "$alt"
python3 stacks/13-n8n/inventar/build-workflow.py >/dev/null
if cmp -s "$alt" "$wf"; then echo "ok   inventar.json passt zu build-workflow.py"
else
  echo "FAIL inventar.json veraltet: python3 stacks/13-n8n/inventar/build-workflow.py laufen lassen und mitcommitten"
  cp "$alt" "$wf"; fail=1
fi
node scripts/tests/inventar-code.mjs || fail=1
exit $fail
