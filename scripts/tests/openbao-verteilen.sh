#!/usr/bin/env bash
# verteilen.sh (24-openbao): schreibt nur bei Änderung, atomar, nie leer und nie außerhalb der Gruppe.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
w=$t/tief/wurzel; mkdir -p "$w"   # tief: Ausbruch per ../ landet noch in $t
lauf() { cat >"$t/werte"; sh stacks/24-openbao/config/verteilen.sh "$t/werte" "$w" >>"$t/log" 2>&1 || fail "Exit-Code"; }
b() { printf '%s' "$1" | base64 -w0; }
wert=$'zeile 1 "$(id)"\nzeile 2 ü'
printf '    # 1798000000\n  g1 a %s\n  g1 b %s\n' "$(b "$wert")" "$(b alt)" | lauf
[ "$(cat "$w/g1/a")" = "$wert" ] || fail "Inhalt"
[ "$(stat -c %a "$w/g1/a")" = 444 ] || fail "Rechte"
ino=$(stat -c %i "$w/g1/a"); exec 3<"$w/g1/b"
printf 'g1 a %s\ng1 b %s\n' "$(b "$wert")" "$(b neu)" | lauf
[ "$(stat -c %i "$w/g1/a")" = "$ino" ] || fail "ohne Änderung neu geschrieben"
[ "$(cat "$w/g1/b")" = neu ] || fail "Änderung fehlt"
[ "$(cat <&3)" = alt ] || fail "nicht atomar: offene Datei wurde überschrieben"
printf 'g1 a\n../x c %s\ng1 b x %s\ng1 ../../y %s\ng1 b @@kaputt@@\ng2 c %s\n' "$(b x)" "$(b x)" "$(b x)" "$(b ok)" | lauf
[ "$(cat "$w/g1/a")" = "$wert" ] || fail "leerer Wert hat die Datei überschrieben"
[ "$(cat "$w/g1/b")" = neu ] || fail "kaputter Wert hat die Datei überschrieben"
[ "$(cat "$w/g2/c")" = ok ] || fail "ein Fehler hält die anderen Gruppen auf"
[ "$(find "$t" -type f | sort | tr "\n" " ")" = "$t/log $w/g1/a $w/g1/b $w/g2/c " ] || fail "unerwartete Dateien: $(find "$t" -type f)"
printf 'g2 d.yml %s\ng2 e.yaml %s\ng2 .yml %s\ng2 f.yml.yml %s\ng2.yml g %s\n' "$(b y)" "$(b x)" "$(b x)" "$(b x)" "$(b x)" | lauf
[ "$(find "$w" -type f | sort | tr "\n" " ")" = "$w/g1/a $w/g1/b $w/g2/c $w/g2/d.yml " ] || fail "Endung: $(find "$w" -type f)"
! grep -qF -e alt -e neu -e zeile <(sed 's/alte Datei bleibt//' "$t/log") || fail "Wert im Log"
echo ok
