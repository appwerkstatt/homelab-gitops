#!/usr/bin/env bash
# secrets-vergleich.sh mit einem Stub für docker: findet jede Art von Abweichung und gibt nie einen Wert aus.
# Dazu: die Tabelle deckt alle Gruppen ab, die secrets-plan.sh noch als PENDING führt.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
mkdir "$tmp/bin" "$tmp/s"
cat >"$tmp/bin/docker" <<'STUB'
#!/bin/bash
case "$1" in
  ps) case "$*" in *service=searxng*) ;; *) printf '%s\n' "${*: -1}" ;; esac ;;
  exec) printf 'GEHEIM-datei' ;;
  inspect) case "$3" in
    *Config.Env*) printf 'A=b\nHOMEPAGE_VAR_GRAFANA_TOKEN=GEHEIM=mit=gleich\nHOMEPAGE_VAR_PAPERLESS_TOKEN=GEHEIM-neu\nHOMEPAGE_VAR_KONSOLE_TOKEN=\nPAPERLESS_DBPASS=GEHEIM-db\nPAPERLESS_SOCIALACCOUNT_PROVIDERS={"x": [{"client_id": "p", "secret": "GEHEIM-json",\n "s": 1}]}\n' ;;
    *Config.Cmd*) printf -- '--provider=x\n--client-secret=GEHEIM-arg==\n--cookie-secret=GEHEIM-cookie\n' ;;
    *Labels*) printf 'GEHEIM-label' ;;
  esac ;;
esac
STUB
chmod +x "$tmp/bin/docker"
put() { mkdir -p "$tmp/s/${1%/*}"; printf %s "$2" >"$tmp/s/$1"; }
run() { PATH="$tmp/bin:$PATH" SECRETS_ROOT="$tmp/s" bash -s -- "$@" <scripts/secrets-vergleich.sh >"$tmp/out" 2>&1; }
has() { grep -qE "$1" "$tmp/out" || { cat "$tmp/out"; fail "fehlt: $1"; }; }

put oauth2-proxy/client-secret 'GEHEIM-arg=='; put oauth2-proxy/cookie-secret GEHEIM-cookie
run oauth2-proxy || { cat "$tmp/out"; fail "alles gleich muss 0 liefern"; }
has '^2 gleich, 0 auffällig$'
put homepage/grafana-token 'GEHEIM=mit=gleich'; put homepage/paperless-token GEHEIM-alt; put homepage/konsole-token GEHEIM-k
! run homepage || fail "Abweichung nicht bemerkt"
has '^gleich +homepage/grafana-token$'; has '^ABWEICHUNG +homepage/paperless-token'; has '^HEUTE LEER +homepage/konsole-token'
put paperless/oidc-client-secret GEHEIM-json; put traefik/n8n-sso-secret GEHEIM-label; put vm-labor/konsole-status-token GEHEIM-datei
! run paperless n8n observability || fail "fehlende Dateien nicht bemerkt"
has '^gleich +paperless/oidc-client-secret$'; has '^gleich +traefik/n8n-sso-secret$'; has '^gleich +vm-labor/konsole-status-token$'
has '^DATEI FEHLT +paperless/db-password$'; has '^NICHT GESETZT +paperless/secret-key'; has '^CONTAINER FEHLT +searxng/secret'
! run gibtsnicht || fail "nichts verglichen muss scheitern"
run || true
! grep -q GEHEIM "$tmp/out" || fail "Wert in der Ausgabe"

python3 - <<'PY'
import re, sys, yaml
plan = yaml.safe_load(open("stacks/24-openbao/config/secrets.yaml"))["nas"]
pending = set(re.findall(r'"([a-z0-9-]+)"', re.search(r"PENDING = \{(.*?)\}", open("scripts/tests/secrets-plan.sh").read(), re.S).group(1)))
table = re.search(r"<<'TABLE'.*?\n(.*?)\nTABLE", open("scripts/secrets-vergleich.sh").read(), re.S).group(1)
rows = [l.split() for l in table.splitlines()]
have = {r[4] for r in rows}
want = {f"{g}/{n}" for g in pending for n in plan.get(g, {})}
projects = {}
import glob
for f in glob.glob("stacks/*/compose.yaml"):
    c = yaml.safe_load(open(f)); projects[c["name"]] = c
known = {f"{g}/{n}" for g in plan for n in plan[g]}
bad = [f"nicht in der Tabelle: {x}" for x in sorted(want - have)] + [f"nicht in secrets.yaml: {x}" for x in sorted(have - known)]
for p, s, kind, key, file in rows:
    if file not in want:
        continue   # schon umgestellt
    svc = projects.get(p, {}).get("services", {}).get(s)
    if svc is None:
        bad.append(f"{p}/{s} gibt es nicht")
    elif kind in ("env", "json") and key not in (svc.get("environment") or {}):
        bad.append(f"{p}/{s}: keine Variable {key}")
    elif kind == "arg" and not any(str(a).startswith(f"--{key}=") for a in svc["command"]):
        bad.append(f"{p}/{s}: kein Argument --{key}")
    elif kind == "label" and not any(l.startswith(f"{key}=") for l in svc["labels"]):
        bad.append(f"{p}/{s}: kein Label {key}")
if bad:
    print("\n".join("FAIL: " + b for b in bad)); sys.exit(1)
PY
echo ok
