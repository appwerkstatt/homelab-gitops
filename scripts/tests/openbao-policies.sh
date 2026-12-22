#!/usr/bin/env bash
# Rechte der Konsole und der Aufbauten (policies/konsole.hcl, build.hcl.tmpl) gegen ein echtes OpenBao (dev).
# Braucht ein bao-Binary (BAO_BIN) oder docker, sonst übersprungen (in der CI ist das ein Fehler).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); cid=""; pid=""
trap '[ -z "$cid" ] || docker rm -f "$cid" >/dev/null 2>&1; [ -z "$pid" ] || kill "$pid" 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
port=18232; root=test-root-token-0816; BAO_ADDR=http://127.0.0.1:$port
if [ -n "${BAO_BIN:-}" ]; then
  HOME=$tmp "$BAO_BIN" server -dev -dev-root-token-id=$root -dev-listen-address=127.0.0.1:$port >"$tmp/bao.log" 2>&1 & pid=$!
elif docker info >/dev/null 2>&1; then
  img=$(grep -oE 'quay.io/openbao/openbao:[^ ]+' stacks/24-openbao/compose.yaml | head -1)
  cid=$(docker run -d -p 127.0.0.1:$port:8200 "$img" server -dev -dev-root-token-id=$root -dev-listen-address=0.0.0.0:8200) || fail "OpenBao startet nicht"
else
  [ -z "${CI:-}" ] || fail "weder BAO_BIN noch docker"
  echo "skip: weder BAO_BIN noch docker"; exit 0
fi
for _ in $(seq 60); do curl -fs "$BAO_ADDR/v1/sys/health" >/dev/null 2>&1 && break; sleep 0.5; done

# req <Token> <Methode> <Pfad> [JSON]: Antwort nach $tmp/antwort, HTTP-Code auf stdout
req() { curl -s -o "$tmp/antwort" -w '%{http_code}' -H "X-Vault-Token: $1" -X "$2" "$BAO_ADDR/v1/$3" ${4:+--data "$4"}; }
soll() { # soll <Code> <Token> <Methode> <Pfad> [JSON]
  local want=$1 got; shift
  got=$(req "$@")
  [ "$got" = "$want" ] || fail "$2 $3 ${4:-}: $got statt $want: $(cat "$tmp/antwort")"
}
ok() { # wie soll, jeder Erfolg zählt
  local got; got=$(req "$@")
  case "$got" in 200|204) ;; *) fail "$2 $3 ${4:-}: $got: $(cat "$tmp/antwort")" ;; esac
}
feld() { jq -r "$1" "$tmp/antwort"; }
kv='{"type":"kv","options":{"version":"2"}}'
policy() { ok $root PUT "sys/policies/acl/$1" "$(jq -Rs '{policy: .}')"; }

# --- Stand wie nach secrets-einrichten.sh ---
ok $root POST sys/auth/approle '{"type":"approle"}'
for m in labor nas obs konsole; do ok $root POST sys/mounts/$m "$kv"; done
soll 200 $root GET sys/auth
approle=$(feld '.data["approle/"].accessor')
policy konsole <stacks/24-openbao/policies/konsole.hcl
sed "s/__APPROLE__/$approle/" stacks/24-openbao/policies/build.hcl.tmpl | policy build
policy nas-agent <stacks/24-openbao/policies/nas-agent.hcl
for r in konsole nas-agent backup; do
  ok $root POST auth/approle/role/$r "{\"token_policies\":[\"$r\"]}"
  ok $root POST auth/approle/role/$r/role-id "{\"role_id\":\"$r\"}"
done
for p in labor/data/x nas/data/x; do ok $root POST $p '{"data":{"a":"b"}}'; done
login() { # login <Role-ID> <Secret-ID>
  soll 200 "" POST auth/approle/login "{\"role_id\":\"$1\",\"secret_id\":\"$2\"}"
  feld .auth.client_token
}
als_rolle() { ok $root POST "auth/approle/role/$1/secret-id" '{}'; login "$1" "$(feld .data.secret_id)"; }
k=$(als_rolle konsole); agent=$(als_rolle nas-agent)

# --- Konsole: das muss gehen (Ablauf je Aufbau) ---
rolle='{"token_policies":["build"],"token_ttl":"15m","token_max_ttl":"15m","secret_id_ttl":"0"}'
for a in a-1 a-2; do
  ok "$k" POST sys/mounts/clusters/$a "$kv"
  ok "$k" POST auth/approle/role/build-$a "$rolle"
  ok "$k" POST auth/approle/role/build-$a/role-id "{\"role_id\":\"$a\"}"
  sleep 1   # kv-v2 richtet sich nach dem Anlegen kurz ein
  ok "$k" POST clusters/$a/data/s3 '{"data":{"wert":"'$a'"}}'
done
ok "$k" POST auth/approle/role/build-a-3 '{"role_id":"a-3","token_policies":"build","token_ttl":"15m","token_max_ttl":900}'   # alles in einem Aufruf
soll 200 "$k" GET sys/mounts
soll 200 "$k" LIST auth/approle/role
soll 200 "$k" LIST auth/approle/role/
soll 200 "$k" GET auth/approle/role/build-a-1
ok "$k" POST obs/data/a-1 '{"data":{"cluster":"a","token":"t"}}'
ok "$k" POST obs/data/a-1 '{"data":{"cluster":"a","token":"t2","previous":"t"}}'
soll 200 "$k" GET obs/data/a-1
soll 200 "$k" LIST obs/metadata
soll 200 "$k" GET labor/data/x
ok "$k" POST konsole/data/s3 '{"data":{"a":"b"}}'
soll 200 "$k" GET konsole/data/s3

# Secret-IDs: ohne Body und mit {}, auflisten, einzeln ungültig machen
ok "$k" POST auth/approle/role/build-a-1/secret-id; alt=$(feld .data.secret_id); alt_acc=$(feld .data.secret_id_accessor)
ok "$k" POST auth/approle/role/build-a-1/secret-id '{}'; neu=$(feld .data.secret_id)
soll 200 "$k" LIST auth/approle/role/build-a-1/secret-id
[ "$(feld '.data.keys | length')" = 2 ] || fail "Accessors der Secret-IDs"
ok "$k" POST auth/approle/role/build-a-1/secret-id-accessor/destroy "{\"secret_id_accessor\":\"$alt_acc\"}"
soll 400 "" POST auth/approle/login "{\"role_id\":\"a-1\",\"secret_id\":\"$alt\"}"
b=$(login a-1 "$neu")

# --- Konsole: das darf nicht gehen ---
soll 403 "$k" POST sys/mounts/fremd "$kv"
soll 403 "$k" POST sys/mounts/clusters "$kv"
soll 403 "$k" DELETE sys/mounts/nas
soll 403 "$k" POST sys/mounts/clusters/x '{"type":"ssh"}'
soll 403 "$k" POST sys/mounts/clusters/x '{"type":"kv","config":{"passthrough_request_headers":["X-Vault-Token"]}}'
soll 403 "$k" POST sys/mounts/clusters/a-1/tune '{"max_lease_ttl":"1h"}'
soll 403 "$k" POST sys/remount '{"from":"nas","to":"clusters/nas"}'
soll 403 "$k" GET nas/data/x
soll 403 "$k" LIST nas/metadata
soll 403 "$k" POST labor/data/x '{"data":{"a":"c"}}'
soll 403 "$k" PUT sys/policies/acl/build '{"policy":"path \"*\" { capabilities = [\"read\"] }"}'
soll 403 "$k" PUT sys/policies/acl/neu '{"policy":""}'
soll 403 "$k" GET sys/auth
soll 403 "$k" POST auth/token/create '{"policies":["build"]}'
soll 403 "$k" POST identity/entity '{"name":"x","policies":["root"]}'
for r in backup nas-agent konsole; do
  soll 403 "$k" POST auth/approle/role/$r "$rolle"
  soll 403 "$k" POST auth/approle/role/$r/secret-id '{}'
  soll 403 "$k" GET auth/approle/role/$r
  soll 403 "$k" DELETE auth/approle/role/$r
done
# Nur Policy build, egal über welches Feld, welche Schreibweise und welchen Unterpfad
for p in '"root"' '["root"]' '"build,root"' '["build","root"]' '["build,root"]' '"nas-agent"' '["konsole"]'; do
  for f in token_policies policies Token_Policies; do
    for u in "" /policies /token-policies; do
      got=$(req "$k" POST auth/approle/role/build-a-1$u "{\"$f\":$p}")
      case "$u:$got" in *:403|/token-policies:404) ;; *) fail "build-a-1$u mit $f=$p: $got" ;; esac
    done
  done
done
for body in '{"bind_secret_id":false}' '{"token_period":"1h"}' '{"token_type":"batch"}' '{"token_bound_cidrs":"0.0.0.0/0"}'; do
  soll 403 "$k" POST auth/approle/role/build-a-1 "$body"
done
# Role-IDs: eine vergebene nimmt OpenBao nicht an. Andere Schreibweise geht, öffnet aber nichts Fremdes.
req "$k" POST auth/approle/role/build-a-4 '{"role_id":"backup","token_policies":"build"}' >/dev/null
grep -q 'already in use' "$tmp/antwort" || fail "Role-ID backup: $(cat "$tmp/antwort")"
got=$(req "$k" POST auth/approle/role/build-a-1/role-id '{"role_id":"backup"}')
case "$got" in 2*) fail "Role-ID backup für build-a-1 angenommen" ;; esac
grep -q 'already in use' "$tmp/antwort" || fail "Role-ID backup: $(cat "$tmp/antwort")"
ok "$k" POST auth/approle/role/build-a-5 '{"role_id":"Nas-Agent","token_policies":"build"}'
ok "$k" POST auth/approle/role/build-a-5/secret-id '{}'; fremd=$(login Nas-Agent "$(feld .data.secret_id)")
soll 403 "$fremd" GET nas/data/x
soll 403 "$k" POST auth/approle/role/build-a-1/custom-secret-id '{"secret_id":"selbst-gewaehlt"}'
soll 403 "$k" POST auth/approle/role/build-a-1/bind-secret-id '{"bind_secret_id":false}'
soll 200 $root GET auth/approle/role/build-a-1
[ "$(feld '.data.token_policies | join(",")')" = build ] || fail "Policies der Rolle build-a-1 geändert"

# --- Aufbau a-1: liest nur seine eigenen Werte ---
soll 200 "$b" GET clusters/a-1/data/s3
[ "$(feld .data.data.wert)" = a-1 ] || fail "Aufbau liest falschen Wert"
soll 403 "$b" GET clusters/a-2/data/s3
soll 403 "$b" POST clusters/a-1/data/s3 '{"data":{"wert":"x"}}'
soll 403 "$b" DELETE clusters/a-1/data/s3
for p in labor/data/x nas/data/x obs/data/a-1 konsole/data/s3 sys/mounts; do soll 403 "$b" GET $p; done

# --- Agent: liest obs, schreibt nicht, sieht konsole nicht ---
soll 200 "$agent" LIST obs/metadata
soll 200 "$agent" GET obs/data/a-1
soll 403 "$agent" POST obs/data/a-1 '{"data":{"token":"x"}}'
soll 403 "$agent" DELETE obs/metadata/a-1
soll 403 "$agent" GET konsole/data/s3
soll 403 "$agent" GET clusters/a-1/data/s3

# --- Abbau: Rolle, Mount, Monitoring weg, laufendes Token findet nichts mehr ---
ok "$k" DELETE obs/metadata/a-1
soll 404 $root GET obs/data/a-1
ok "$k" DELETE auth/approle/role/build-a-1
soll 400 "" POST auth/approle/login "{\"role_id\":\"a-1\",\"secret_id\":\"$neu\"}"
ok "$k" DELETE sys/mounts/clusters/a-1
case "$(req "$b" GET clusters/a-1/data/s3)" in 403|404) ;; *) fail "Mount weg, Token liest noch" ;; esac
echo ok
