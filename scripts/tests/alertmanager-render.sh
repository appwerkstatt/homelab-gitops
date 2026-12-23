#!/usr/bin/env bash
# Rendert die Alertmanager-Config genau wie der Container-Start in compose.yaml (sed-Befehl),
# einmal ohne hc-watchdog-url: Fehlt die Datei, darf Alertmanager nicht in eine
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
c = c.replace("$$", "$").split("&& cd /alertmanager")[0]
assert "/tmp/alertmanager.yml" in c
import os
c = c.replace("/run/secrets", sys.argv[1] + "/s")
c = c.replace("/etc/alertmanager/alertmanager.tmpl.yml", os.getcwd() + "/stacks/20-observability/config/alertmanager.tmpl.yml")
c = c.replace("/tmp/alertmanager.yml", sys.argv[1] + "/am.yml")
open(sys.argv[1] + "/render.sh", "w").write(c + "\n")
PY
mkdir "$tmp/s"
printf 000:x >"$tmp/s/telegram-bot-token"; printf %s -1 >"$tmp/s/telegram-chat-id"; printf x >"$tmp/s/n8n-webhook-token"
render() { env -i PATH="$PATH" sh "$tmp/render.sh" 2>/dev/null; }
render || { echo "FAIL: Rendern scheitert"; exit 1; }
check >/dev/null 2>&1 || { echo "FAIL: ohne hc-watchdog-url ungültige Config:"; check; exit 1; }
printf https://hc.example/abc >"$tmp/s/hc-watchdog-url"
render
grep -q 'url: "https://hc.example/abc"' "$tmp/am.yml" || { echo "FAIL: hc-watchdog-url kommt nicht an"; exit 1; }
: >"$tmp/s/telegram-bot-token"
! render || { echo "FAIL: leeres Bot-Token muss den Start verhindern"; exit 1; }
echo ok
