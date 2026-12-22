#!/usr/bin/env bash
# secrets-einrichten.sh gegen ein echtes OpenBao (dev), mit Stubs für op, ssh und mountpoint.
# Braucht docker oder ein bao-Binary (BAO_BIN).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); cid=""; pid=""
trap '[ -z "$cid" ] || docker rm -f "$cid" >/dev/null 2>&1; [ -z "$pid" ] || kill "$pid" 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
port=18231; root=test-root-token-0815; sa_token=ops_geheimes-sa-token-4711
export BAO_ADDR=http://127.0.0.1:$port
if [ -n "${BAO_BIN:-}" ]; then
  HOME=$tmp "$BAO_BIN" server -dev -dev-root-token-id=$root -dev-listen-address=127.0.0.1:$port >"$tmp/bao.log" 2>&1 & pid=$!
else
  img=$(grep -oE 'quay.io/openbao/openbao:[^ ]+' stacks/24-openbao/compose.yaml | head -1)
  cid=$(docker run -d -p 127.0.0.1:$port:8200 "$img" server -dev -dev-root-token-id=$root -dev-listen-address=0.0.0.0:8200) || fail "OpenBao startet nicht"
fi
for _ in $(seq 60); do curl -fs "$BAO_ADDR/v1/sys/health" >/dev/null 2>&1 && break; sleep 0.5; done
api() { curl -fsS -H "X-Vault-Token: $root" -X "$1" "$BAO_ADDR/v1/$2" ${3:+--data "$3"}; }
api POST sys/auth/approle '{"type":"approle"}' || fail "approle"
api POST sys/mounts/labor '{"type":"kv","options":{"version":"2"}}' || fail "labor"

# Stubs: protokollieren jede Kommandozeile; ssh führt den Befehl hier aus.
mkdir "$tmp/bin" "$tmp/nas"; real_curl=$(command -v curl)
printf '#!/bin/bash\necho "curl $*" >>"%s/argv"\n[[ ! -e "%s/list-kaputt" || "$*" != *"-X LIST"* ]] || exit 28\nexec "%s" "$@"\n' "$tmp" "$tmp" "$real_curl" >"$tmp/bin/curl"
printf '#!/bin/bash\necho "op $*" >>"%s/argv"\n[ ! -e "%s/op-kaputt" ] || exit 1\nprintf %%s "%s"\n' "$tmp" "$tmp" "$sa_token" >"$tmp/bin/op"
# shellcheck disable=SC2016
printf '#!/bin/bash\necho "ssh $*" >>"%s/argv"\n[[ ! -e "%s/ssh-kaputt" || "$*" != *"test -s"*onepassword-token* ]] || exit 255\n[ "$1" = -n ] && { shift; exec </dev/null; }\nshift\nexec bash -c "$*"\n' "$tmp" "$tmp" >"$tmp/bin/ssh"
printf '#!/bin/bash\n[ ! -e "%s/kein-dataset" ]\n' "$tmp" >"$tmp/bin/mountpoint"
printf '#!/bin/bash\nexit 0\n' >"$tmp/bin/chown"
chmod +x "$tmp"/bin/*
mkdir "$tmp/tmpdir"
export SECRETS_DIR=$tmp/nas NAS_SSH=test TMPDIR=$tmp/tmpdir
run() { printf '%s\n' "${tok:-$root}" | PATH="$tmp/bin:$PATH" bash scripts/secrets-einrichten.sh "$@" >"$tmp/out" 2>&1; local rc=$?; cat "$tmp/out" >>"$tmp/out-alle"; return $rc; }
b=$tmp/nas/_bootstrap
login() { "$real_curl" -fsS "$BAO_ADDR/v1/auth/approle/login" --data "{\"role_id\":\"$1\",\"secret_id\":\"$(cat "$2")\"}" 2>/dev/null | jq -r .auth.client_token; }
# code <Token> <Methode> <Pfad> [JSON] -> HTTP-Code
code() { "$real_curl" -s -o /dev/null -w '%{http_code}' -H "X-Vault-Token: $1" -X "$2" "$BAO_ADDR/v1/$3" ${4:+--data "$4"}; }

touch "$tmp/kein-dataset"; run && fail "ohne Dataset muss es abbrechen"
grep -q 'pool.dataset.create' "$tmp/out" || fail "Hinweis zum Dataset fehlt"
[ ! -e "$b" ] || fail "ohne Dataset darf nichts entstehen"
rm "$tmp/kein-dataset"

tok=falsches-token; run && fail "falsches Token muss abbrechen"; unset tok

touch "$tmp/op-kaputt"; run && fail "op-Fehler muss abbrechen"
[ ! -e "$b/onepassword-token" ] || fail "nach op-Fehler liegt eine Token-Datei da"
rm "$tmp/op-kaputt"

run || { cat "$tmp/out"; fail "Lauf nach op-Fehler"; }
[ "$(cat "$b/onepassword-token")" = "$sa_token" ] || fail "Token des Service Accounts"
for f in nas-agent-secret-id bao-sync-secret-id onepassword-token; do
  [ "$(stat -c %a "$b/$f")" = 400 ] || fail "Rechte $f"
done
[ "$(stat -c %a "$tmp/nas")" = 700 ] || fail "Rechte Dataset"
[ "$(stat -c %a "$b")" = 700 ] || fail "Rechte _bootstrap"
for r in nas-agent bao-sync; do
  api GET "auth/approle/role/$r" | jq -e '.data | .secret_id_ttl == 0 and .token_ttl == 3600' >/dev/null || fail "Laufzeiten der Rolle $r"
done

before=$(cat "$b"/* | sha256sum); run || fail "zweiter Lauf"
[ "$before" = "$(cat "$b"/* | sha256sum)" ] || fail "zweiter Lauf ändert Dateien"
[ "$(grep -c 'schon da' "$tmp/out")" = 4 ] || { cat "$tmp/out"; fail "zweiter Lauf meldet nicht 4x 'schon da'"; }

# Rechte: Sync schreibt, löscht aber nicht; Agent liest nur.
sync=$(login bao-sync "$b/bao-sync-secret-id"); agent=$(login nas-agent "$b/nas-agent-secret-id")
[ "$(code "$sync" POST nas/data/g '{"data":{"a":"b"}}')" = 200 ] || fail "Sync schreibt nas"
[ "$(code "$sync" POST nas/data/g '{"data":{"a":"neu"}}')" = 200 ] || fail "Sync ändert nas"
[ "$(code "$sync" GET nas/data/g)" = 200 ] || fail "Sync liest nas"
[ "$(code "$sync" DELETE nas/metadata/g)" = 403 ] || fail "Sync darf Versionen nicht löschen"
[ "$(code "$sync" POST labor/data/g '{"data":{"a":"b"}}')" = 200 ] || fail "Sync schreibt labor"
[ "$(code "$sync" DELETE nas/data/g)" = 403 ] || fail "Sync darf nicht löschen"
[ "$(code "$agent" GET nas/data/g)" = 200 ] || fail "Agent liest nas"
[ "$(code "$agent" LIST nas/metadata/)" = 200 ] || fail "Agent listet nas"
[ "$(code "$agent" POST nas/data/g '{"data":{"a":"c"}}')" = 403 ] || fail "Agent darf nicht schreiben"
[ "$(code "$agent" GET labor/data/g)" = 403 ] || fail "Agent darf labor nicht lesen"

cp "$b/bao-sync-secret-id" "$tmp/alt"; run --rotate bao-sync || fail "--rotate"
[ -z "$(login bao-sync "$tmp/alt")" ] || fail "alte Secret-ID gilt noch"
[ -n "$(login bao-sync "$b/bao-sync-secret-id")" ] || fail "neue Secret-ID gilt nicht"
[ -n "$(login nas-agent "$b/nas-agent-secret-id")" ] || fail "--rotate bao-sync hat nas-agent getroffen"
run --rotate "nas-agent bao-sync" && fail "--rotate mit zwei Rollen"
run --rotate bao-sync nas-agent && fail "--rotate mit zu vielen Argumenten"
touch "$tmp/list-kaputt"; run --rotate bao-sync && fail "alte Secret-ID gilt noch, Skript meldet Erfolg"
rm "$tmp/list-kaputt"; run --rotate bao-sync || fail "--rotate nach Abbruch"
[ "$(api LIST auth/approle/role/bao-sync/secret-id | jq '.data.keys | length')" = 1 ] || fail "mehr als eine Secret-ID"
touch "$tmp/ssh-kaputt"; run && fail "ssh-Abbruch gilt als 'Datei fehlt'"; rm "$tmp/ssh-kaputt"
[ "$(grep -c '^op ' "$tmp/argv")" = 2 ] || fail "op zu oft aufgerufen"
run --rotate quatsch && fail "--rotate mit unbekannter Rolle"
run --rotate && fail "--rotate ohne Rolle"

# Nichts Geheimes in Ausgabe oder Kommandozeilen.
for v in "$root" "$sa_token" "$(cat "$tmp/alt")" "$(cat "$b/bao-sync-secret-id")" "$(cat "$b/nas-agent-secret-id")"; do
  ! grep -qF -- "$v" "$tmp/argv" "$tmp/out-alle" || fail "Geheimer Wert in Ausgabe oder Kommandozeile"
done
[ -z "$(ls -A "$tmp/tmpdir")" ] || fail "Datei in TMPDIR zurückgelassen"
echo ok
