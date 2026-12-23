#!/usr/bin/env bash
# Benutzerdatei von vmauth und Middleware-Datei von Traefik: bao-agent mit der echten agent.hcl gegen ein echtes OpenBao (dev), Ergebnis geprüft mit vmauth -dryRun.
# Braucht docker oder die Binaries BAO_BIN und VMAUTH_BIN, sonst übersprungen (in der CI ist das ein Fehler).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); cid=""; acid=""; pid=""; apid=""
ende() {
  [ -z "$acid$cid" ] || docker rm -f ${acid:+"$acid"} ${cid:+"$cid"} >/dev/null 2>&1
  [ -z "$apid$pid" ] || { kill ${apid:+"$apid"} ${pid:+"$pid"}; wait; } 2>/dev/null
  rm -rf "$tmp"
}
trap ende EXIT
fail() { echo "FAIL: $*"; exit 1; }
port=18233; root=test-root-token-0817; BAO_ADDR=http://127.0.0.1:$port
img=$(grep -oE 'quay.io/openbao/openbao:[^ ]+' stacks/24-openbao/compose.yaml | head -1)
va=$(grep -oE 'victoriametrics/vmauth:[^ ]+' stacks/20-observability/compose.yaml)
if ! docker info >/dev/null 2>&1 && { [ -z "${BAO_BIN:-}" ] || [ -z "${VMAUTH_BIN:-}" ]; }; then
  [ -z "${CI:-}" ] || fail "weder BAO_BIN und VMAUTH_BIN noch docker"
  echo "skip: weder BAO_BIN und VMAUTH_BIN noch docker"; exit 0
fi
if [ -n "${BAO_BIN:-}" ]; then
  HOME=$tmp "$BAO_BIN" server -dev -dev-root-token-id=$root -dev-listen-address=127.0.0.1:$port >"$tmp/bao.log" 2>&1 & pid=$!
else
  cid=$(docker run -d -p 127.0.0.1:$port:8200 "$img" server -dev -dev-root-token-id=$root -dev-listen-address=0.0.0.0:8200) || fail "OpenBao startet nicht"
fi
for _ in $(seq 60); do curl -fs "$BAO_ADDR/v1/sys/health" >/dev/null 2>&1 && break; sleep 0.5; done
api() { curl -fsS -H "X-Vault-Token: $root" -X "$1" "$BAO_ADDR/v1/$2" ${3:+--data "$3"} || fail "$1 $2"; }
put() { api POST "$1" "{\"data\":$2}" >/dev/null; }

# --- Stand vor dem ersten Lauf von bao-sync: nas/vmauth und obs fehlen ---
kv='{"type":"kv","options":{"version":"2"}}'
api POST sys/auth/approle '{"type":"approle"}'; api POST sys/mounts/nas "$kv"; sleep 1
api PUT sys/policies/acl/nas-agent "$(jq -Rs '{policy: .}' <stacks/24-openbao/policies/nas-agent.hcl)"
api POST auth/approle/role/nas-agent '{"token_policies":["nas-agent"]}'
api POST auth/approle/role/nas-agent/role-id '{"role_id":"nas-agent"}'
put nas/data/andere '{"wert":"eins"}'

# --- Agent mit der echten Konfiguration, nur Pfade und Takt angepasst ---
mkdir -p "$tmp/config" "$tmp/render" "$tmp/secrets/_bootstrap"
cp stacks/24-openbao/config/{agent-role-id,verteilen.sh} "$tmp/config/"
api POST auth/approle/role/nas-agent/secret-id '{}' | jq -rj .data.secret_id >"$tmp/secrets/_bootstrap/nas-agent-secret-id"
sed -E -e "s#\"/(config|secrets|render)#\"$tmp/\\1#g" -e 's/(static_secret_render_interval *= *)"1m"/\1"1s"/' \
  stacks/24-openbao/config/agent.hcl >"$tmp/config/agent.hcl"
grep -q '"1s"' "$tmp/config/agent.hcl" || fail "Takt in agent.hcl nicht gefunden"
if [ -n "${BAO_BIN:-}" ]; then
  HOME=$tmp BAO_ADDR=$BAO_ADDR "$BAO_BIN" agent -config="$tmp/config/agent.hcl" >"$tmp/agent.log" 2>&1 & apid=$!
else
  acid=$(docker run -d --user "$(id -u):$(id -g)" --network "container:$cid" -e BAO_ADDR=http://127.0.0.1:8200 -e HOME="$tmp" -v "$tmp:$tmp" \
    --entrypoint bao "$img" agent -config="$tmp/config/agent.hcl") || fail "bao-agent startet nicht"
fi
log() { if [ -n "$acid" ]; then docker logs "$acid" 2>&1; else cat "$tmp/agent.log"; fi ; }
auth=$tmp/secrets/vmauth/auth

# benutzer: je Benutzer eine Zeile "<Token> <gleichzeitig> <Pfade=Ziel>…", sortiert
benutzer() {
  python3 - "$auth" 2>"$tmp/yaml.log" <<'PY'
import sys, yaml
for line in sorted(" ".join([u["bearer_token"], str(u.get("max_concurrent_requests", "-"))]
        + [",".join(m["src_paths"]) + "=" + m["url_prefix"] for m in u["url_map"]])
        for u in yaml.safe_load(open(sys.argv[1]))["users"]):
    print(line)
PY
}
warte() { # warte <Was> <Befehl…>
  local was=$1; shift
  for _ in $(seq 60); do "$@" && return; sleep 0.5; done
  log | tail -30; benutzer; cat "$tmp/yaml.log" 2>/dev/null; fail "$was"
}
datei() { [ "$(cat "$tmp/secrets/$1" 2>/dev/null)" = "$2" ]; }
tokens() { [ "$(benutzer | cut -d' ' -f1 | xargs)" = "$1" ]; }   # sortierte Liste
gueltig() {
  if [ -n "${VMAUTH_BIN:-}" ]; then "$VMAUTH_BIN" -dryRun -auth.config="$auth" >"$tmp/vmauth.log" 2>&1
  else docker run --rm -v "$tmp/secrets/vmauth:/etc/vmauth:ro" "$va" -dryRun -auth.config=/etc/vmauth/auth >"$tmp/vmauth.log" 2>&1; fi \
    || { cat "$tmp/vmauth.log"; fail "vmauth lehnt die Datei ab: $1"; }
}

warte "ohne nas/vmauth und obs fehlen die anderen Gruppen" datei andere/wert eins
put nas/data/andere '{"wert":"zwei"}'
warte "ohne nas/vmauth und obs kommen Änderungen nicht an" datei andere/wert zwei
[ ! -e "$auth" ] || fail "Benutzerdatei ohne Zugänge"

# --- Middleware von Traefik: ohne Wert keine Datei, Sonderzeichen bleiben erhalten, ein leerer Wert ändert nichts ---
sso=$tmp/secrets/traefik-dynamic/n8n-sso.yml
[ ! -e "$sso" ] || fail "Middleware-Datei ohne Wert"
header() { [ "$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["http"]["middlewares"]["n8n-sso-secret"]["headers"]["customRequestHeaders"]["X-N8n-Sso-Secret"])' "$sso" 2>/dev/null)" = "$1" ]; }
put nas/data/traefik '{"n8n-sso-secret":"a: \"b\" #c","cf-dns-api-token":"cf"}'
warte "Middleware von Traefik" header 'a: "b" #c'
put nas/data/traefik '{"n8n-sso-secret":"sso-wert","cf-dns-api-token":"cf"}'
warte "neuer Wert in der Middleware" header sso-wert
put nas/data/traefik '{"n8n-sso-secret":"","cf-dns-api-token":"cf2"}'
warte "leerer Wert hält die Gruppe auf" datei traefik/cf-dns-api-token cf2
sleep 2; header sso-wert || fail "leerer Wert hat die Middleware geändert"
# Zerstörte Version: früher ein Fehler im Template, der alle Gruppen anhielt
v=$(api GET nas/metadata/traefik | jq .data.current_version); api PUT nas/destroy/traefik "{\"versions\":[$v]}"
put nas/data/vmauth '{"n8n-read-token":"x"}'; api PUT nas/destroy/vmauth '{"versions":[1]}'; sleep 2
put nas/data/andere '{"wert":"trotzdem"}'
warte "zerstörte Version hält die anderen Gruppen auf" datei andere/wert trotzdem
header sso-wert || fail "zerstörte Version hat die Middleware geändert"
api DELETE nas/metadata/vmauth; rm -f "$auth"

# --- Nur n8n, obs leer. Das frühere gemeinsame Schreib-Token (labor-write-token) gibt keinen Zugang mehr. ---
api POST sys/mounts/obs "$kv"; sleep 1
put nas/data/vmauth '{"n8n-read-token":"n8n-lesen","labor-write-token":"labor-schreiben"}'
warte "Zugang von n8n" tokens "n8n-lesen"
gueltig "nur n8n"
fest="n8n-lesen - /api/v1/query,/api/v1/query_range,/api/v1/series,/api/v1/labels,/api/v1/label/[^/]+/values=http://victoriametrics:8428 /loki/api/v1/query,/loki/api/v1/query_range,/loki/api/v1/labels,/loki/api/v1/label/[^/]+/values=http://loki:3100"
[ "$(benutzer)" = "$fest" ] || { benutzer; fail "Rechte von n8n"; }

# --- Zwei Aufbauten, einer mitten im Erneuern ---
put obs/data/k0s-pi5-39 '{"cluster":"k0s-pi5","token":"a-neu","previous":"a-alt"}'
put obs/data/talos-7 '{"cluster":"talos","token":"b-neu"}'
warte "zwei Aufbauten" tokens "a-alt a-neu b-neu n8n-lesen"
gueltig "zwei Aufbauten"
schreiben() { echo "$1 8 /api/v1/write=http://vm-labor:8428/?extra_label=cluster=$2 /loki/api/v1/push=http://loki:3100"; }
[ "$(benutzer)" = "$(schreiben a-alt k0s-pi5; schreiben a-neu k0s-pi5; schreiben b-neu talos; echo "$fest")" ] || { benutzer; fail "Rechte der Aufbauten"; }

# --- Kaputte Einträge treffen nur sich selbst, doppelte Tokens stehen einmal da ---
put obs/data/ohne-cluster '{"token":"x1"}'
put obs/data/leerer-cluster '{"cluster":"","token":"x2"}'
put obs/data/ohne-token '{"cluster":"c","previous":""}'
put obs/data/null-token '{"cluster":"c","token":null}'
put obs/data/zeichen '{"cluster":"c","token":"x\"\n  - y","previous":"%{HOME}"}'
put obs/data/leer '{}'
put obs/data/ordner/tief '{"cluster":"c","token":"x3"}'
put obs/data/geloescht '{"cluster":"c","token":"x4"}'; api DELETE obs/data/geloescht
put obs/data/doppelt '{"cluster":"c","token":"d","previous":"d"}'
put obs/data/fremd '{"cluster":"c","token":"n8n-lesen","previous":"b-neu"}'
put obs/data/sonder '{"cluster":"a&b=\"c\" %{HOME}","token":"e"}'
warte "kaputte Einträge" tokens "a-alt a-neu b-neu d e n8n-lesen"
gueltig "kaputte Einträge"
grep -qF 'e 8 /api/v1/write=http://vm-labor:8428/?extra_label=cluster=a%26b%3D%22c%22+%25%7BHOME%7D ' <<<"$(benutzer)" || { benutzer; fail "Cluster nicht maskiert"; }
[ "$(benutzer | grep -E '^n8n-')" = "$fest" ] || fail "fremder Eintrag ändert den Zugang von n8n"

# --- Weg: gelöschter Eintrag (Abbau), gelöschte Version ---
api DELETE obs/metadata/k0s-pi5-39; api DELETE obs/data/doppelt
warte "gelöschte Einträge" tokens "b-neu e n8n-lesen"
gueltig "nach dem Löschen"

# --- n8n-Token leer: der Rest bleibt gültig ---
api DELETE obs/metadata/fremd
put nas/data/vmauth '{"n8n-read-token":null}'
warte "ohne Token von n8n" tokens "b-neu e"
put nas/data/vmauth '{"n8n-read-token":"n8n-lesen"}'
warte "Token von n8n wieder da" tokens "b-neu e n8n-lesen"

# --- Letzter Aufbau weg: nur n8n bleibt ---
for e in $(api LIST obs/metadata | jq -r '.data.keys[] | select(endswith("/") | not)'); do api DELETE "obs/metadata/$e"; done
warte "letzter Aufbau weg" tokens "n8n-lesen"
gueltig "letzter Aufbau weg"

# --- Rechte auf obs weg: alte Datei bleibt, die anderen Gruppen laufen weiter ---
api PUT sys/policies/acl/nas-agent "$(grep -v '^path "obs/' stacks/24-openbao/policies/nas-agent.hcl | jq -Rs '{policy: .}')"
put nas/data/andere '{"wert":"drei"}'
warte "ohne Rechte auf obs kommen andere Werte nicht an" datei andere/wert drei
tokens "n8n-lesen" || fail "ohne Rechte auf obs ist die Benutzerdatei geändert"
! grep -qE 'a-neu|b-neu|n8n-lesen|labor-schreiben|sso-wert' <<<"$(log)" || fail "Token im Log"
echo ok
