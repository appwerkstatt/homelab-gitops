#!/usr/bin/env bash
# secrets-vergleich.sh mit einem Stub für docker: findet jede Art von Abweichung und gibt nie einen Wert aus.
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
echo ok
