#!/usr/bin/env bash
# Legt die drei Secrets, die OpenBao selbst zum Start braucht, aus 1Password aufs NAS: /mnt/fast/secrets/_openbao/.
#   scripts/secrets-openbao.sh                                 # auf dem Mac, mit op und SSH als root; mehrfach startbar
#   scripts/secrets-openbao.sh --ersetzen backup-secret-id     # Rotation, auch: oidc-client-secret. Nie den Unseal-Schlüssel.
#   scripts/secrets-openbao.sh --ohne-vergleich                # nur wenn OpenBao nicht läuft, aber schon Daten hat
# Sie können nicht aus OpenBao kommen. Läuft OpenBao schon, müssen die Werte mit den heutigen übereinstimmen, sonst bricht das
# Skript ab, bevor es etwas schreibt: ein falscher Unseal-Schlüssel macht OpenBao unlesbar. Ausgabe: nur Namen.
set -euo pipefail
nas="${NAS_SSH:-root@192.168.80.50}"
dir=/mnt/fast/secrets/_openbao
namen="unseal-key oidc-client-secret backup-secret-id"
die() { echo "Fehler: $*" >&2; exit 1; }
nas() { ssh -n "$nas" "$1"; }
hash() { printf %s "$1" | openssl dgst -sha256 | sed 's/.* //'; }
lesen() {   # lesen <Name>: setzt wert, ohne Zeilenumbruch am Ende
  wert=$(op read -n "op://AppsFab/homelab-openbao/$1")
  [ -n "$wert" ] || die "$1 ist in 1Password leer"
}
# 0 = da, 1 = fehlt; alles andere (ssh: 255) ist ein Abbruch und nie "fehlt".
da() {
  local rc=0
  nas "test -e $dir/$1" || rc=$?
  [ $rc -le 1 ] || die "ssh zu $nas abgebrochen, bitte neu starten"
  return $rc
}

ersetzen=""; ohne_vergleich=""; summen=""
case "${1:-}" in
  "") ;;
  --ersetzen) ersetzen=${2:-}; case "$ersetzen" in oidc-client-secret|backup-secret-id) ;; *) die "--ersetzen geht nur mit oidc-client-secret oder backup-secret-id" ;; esac
    namen=$ersetzen ;;
  --ohne-vergleich) ohne_vergleich=1 ;;
  *) die "unbekannte Option: $1" ;;
esac

nas 'mountpoint -q /mnt/fast/secrets' || die "/mnt/fast/secrets ist kein eigenes Dataset (docs/dienste/openbao.md)"
# status=running: ein Container in der Neustartschleife (restarting) zählt nicht als laufend.
lief=$(nas 'docker ps -q --filter name=^openbao-openbao-1$ --filter status=running') || die "docker auf dem NAS antwortet nicht"
daten=$(nas 'if [ -e /mnt/fast/appdata/openbao/vault.db ]; then echo ja; else echo nein; fi') || die "ssh zu $nas abgebrochen, bitte neu starten"

for n in $namen; do   # erst alles prüfen
  lesen "$n"
  if [ "$n" = unseal-key ]; then
    case "$wert" in *[!0-9a-f]*) die "unseal-key ist keine Hex-Zahl" ;; esac
    [ ${#wert} -eq 64 ] || die "unseal-key hat nicht 64 Zeichen"
  fi
  soll=$(hash "$wert"); wert=""; summen="$summen $n=$soll"
  [ "$n" != "$ersetzen" ] || continue
  if [ -n "$lief" ]; then
    ist=$(nas "docker exec openbao-openbao-1 sha256sum /run/secrets/$n") || die "$n im laufenden Container nicht lesbar"
    [ "${ist%% *}" = "$soll" ] || die "$n: 1Password und das laufende OpenBao sind verschieden. Nichts geschrieben."
    echo "$n: gleich wie im laufenden OpenBao"
  fi
  if da "$n"; then
    ist=$(nas "sha256sum $dir/$n") || die "$dir/$n nicht lesbar"
    [ "${ist%% *}" = "$soll" ] || die "$dir/$n hat einen anderen Wert. Nichts geschrieben."
  elif [ "$n" = unseal-key ] && [ -z "$lief" ] && [ "$daten" = ja ] && [ -z "$ohne_vergleich" ]; then
    die "OpenBao hat Daten, läuft aber nicht: der Unseal-Schlüssel lässt sich nicht vergleichen. Nichts geschrieben. OpenBao mit dem alten Stand starten, sonst --ohne-vergleich (mit falschem Schlüssel bleibt es sealed)."
  fi
done

# 100:1000 ist der Benutzer openbao im Image. bao-agent und bao-sync sehen den Ordner nicht (tmpfs darüber, compose.yaml).
nas "mkdir -p $dir && chown 100:1000 $dir && chmod 0500 $dir"
for n in $namen; do
  if [ "$n" != "$ersetzen" ] && da "$n"; then echo "$n: schon da"; continue; fi
  lesen "$n"; soll=$(hash "$wert")
  case "$summen " in *" $n=$soll "*) ;; *) die "$n hat sich in 1Password gerade geändert, bitte neu starten" ;; esac
  # Erst wenn der Hash der Zwischendatei stimmt, umbenennen: bricht ssh ab, bleibt nie ein halber Wert liegen.
  printf %s "$wert" | ssh "$nas" "set -e; umask 077; t=$dir/.$n; rm -f \$t; cat > \$t
    if [ \"\$(sha256sum < \$t | cut -d' ' -f1)\" != $soll ]; then rm -f \$t; exit 3; fi
    chown 100:1000 \$t; chmod 0400 \$t; mv -f \$t $dir/$n" || die "$n nicht geschrieben, bitte neu starten"
  wert=""
  echo "$n: geschrieben"
done
echo "Fertig."
