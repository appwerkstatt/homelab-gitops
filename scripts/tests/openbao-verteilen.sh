#!/usr/bin/env bash
# verteilen.sh (24-openbao): schreibt nur bei Änderung, atomar, nie leer und nie außerhalb der Gruppe.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
mkdir "$t/_agent"
lauf() { cat >"$t/_agent/werte"; sh stacks/24-openbao/config/verteilen.sh "$t" >>"$t/_agent/log" 2>&1 || fail "Exit-Code"; }
b() { printf '%s' "$1" | base64 -w0; }
wert=$'zeile 1 "$(id)"\nzeile 2 ü'
printf '\n  g1 a %s\n  g1 b %s\n' "$(b "$wert")" "$(b alt)" | lauf
[ "$(cat "$t/g1/a")" = "$wert" ] || fail "Inhalt"
[ "$(stat -c %a "$t/g1/a")" = 444 ] || fail "Rechte"
ino=$(stat -c %i "$t/g1/a"); exec 3<"$t/g1/b"
printf 'g1 a %s\ng1 b %s\n' "$(b "$wert")" "$(b neu)" | lauf
[ "$(stat -c %i "$t/g1/a")" = "$ino" ] || fail "ohne Änderung neu geschrieben"
[ "$(cat "$t/g1/b")" = neu ] || fail "Änderung fehlt"
[ "$(cat <&3)" = alt ] || fail "nicht atomar: offene Datei wurde überschrieben"
printf 'g1 a\n../x c %s\ng1 ../../y %s\ng1 b @@kaputt@@\ng2 c %s\n' "$(b x)" "$(b x)" "$(b ok)" | lauf
[ "$(cat "$t/g1/a")" = "$wert" ] || fail "leerer Wert hat die Datei überschrieben"
[ "$(cat "$t/g1/b")" = neu ] || fail "kaputter Wert hat die Datei überschrieben"
[ "$(cat "$t/g2/c")" = ok ] || fail "ein Fehler hält die anderen Gruppen auf"
[ "$(find "$t" -type f | wc -l)" = 4 ] || fail "unerwartete Dateien: $(find "$t" -type f)"
! grep -qF -e alt -e neu -e zeile <(sed 's/alte Datei bleibt//' "$t/_agent/log") || fail "Wert im Log"
echo ok
