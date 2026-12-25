#!/usr/bin/env bash
# nas-smart.py liest smartctl-JSON richtig: Fehlerzähler, Selbsttests (neuester zählt, abgebrochene nicht),
# unlesbare Platte, Probealarm. Stubs statt echter Platten.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d)
trap 'rm -rf -- "${tmp:?}"' EXIT
mkdir "$tmp/bin" "$tmp/out"
cat > "$tmp/bin/lsblk" <<'STUB'
#!/bin/sh
echo '{"blockdevices":[{"name":"sda","type":"disk"},{"name":"sdb","type":"disk"},{"name":"sdz","type":"disk"},{"name":"nvme0n1","type":"disk"},{"name":"nvme1n1","type":"disk"},{"name":"zd0","type":"disk"}]}'
STUB
cat > "$tmp/bin/zpool" <<'STUB'
#!/bin/sh
printf '  pool: data\nconfig:\n\tNAME\n\tdata\n\t  mirror-0\n\t    /dev/sda1  ONLINE 0 0 0\n\t    /dev/sdb1  ONLINE 0 0 0\n  pool: boot-pool\n\t  /dev/nvme0n1p3  ONLINE 0 0 0\n'
STUB
cat > "$tmp/bin/smartctl" <<'STUB'
#!/bin/sh
for dev; do :; done
case "$1" in -t) echo "$2 $dev" >> "$STUB_LOG"; exit 0;; esac
ata='"ata_smart_data":{"capabilities":{"self_tests_supported":true}}'
case "$dev" in
  /dev/sda) echo '{"model_name":"Alt \"3TB\"","serial_number":"A1","smart_status":{"passed":true},"temperature":{"current":33},"power_on_time":{"hours":2000},'"$ata"',
    "ata_smart_attributes":{"table":[{"id":5,"raw":{"value":0}},{"id":197,"raw":{"value":8}},{"id":199,"raw":{"value":2}},{"id":9,"raw":{"value":2000}}]},
    "ata_smart_self_test_log":{"extended":{"table":[
      {"type":{"value":1},"status":{"value":249,"passed":true},"lifetime_hours":2000},
      {"type":{"value":1},"status":{"value":25},"lifetime_hours":1990},
      {"type":{"value":2},"status":{"value":121,"passed":false},"lifetime_hours":1900},
      {"type":{"value":1},"status":{"value":0,"passed":true},"lifetime_hours":1800}]}}}'; exit 64;;
  /dev/sdb) echo '{"model_name":"Neu","serial_number":"B1","smart_status":{"passed":false},"power_on_time":{"hours":500},'"$ata"',
    "ata_smart_self_test_log":{"extended":{"table":[{"type":{"value":2},"status":{"value":0,"passed":true},"lifetime_hours":400},
      {"type":{"value":1},"status":{"value":121,"passed":false},"lifetime_hours":300}]}}}'; exit 8;;
  /dev/nvme0n1) echo '{"model_name":"NV","serial_number":"N1","smart_status":{"passed":true},"power_on_time":{"hours":8000},
    "nvme_smart_health_information_log":{"critical_warning":4,"percentage_used":83,"media_errors":1}}';;
  /dev/nvme1n1) echo '{"model_name":"NV","serial_number":"N2","smart_status":{"passed":true},"power_on_time":{"hours":9000},
    "nvme_smart_health_information_log":{"critical_warning":0,"percentage_used":3,"media_errors":0},
    "nvme_self_test_log":{"table":[null,{"self_test_code":{"value":1},"self_test_result":{"value":0},"power_on_hours":8990}]}}';;
  *) echo '{"smartctl":{"exit_status":2}}'; exit 2;;
esac
STUB
chmod +x "$tmp"/bin/*
run() { PATH="$tmp/bin:$PATH" TEXTFILE_DIR="$tmp/out" STUB_LOG="$tmp/log" python3 -I docs/nas-smart/nas-smart.py "$@"; }
fail=0
has() { grep -qF -- "$1" "$tmp/out/$2" || { echo "FAIL: fehlt in $2: $1"; fail=1; }; }

run metriken || { echo "FAIL: metriken rc=$?"; exit 1; }
A='disk="sda",modell="Alt \"3TB\"",seriennummer="A1",pool="data"'
B='disk="sdb",modell="Neu",seriennummer="B1",pool="data"'
N='disk="nvme0n1",modell="NV",seriennummer="N1",pool="boot-pool"'
has "homelab_smart_passed{$A} 1" smart.prom
has "homelab_smart_passed{$B} 0" smart.prom
has "homelab_smart_errors{$A,art=\"pending\"} 8" smart.prom
has "homelab_smart_errors{$A,art=\"reallocated\"} 0" smart.prom
has "homelab_smart_crc_errors{$A} 2" smart.prom
has "homelab_smart_selftest_failed{$A} 1" smart.prom                    # laufender und abgebrochener Test davor zählen nicht
has "homelab_smart_selftest_failed{$B} 0" smart.prom                    # alter Fehlschlag, neuester Test ok
has "homelab_smart_selftest_age_hours{$A,art=\"short\"} 200" smart.prom
has "homelab_smart_selftest_age_hours{$A,art=\"long\"} 2000" smart.prom # nie bestanden = Alter der Platte
has "homelab_smart_selftest_age_hours{$B,art=\"short\"} 100" smart.prom # langer Test deckt den kurzen ab
has "homelab_smart_errors{$N,art=\"media_errors\"} 1" smart.prom
has "homelab_smart_nvme_critical_warning{$N} 4" smart.prom
has "homelab_smart_nvme_used_ratio{$N} 0.83" smart.prom
has 'homelab_smart_selftest_age_hours{disk="nvme1n1",modell="NV",seriennummer="N2",pool="keiner",art="short"} 10' smart.prom
grep -q 'selftest.*nvme0n1' "$tmp/out/smart.prom" && { echo "FAIL: nvme0n1 kann keine Selbsttests"; fail=1; }
has 'homelab_smart_read_ok{disk="sdz",modell="?",seriennummer="?",pool="keiner"} 0' smart.prom
has "homelab_smart_last_run_timestamp_seconds " smart.prom
grep -q 'zd0' "$tmp/out/smart.prom" && { echo "FAIL: zvol zd0 ist keine Platte"; fail=1; }
[ "$(grep -c '^# TYPE homelab_smart_errors ' "$tmp/out/smart.prom")" = 1 ] || { echo "FAIL: TYPE-Zeile doppelt"; fail=1; }

run selbsttest >/dev/null
[ "$(wc -l < "$tmp/log")" = 3 ] || { echo "FAIL: Selbsttest nur auf sda, sdb und nvme1n1 erwartet:"; cat "$tmp/log"; fail=1; }

run testalarm; has 'disk="TESTPLATTE"' smart-test.prom
run testalarm aus; [ -e "$tmp/out/smart-test.prom" ] && { echo "FAIL: Probealarm bleibt stehen"; fail=1; }

[ "$fail" = 0 ] && echo "ok"
exit "$fail"
