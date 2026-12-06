#!/usr/bin/env bash
# Rechenlogik des Fahrtenbuchs (stacks/13-n8n/fahrtenbuch/schema.sql) gegen ein echtes Postgres:
# km aus Kilometerständen, Plausibilität, Lücken, Mini-km aus Home Assistant, Satz pro km und Saldo.
# Startet ein Wegwerf-Postgres aus den lokalen Binaries (GitHub-Runner und Ubuntu haben sie);
# mit PGHOST/PGPORT/PGUSER gesetzt wird stattdessen dieser Server benutzt (Datenbank fahrtenbuch_test).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
schema=$PWD/stacks/13-n8n/fahrtenbuch/schema.sql

if [ -z "${PGHOST:-}" ]; then
  bin=$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)
  [ -x "$bin/initdb" ] || { echo "SKIP: kein Postgres (initdb) gefunden"; exit 0; }
  tmp=$(mktemp -d)
  as=()
  if [ "$(id -u)" = 0 ]; then chown postgres "$tmp"; as=(runuser -u postgres --); fi
  "${as[@]}" "$bin/initdb" -D "$tmp/data" -A trust -U postgres >/dev/null || exit 1
  "${as[@]}" "$bin/pg_ctl" -D "$tmp/data" -w -l "$tmp/log" \
    -o "-k $tmp -p 55432 -c listen_addresses= -c timezone=UTC" start >/dev/null || { cat "$tmp/log"; exit 1; }
  trap '"${as[@]}" "$bin/pg_ctl" -D "$tmp/data" -m immediate stop >/dev/null; rm -rf -- "${tmp:?}"' EXIT
  export PGHOST=$tmp PGPORT=55432 PGUSER=postgres
fi
PGOPTIONS='-c client_min_messages=warning' psql -qX -d postgres -c 'drop database if exists fahrtenbuch_test' -c 'create database fahrtenbuch_test' || exit 1
export PGDATABASE=fahrtenbuch_test
# zweimal: das Schema muss wiederholt laufen können (Einrichten nach jedem Update)
export PGOPTIONS='-c client_min_messages=warning'
psql -qX -v ON_ERROR_STOP=1 -f "$schema" >/dev/null && psql -qX -v ON_ERROR_STOP=1 -f "$schema" >/dev/null \
  || { echo "FAIL: schema.sql"; exit 1; }

fail=0
q() { psql -qXtA -v ON_ERROR_STOP=1 -c "$1"; }
eq() { # eq <Beschreibung> <erwartet> <SQL>
  local got; got=$(q "$3" 2>&1)
  if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: erwartet '$2', bekommen '$got'"; fail=1; fi
}
m() { q "select fahrtenbuch.melden('$1'::jsonb)"; }
T=2026-11  # Testmonat

m '{"person":"Tom","auto":"Polo","ereignis":"ende","km":10000,"zeit":"'$T'-02T10:00:00+01"}' >/dev/null
eq "erster Polo-Stand = Startwert, 0 km" "0.0|fertig" "select km, status from fahrtenbuch.fahrten order by id desc limit 1"

m '{"person":"Tom","auto":"Polo","ereignis":"start","lat":53.3459,"lon":9.9866,"zeit":"'$T'-03T08:00:00+01"}' >/dev/null
r=$(m '{"person":"Tom","auto":"Polo","ereignis":"ende","km":10023,"lat":53.4567,"lon":9.9876,"zeit":"'$T'-03T08:30:00+01","tz":"Europe/Berlin"}')
eq "Start- und Zielposition gespeichert" "53.345900|9.986600|53.456700|9.987600" \
  "select start_lat, start_lon, end_lat, end_lon from fahrtenbuch.fahrten order by id desc limit 1"
eq "Polo-Fahrt mit Start: 23 km, Start und Ende in einer Zeile" "23.0|fertig|1" \
  "select km, status, (start_at is not null)::int from fahrtenbuch.fahrten order by id desc limit 1"
[[ $r == *"Diesen Monat: 23.0 km"* ]] && echo "ok   Rückmeldung nennt Monats-km" || { echo "FAIL Rückmeldung: $r"; fail=1; }

r=$(m '{"person":"Anna","auto":"Polo","ereignis":"ende","km":10000,"zeit":"'$T'-04T09:00:00+01"}')
[[ $r == *'"ok": false'* && $r == *"kleiner als der letzte (10023"* ]] && echo "ok   kleinerer km-Stand abgelehnt" \
  || { echo "FAIL kleinerer Stand: $r"; fail=1; }
eq "abgelehnter Stand nicht gespeichert" "2" "select count(*) from fahrtenbuch.fahrten"

r=$(m '{"person":"Anna","auto":"Polo","ereignis":"ende","zeit":"'$T'-04T09:00:00+01"}')
[[ $r == *'"ok": false'* ]] && echo "ok   Polo-Ende ohne km abgelehnt" || { echo "FAIL ohne km: $r"; fail=1; }

m '{"person":"Anna","auto":"Polo","ereignis":"ende","km":10100,"zeit":"'$T'-04T09:00:00+01"}' >/dev/null
eq "Polo-Ende ohne Start: km ab letztem Stand" "77.0|fertig" "select km, status from fahrtenbuch.fahrten order by id desc limit 1"

# Tom fährt los, meldet kein Ende; danach Anna: km gemischt -> beide pruefen
m '{"person":"Tom","auto":"Polo","ereignis":"start","zeit":"'$T'-05T07:00:00+01"}' >/dev/null
m '{"person":"Anna","auto":"Polo","ereignis":"ende","km":10200,"zeit":"'$T'-05T18:00:00+01"}' >/dev/null
eq "Lücke: Annas Fahrt pruefen mit Hinweis auf Tom" "100.0|pruefen|1" \
  "select km, status, (hinweis like '%Tom ohne Kilometerstand%')::int from fahrtenbuch.fahrten order by id desc limit 1"
eq "Lücke: Toms offener Start pruefen" "pruefen|kein Ende gemeldet" \
  "select status, hinweis from fahrtenbuch.fahrten where person='Tom' and start_at::date = '$T-05'"

r=$(m '{"person":"Tom","auto":"Polo","ereignis":"ende","km":11500,"zeit":"'$T'-06T18:00:00+01","max_km":800}')
eq "Ausreißer > max_km pruefen" "1300.0|pruefen" "select km, status from fahrtenbuch.fahrten order by id desc limit 1"
q "update fahrtenbuch.fahrten set status = 'storniert' where km = 1300"   # wie Papa einen Tippfehler storniert
m '{"person":"Tom","auto":"Polo","ereignis":"ende","km":10210,"zeit":"'$T'-06T19:00:00+01"}' >/dev/null
eq "stornierter Stand zählt nicht als letzter Stand" "10.0" "select km from fahrtenbuch.fahrten order by id desc limit 1"

# Mini: Start/Ende per Bluetooth, km später aus Home Assistant
m '{"person":"Anna","auto":"Mini","ereignis":"start","modus":"automatisch","zeit":"'$T'-10T08:00:00+01"}' >/dev/null
r=$(m '{"person":"Anna","auto":"Mini","ereignis":"ende","modus":"automatisch","zeit":"'$T'-10T08:40:00+01"}')
id=$(q "select id from fahrtenbuch.fahrten where auto='Mini' order by id desc limit 1")
eq "Mini-Ende wartet auf km" "warte_km" "select status from fahrtenbuch.fahrten where id=$id"
q "select fahrtenbuch.km_setzen($id, null, null)" >/dev/null
eq "ohne HA-Werte weiter warten … (Ende liegt in der Vergangenheit > 24 h -> pruefen)" "pruefen" \
  "select status from fahrtenbuch.fahrten where id=$id"
q "update fahrtenbuch.fahrten set status='warte_km', hinweis=null where id=$id" >/dev/null
q "select fahrtenbuch.km_setzen($id, 5000, 5030.4)" >/dev/null
eq "Mini-km aus HA gesetzt" "30.4|fertig" "select km, status from fahrtenbuch.fahrten where id=$id"
n=$(q "select count(*) from fahrtenbuch.fahrten")
r=$(m '{"person":"Tom","auto":"Mini","ereignis":"ende","modus":"automatisch","zeit":"'$T'-11T08:40:00+01"}')
[[ $r == *"nichts gespeichert"* ]] && echo "ok   Mini-Ende ohne Start (mitgefahren) meldet nichts gespeichert" || { echo "FAIL Mini ohne Start: $r"; fail=1; }
eq "Mini-Ende ohne Start speichert nichts" "$n" "select count(*) from fahrtenbuch.fahrten"
m '{"person":"Tom","auto":"Mini","ereignis":"start","modus":"automatisch","zeit":"'$T'-12T08:00:00+01"}' >/dev/null
q "select fahrtenbuch.km_setzen(id, 5100, 5090) from fahrtenbuch.fahrten where status='offen' and auto='Mini'" >/dev/null
eq "km_setzen ignoriert Fahrten, die nicht warten" "offen" "select status from fahrtenbuch.fahrten where auto='Mini' and person='Tom' and start_at is not null"
m '{"person":"Tom","auto":"Mini","ereignis":"ende","modus":"automatisch","zeit":"'$T'-12T08:30:00+01"}' >/dev/null
q "select fahrtenbuch.km_setzen(id, 5100, 5090) from fahrtenbuch.fahrten where status='warte_km'" >/dev/null
eq "Mini-km rückwärts: 0 km, pruefen" "0.0|pruefen|km-Stand rückwärts" \
  "select km, status, hinweis from fahrtenbuch.fahrten where auto='Mini' and person='Tom' and start_at is not null"

# Kosten
k() { q "select fahrtenbuch.kosten_melden('$1'::jsonb)"; }
r=$(k '{"person":"Anna","auto":"Polo","art":"Tanken","betrag":"60","liter":"35.5","zeit":"'$T'-08T12:00:00+01"}')
[[ $r == *"Tanken Polo: 60,00 €"* ]] && echo "ok   Kosten-Rückmeldung" || { echo "FAIL Kosten: $r"; fail=1; }
k '{"person":"Christian","auto":"Polo","art":"Reparatur","betrag":"140.70","zeit":"'$T'-15T12:00:00+01"}' >/dev/null
k '{"person":"Christian","auto":"Polo","art":"Versicherung","betrag":"600","zeit":"'$T'-01T00:30:00+01"}' >/dev/null
k '{"person":"Tom","auto":"Mini","art":"Laden","betrag":"10","zeit":"'$T'-20T12:00:00+01"}' >/dev/null
k '{"person":"Tom","auto":"Polo","art":"Tanken","betrag":"50","zeit":"2026-12-01T00:30:00+01"}' >/dev/null   # nächster Monat
r=$(k '{"person":"Tom","auto":"Polo","art":"Tanken"}')
[[ $r == *'"ok": false'* ]] && echo "ok   Kosten ohne Betrag abgelehnt" || { echo "FAIL Kosten ohne Betrag: $r"; fail=1; }

# Bericht: Polo-km 0+23+77+100+10 = 210, Umlage 60 + 140,70 = 200,70 -> Satz 0,9557 €/km
B="select fahrtenbuch.bericht('{\"monat\":\"$T-01\",\"papa\":\"Christian\",\"mindest_km\":100}'::jsonb)"
eq "Satz aus Polo-Umlage / Polo-km" "0.9557|berechnet|200.70|210.0" \
  "select r->>'satz', r->>'satz_quelle', r->>'satz_kosten', r->>'satz_km' from ($B r) x(r)"
eq "Anna: 177 Polo-km + 30,4 Mini-km, Anteil, bezahlt 60, Saldo" "177.0|30.4|198.21|60.00|-138.21" \
  "select p->>'km_umlage', p->>'km_andere', p->>'anteil', p->>'bezahlt_umlage', p->>'saldo'
     from ($B r) x(r), jsonb_array_elements(r->'personen') p where p->>'person' = 'Anna'"
eq "Tom: 33 Polo-km, Mini-Laden 10 € gutgeschrieben (Dezember-Tanken nicht)" "33.0|0.0|31.54|0|10.00|-21.54" \
  "select p->>'km_umlage', p->>'km_andere', p->>'anteil', p->>'bezahlt_umlage', p->>'bezahlt_papa_kosten', p->>'saldo'
     from ($B r) x(r), jsonb_array_elements(r->'personen') p where p->>'person' = 'Tom'"
eq "Papa nicht in der Personenliste, bekommt Mini-Anteil" "2|29.05|30.4" \
  "select jsonb_array_length(r->'personen'), r->>'papa_anteil_andere', r->>'km_andere_kinder' from ($B r) x(r)"
eq "Versicherung als Fixkosten markiert" "true|false" \
  "select k->>'fix', k->>'umlage' from ($B r) x(r), jsonb_array_elements(r->'kosten_monat') k where k->>'art'='Versicherung'"
eq "Zu prüfen: 3 Fahrten (Lücke Anna + Tom, Mini rückwärts)" "3" \
  "select jsonb_array_length(r->'pruefen') from ($B r) x(r)"
eq "Ersatzsatz unter mindest_km" "0.15|ersatz" \
  "select r->>'satz', r->>'satz_quelle' from (select fahrtenbuch.bericht('{\"monat\":\"$T-01\",\"mindest_km\":1000}'::jsonb)) x(r)"
eq "Monat ohne Daten: leere Listen" "[]|0" \
  "select r->>'personen', r->>'papa_anteil_andere' from (select fahrtenbuch.bericht('{\"monat\":\"2025-01-01\"}'::jsonb)) x(r)"

q "$B" > "${TMPDIR:-/tmp}/fahrtenbuch-bericht.json"   # Novemberbericht vor den Oktober-Daten sichern

# Familienfahrten (Oktober, eigener Monat): zwei iPhones im Auto, km halb/halb im Bericht
O=2026-10
m '{"person":"Tom","auto":"Polo","ereignis":"ende","km":9000,"zeit":"'$O'-01T10:00:00+02"}' >/dev/null
m '{"person":"Tom","auto":"Polo","ereignis":"start","zeit":"'$O'-02T10:00:00+02"}' >/dev/null
m '{"person":"Cara","auto":"Polo","ereignis":"start","zeit":"'$O'-02T10:01:00+02"}' >/dev/null
m '{"person":"Familie","auto":"Polo","ereignis":"ende","km":9050,"zeit":"'$O'-02T11:00:00+02"}' >/dev/null
eq "Familie-Ende übernimmt den ersten Start (Tom), 50 km" "Familie|50.0|fertig|2026-10-02 08:00:00+00" \
  "select person, km, status, start_at from fahrtenbuch.fahrten where end_at::date = '$O-02'"
eq "Caras Start war Mitfahrt -> storniert" "storniert|mitgefahren" \
  "select status, hinweis from fahrtenbuch.fahrten where person='Cara' and start_at::date = '$O-02'"
n=$(q "select count(*) from fahrtenbuch.fahrten")
r=$(m '{"person":"Familie","auto":"Polo","ereignis":"ende","km":9050,"zeit":"'$O'-02T11:01:00+02"}')
[[ $r == *"schon gespeichert"* ]] && echo "ok   zweites Familie-Ende: schon gespeichert" || { echo "FAIL zweites Ende: $r"; fail=1; }
eq "zweites Familie-Ende speichert nichts" "$n" "select count(*) from fahrtenbuch.fahrten"

m '{"person":"Familie","auto":"Mini","ereignis":"start","modus":"automatisch","zeit":"'$O'-03T08:00:00+02"}' >/dev/null
r=$(m '{"person":"Familie","auto":"Mini","ereignis":"start","modus":"automatisch","zeit":"'$O'-03T08:01:00+02"}')
[[ $r == *"läuft schon"* ]] && echo "ok   zweiter Familie-Start: läuft schon" || { echo "FAIL zweiter Start: $r"; fail=1; }
m '{"person":"Tom","auto":"Mini","ereignis":"ende","modus":"automatisch","zeit":"'$O'-03T09:00:00+02"}' >/dev/null
eq "Mini-Ende (Tom) beendet die offene Familienfahrt" "Familie|warte_km" \
  "select person, status from fahrtenbuch.fahrten where auto='Mini' and start_at::date = '$O-03'"
r=$(m '{"person":"Cara","auto":"Mini","ereignis":"ende","modus":"automatisch","zeit":"'$O'-03T09:01:00+02"}')
[[ $r == *"Familienfahrt im Mini ist schon gespeichert"* ]] && echo "ok   zweites Mini-Ende: schon gespeichert" || { echo "FAIL: $r"; fail=1; }
q "select fahrtenbuch.km_setzen(id, 6000, 6040) from fahrtenbuch.fahrten where status='warte_km'" >/dev/null

# normale Fahrt mit Mitfahrerin: beide iPhones melden den Start, nur Tom das Ende
m '{"person":"Tom","auto":"Polo","ereignis":"start","zeit":"'$O'-04T08:00:00+02"}' >/dev/null
m '{"person":"Cara","auto":"Polo","ereignis":"start","zeit":"'$O'-04T08:00:30+02"}' >/dev/null
m '{"person":"Tom","auto":"Polo","ereignis":"ende","km":9080,"zeit":"'$O'-04T08:40:00+02"}' >/dev/null
eq "Tom fährt, Cara fährt mit: 30 km Tom, Caras Start storniert, nichts zu prüfen" "30.0|fertig|storniert" \
  "select (select km||'|'||status from fahrtenbuch.fahrten where person='Tom' and end_at::date='$O-04'),
          (select status from fahrtenbuch.fahrten where person='Cara' and start_at::date='$O-04')"
r=$(m '{"person":"Cara","auto":"Polo","ereignis":"ende","km":9080,"zeit":"'$O'-04T08:41:00+02"}')
[[ $r == *"schon gespeichert"* ]] && echo "ok   Mitfahrerin tippt denselben Stand: schon gespeichert" || { echo "FAIL: $r"; fail=1; }

BO="select fahrtenbuch.bericht('{\"monat\":\"$O-01\",\"kinder\":[\"Tom\",\"Cara\"]}'::jsonb)"
eq "Familien-km halb/halb: Tom 25+30 Polo, 20 Mini, 45 Familie" "55.0|20.0|45.0" \
  "select p->>'km_umlage', p->>'km_andere', p->>'km_familie' from ($BO r) x(r), jsonb_array_elements(r->'personen') p where p->>'person'='Tom'"
eq "Familien-km halb/halb: Cara 25 Polo, 20 Mini" "25.0|20.0|45.0" \
  "select p->>'km_umlage', p->>'km_andere', p->>'km_familie' from ($BO r) x(r), jsonb_array_elements(r->'personen') p where p->>'person'='Cara'"
eq "Familie selbst steht nicht als Person im Bericht, nichts zu prüfen" "2|0" \
  "select jsonb_array_length(r->'personen'), jsonb_array_length(r->'pruefen') from ($BO r) x(r)"

# Code-Nodes des Workflows mit dem echten Bericht von oben
node scripts/tests/fahrtenbuch-code.mjs "${TMPDIR:-/tmp}/fahrtenbuch-bericht.json" || fail=1

# Workflow-JSON muss zum Generator passen (schema.sql und code/*.js werden hineinkopiert)
gen=$(mktemp)
cp stacks/13-n8n/workflows/fahrtenbuch.json "$gen"
python3 stacks/13-n8n/fahrtenbuch/build-workflow.py >/dev/null
if ! cmp -s "$gen" stacks/13-n8n/workflows/fahrtenbuch.json; then
  echo "FAIL fahrtenbuch.json veraltet: python3 stacks/13-n8n/fahrtenbuch/build-workflow.py laufen lassen und mitcommitten"
  cp "$gen" stacks/13-n8n/workflows/fahrtenbuch.json; fail=1
else echo "ok   fahrtenbuch.json passt zu build-workflow.py"; fi
rm -f "$gen"

exit $fail
