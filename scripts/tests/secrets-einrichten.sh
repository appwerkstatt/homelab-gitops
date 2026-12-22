#!/usr/bin/env bash
# secrets-einrichten.sh gegen ein echtes OpenBao (dev), mit Stubs für op, ssh, docker (Garage auf dem NAS) und mountpoint.
# Braucht docker oder ein bao-Binary (BAO_BIN).
# shellcheck disable=SC2012  # ls: nur eigene, einfache Dateinamen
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
printf '#!/bin/bash\necho "ssh $*" >>"%s/argv"\n[[ ! -e "%s/ssh-kaputt" || "$*" != *"test -s"*onepassword-token* ]] || exit 255\n[[ ! -e "%s/ssh-weg" || "$*" != *"mv -f"*"$(cat "%s/ssh-weg" 2>/dev/null)"* ]] || weg=1\n[ "$1" = -n ] && { shift; exec </dev/null; }\nshift\nbash -c "$*"; rc=$?\n[ -z "${weg:-}" ] || exit 255\nexit $rc\n' "$tmp" "$tmp" "$tmp" "$tmp" >"$tmp/bin/ssh"
printf '#!/bin/bash\n[ ! -e "%s/kein-dataset" ]\n' "$tmp" >"$tmp/bin/mountpoint"
printf '#!/bin/bash\nexit 0\n' >"$tmp/bin/chown"
printf '#!/bin/bash\n[[ ! -e "%s/mv-kaputt" || "$*" != *garage-admin-token* ]] || exit 1\nexec "%s" "$@"\n' "$tmp" "$(command -v mv)" >"$tmp/bin/mv"
# Garage 2.6.0: create -q gibt nur <ID>.<Geheimnis> aus, Löschen einer unbekannten ID ist ein Fehler.
garage_db=$tmp/garage; mkdir "$garage_db"   # je Token eine Datei <ID>, Inhalt: Name
cat >"$tmp/bin/docker" <<STUB
#!/bin/bash
echo "docker \$*" >>"$tmp/argv"
db=$garage_db
STUB
cat >>"$tmp/bin/docker" <<'STUB'
[ "$1 $2 $3" = "exec garages3-garage-1 /garage" ] || exit 126
shift 3
case "$*" in
  "admin-token create -q --scope CreateBucket,GetBucketInfo,ListBuckets,UpdateBucket,CreateKey,ListKeys,DeleteKey,AllowBucketKey labor-konsole")
    [ ! -e "$db-create-kaputt" ] || { echo "Error: kaputt" >&2; exit 1; }
    id=$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n'); t=$id.geheim_-$id
    echo labor-konsole >"$db/$id"; echo "$t" >>"$db-geheim"
    [ ! -e "$db-create-komisch" ] || { echo "This is your secret bearer token:"; }
    echo "$t" ;;
  "json-api ListAdminTokens")
    [ ! -e "$db-list-kaputt" ] || exit 1
    { echo '{"id":null,"name":"admin_token (from daemon configuration)"}'
      for f in "$db"/*; do printf '{"id":"%s","name":"%s"}\n' "$(basename "$f")" "$(cat "$f")"; done; } | jq -s . ;;
  "admin-token delete --yes "*)
    [ -e "$db/$4" ] || { echo "Error: 0 matching admin tokens" >&2; exit 1; }
    rm "$db/$4"; echo "Admin API token has been deleted." ;;
  *) echo "Error: unbekannt: $*" >&2; exit 1 ;;
esac
STUB
echo fremd >"$garage_db/00fremd00"
chmod +x "$tmp"/bin/*
mkdir "$tmp/tmpdir"
export SECRETS_DIR=$tmp/nas NAS_SSH=test TMPDIR=$tmp/tmpdir
run() { printf '%s\n' "${tok:-$root}" | PATH="$tmp/bin:$PATH" bash scripts/secrets-einrichten.sh "$@" >"$tmp/out" 2>&1; local rc=$?; cat "$tmp/out" >>"$tmp/out-alle"; return $rc; }
b=$tmp/nas/_bootstrap; k=$tmp/nas/_konsole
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

# Garage aus: der Service Account entsteht trotzdem.
touch "$garage_db-create-kaputt"; run && fail "Garage-Fehler muss abbrechen"; rm "$garage_db-create-kaputt"
[ -s "$b/onepassword-token" ] || fail "Garage-Fehler hält nas-sync auf"
run || { cat "$tmp/out"; fail "Lauf nach Garage-Fehler"; }
[ "$(cat "$b/onepassword-token")" = "$sa_token" ] || fail "Token des Service Accounts"
for f in nas-agent-secret-id bao-sync-secret-id onepassword-token; do
  [ "$(stat -c %a "$b/$f")" = 400 ] || fail "Rechte $f"
done
[ "$(stat -c %a "$tmp/nas")" = 700 ] || fail "Rechte Dataset"
[ "$(stat -c %a "$b")" = 700 ] || fail "Rechte _bootstrap"
# Die Konsole (uid 10001) bindet nur _konsole ein und muss dort lesen können.
[ "$(stat -c %a "$k")" = 755 ] || fail "Rechte _konsole"
for f in openbao-secret-id garage-admin-token; do
  [ "$(stat -c %a "$k/$f")" = 444 ] || fail "Rechte $f"
done
[ "$(ls -A "$k" | wc -l)" = 2 ] || fail "unerwartete Dateien in _konsole"
[ "$(cat "$k/garage-admin-token")" = "$(cat "$garage_db-geheim")" ] || fail "Garage-Token"
[ "$(wc -l <"$k/garage-admin-token")" = 0 ] || fail "Zeilenumbruch am Garage-Token"
for r in nas-agent bao-sync konsole; do
  api GET "auth/approle/role/$r" | jq -e '.data | .secret_id_ttl == 0 and .token_ttl == 3600' >/dev/null || fail "Laufzeiten der Rolle $r"
done

stand() { cat "$b"/* "$k"/* | sha256sum; ls "$garage_db"; }
before=$(stand); run || fail "zweiter Lauf"
[ "$before" = "$(stand)" ] || fail "zweiter Lauf ändert Dateien oder Garage-Tokens"
# 3 Mounts, 3 Secret-IDs, Garage-Token, Service Account
! grep -q Achtung "$tmp/out" || { cat "$tmp/out"; fail "Warnung ohne Anlass"; }
[ "$(grep -c 'schon da' "$tmp/out")" = 8 ] || { cat "$tmp/out"; fail "zweiter Lauf meldet nicht 8x 'schon da'"; }

# Konsole: legt einen Aufbau an; dessen Identität liest nur den eigenen Mount (Policy build mit echtem Accessor).
konsole=$(login konsole "$k/openbao-secret-id")
for a in a-1 a-2; do
  [ "$(code "$konsole" POST sys/mounts/clusters/$a '{"type":"kv","options":{"version":"2"}}')" = 204 ] || fail "Konsole legt Mount an"
  sleep 1
  [ "$(code "$konsole" POST clusters/$a/data/x '{"data":{"a":"b"}}')" = 200 ] || fail "Konsole schreibt in den Mount"
done
[ "$(code "$konsole" POST auth/approle/role/build-a-1 '{"token_policies":["build"],"role_id":"a-1"}')" = 204 ] || fail "Konsole legt Rolle an"
api POST auth/approle/role/build-a-1/secret-id '{}' | jq -rj .data.secret_id >"$tmp/build-id"
build=$(login a-1 "$tmp/build-id")
[ "$(code "$build" GET clusters/a-1/data/x)" = 200 ] || fail "Aufbau liest eigenen Mount"
[ "$(code "$build" GET clusters/a-2/data/x)" = 403 ] || fail "Aufbau darf fremden Mount nicht lesen"
[ "$(code "$konsole" POST konsole/data/x '{"data":{"a":"b"}}')" = 200 ] || fail "Konsole schreibt konsole"
[ "$(code "$konsole" POST obs/data/x '{"data":{"a":"b"}}')" = 200 ] || fail "Konsole schreibt obs"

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

cp "$k/openbao-secret-id" "$tmp/alt-konsole"; run --rotate konsole || fail "--rotate konsole"
[ -z "$(login konsole "$tmp/alt-konsole")" ] || fail "alte Secret-ID der Konsole gilt noch"
[ -n "$(login konsole "$k/openbao-secret-id")" ] || fail "neue Secret-ID der Konsole gilt nicht"

# Garage-Token: neu anlegen, dann das alte löschen, fremde Tokens nie.
garage_ok() {   # genau ein Token labor-konsole, und zwar das aus der Datei; das fremde bleibt
  [ "$(ls "$garage_db" | sort)" = "$(printf '%s\n' 00fremd00 "$(cut -d. -f1 "$k/garage-admin-token")" | sort)" ] || { ls "$garage_db"; fail "$1"; }
  [ "$(ls -A "$k" | wc -l)" = 2 ] || fail "$1: Reste in _konsole"
}
garage_ok "nach dem Anlegen"
alt=$(cat "$k/garage-admin-token"); run --rotate garage || { cat "$tmp/out"; fail "--rotate garage"; }
[ "$alt" != "$(cat "$k/garage-admin-token")" ] || fail "--rotate garage ändert nichts"
garage_ok "--rotate garage"
alt=$(cat "$k/garage-admin-token")
# Abbruch zwischen Anlegen und Speichern: melden, altes Token bleibt, der nächste Lauf räumt auf
touch "$tmp/mv-kaputt"; run --rotate garage && fail "Speichern gescheitert, Skript meldet Erfolg"; rm "$tmp/mv-kaputt"
for x in 'nicht gespeichert' '--rotate garage' 'admin-token delete'; do
  grep -qF -- "$x" "$tmp/out" || { cat "$tmp/out"; fail "Hinweis zum Aufräumen fehlt: $x"; }
done
[ "$alt" = "$(cat "$k/garage-admin-token")" ] && [ -e "$garage_db/${alt%%.*}" ] || fail "altes Token nach Abbruch weg"
[ "$(ls -A "$k" | wc -l)" = 2 ] || fail "Zwischendatei nach Abbruch"
run --rotate garage || fail "--rotate garage nach Abbruch"
garage_ok "nach Abbruch und Neustart"
# Dasselbe beim ersten Anlegen: ein Neustart ohne Option genügt
rm "$k/garage-admin-token"; touch "$tmp/mv-kaputt"; run && fail "erstes Speichern gescheitert, Skript meldet Erfolg"; rm "$tmp/mv-kaputt"
[ ! -e "$k/garage-admin-token" ] || fail "halbe Datei"
grep -qF -- '--rotate garage' "$tmp/out" || fail "Hinweis nennt --rotate garage nicht"
run || fail "Lauf nach Abbruch"; garage_ok "erstes Anlegen nach Abbruch"
alt=$(cat "$k/garage-admin-token")
for x in create-kaputt create-komisch list-kaputt; do
  touch "$garage_db-$x"; run --rotate garage && fail "$x: Skript meldet Erfolg"; rm "$garage_db-$x"
  [ "$x" = list-kaputt ] || [ "$alt" = "$(cat "$k/garage-admin-token")" ] || fail "$x: Datei geändert"
done
grep -q 'gelten noch' "$tmp/out" || fail "Hinweis fehlt: alte Garage-Tokens gelten noch"
run --rotate garage || fail "--rotate garage nach Fehlern"; garage_ok "nach Fehlern"

# ssh bricht ab, nachdem die Datei schon liegt: der nächste Lauf warnt, --rotate räumt auf.
echo garage-admin-token >"$tmp/ssh-weg"; run --rotate garage && fail "ssh-Abbruch, Skript meldet Erfolg"
grep -qF -- 'secrets-einrichten.sh --rotate garage' "$tmp/out" || fail "Hinweis nach ssh-Abbruch"
echo openbao-secret-id >"$tmp/ssh-weg"; run --rotate konsole && fail "ssh-Abbruch bei der Secret-ID, Skript meldet Erfolg"
rm "$tmp/ssh-weg"; run || fail "Warnungen dürfen nicht abbrechen"
for x in garage konsole; do
  grep -qE -- "Achtung.*--rotate $x\$" "$tmp/out" || { cat "$tmp/out"; fail "Warnung fehlt: $x"; }
done
[ "$(grep -c Achtung "$tmp/out")" = 2 ] || fail "zu viele Warnungen"
touch "$garage_db-list-kaputt" "$tmp/list-kaputt"; run || fail "nicht prüfbar ist kein Abbruch"; rm "$garage_db-list-kaputt" "$tmp/list-kaputt"
[ "$(grep -c 'nicht prüfbar' "$tmp/out")" = 4 ] || fail "Hinweis fehlt: nicht prüfbar"
for x in "--rotate garage" "--rotate konsole" ""; do
  # shellcheck disable=SC2086  # Name und Option getrennt
  run $x || fail "Aufräumen nach ssh-Abbruch: $x"
done
! grep -q Achtung "$tmp/out" || fail "nach dem Aufräumen noch eine Warnung"
garage_ok "nach ssh-Abbruch"

touch "$tmp/ssh-kaputt"; run && fail "ssh-Abbruch gilt als 'Datei fehlt'"; rm "$tmp/ssh-kaputt"
[ "$(grep -c '^op ' "$tmp/argv")" = 2 ] || fail "op zu oft aufgerufen"
run --rotate quatsch && fail "--rotate mit unbekannter Rolle"
run --rotate && fail "--rotate ohne Rolle"

# Nichts Geheimes in Ausgabe oder Kommandozeilen.
for v in "$root" "$sa_token" "$(cat "$tmp/alt")" "$(cat "$b/bao-sync-secret-id")" "$(cat "$b/nas-agent-secret-id")" \
  "$(cat "$tmp/alt-konsole")" "$(cat "$k/openbao-secret-id")"; do
  ! grep -qF -- "$v" "$tmp/argv" "$tmp/out-alle" || fail "Geheimer Wert in Ausgabe oder Kommandozeile"
done
! grep -qF -f "$garage_db-geheim" "$tmp/argv" "$tmp/out-alle" || fail "Garage-Token in Ausgabe oder Kommandozeile"
[ -z "$(ls -A "$tmp/tmpdir")" ] || fail "Datei in TMPDIR zurückgelassen"
echo ok
