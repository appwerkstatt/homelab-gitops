#!/usr/bin/env bash
# Rendert die Alertmanager-Config genau wie der Container-Start in compose.yaml (sed-Befehl),
# einmal ohne HC_WATCHDOG_URL: Fehlt die Variable in Arcane, darf Alertmanager nicht in eine
# Crash-Schleife laufen (url: "" ist ungültig) — sonst kommen gar keine Alarme mehr.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d)
trap 'rm -rf -- "${tmp:?}"' EXIT
if command -v amtool >/dev/null; then
  check() { amtool check-config "$tmp/am.yml"; }
elif command -v docker >/dev/null; then   # CI: amtool aus dem Image in compose.yaml
  am=$(grep -oE 'prom/alertmanager:[^ ]+' stacks/20-observability/compose.yaml)
  # mktemp -d ist 0700, das Image läuft als nobody -> lesbar machen
  check() { chmod a+rx "$tmp"; chmod a+r "$tmp/am.yml"; docker run --rm -v "$tmp:/c:ro" --entrypoint amtool "$am" check-config /c/am.yml; }
else
  echo "skip: weder amtool noch docker"; exit 0
fi
python3 - "$tmp" <<'PY'
import sys, yaml
c = yaml.safe_load(open("stacks/20-observability/compose.yaml"))["services"]["alertmanager"]["command"][0]
c = c.replace("$$", "$").split("&&")[0]
c = c.replace("/etc/alertmanager/alertmanager.tmpl.yml", "stacks/20-observability/config/alertmanager.tmpl.yml")
c = c.replace("/tmp/alertmanager.yml", sys.argv[1] + "/am.yml")
open(sys.argv[1] + "/render.sh", "w").write(c + "\n")
PY
env -i PATH="$PATH" TELEGRAM_BOT_TOKEN=000:x TELEGRAM_CHAT_ID=-1 N8N_ALERT_WEBHOOK_TOKEN=x sh "$tmp/render.sh" \
  || { echo "FAIL: Rendern scheitert"; exit 1; }
check >/dev/null 2>&1 || { echo "FAIL: ohne HC_WATCHDOG_URL ungültige Config:"; check; exit 1; }
echo ok
