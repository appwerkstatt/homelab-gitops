#!/bin/sh
# Läuft im Container bao-agent (busybox) nach jedem Rendern: verteilen.sh <werte> <wurzel>
# schreibt jede Zeile "<gruppe> <name> <base64>" nach <wurzel>/<gruppe>/<name>.
# Schreibt nur bei Änderung und immer erst vollständig daneben, dann umbenennen: ein Dienst sieht den alten oder den
# neuen Wert, nie einen halben. Leere Werte und ungültige Namen werden übersprungen. Gibt nur Namen aus, nie Werte.
set -u
werte=$1
root=$2
# Zwischendatei im selben Dataset (Umbenennen ist atomar), aber außerhalb der Ordner, die Container sehen. Je Lauf eine eigene.
tmp=$root/_agent/neu.$$
umask 022
rc=0
mkdir -p "$root/_agent" && chmod 0700 "$root/_agent"
rm -f "$root"/_agent/neu.*   # sicher, weil der Agent die Aufrufe beider Templates nacheinander ausführt
while read -r group name value; do
  case "$group" in ""|"#") continue ;; esac
  # Die Endung .yml ist erlaubt: Traefik lädt aus seinem Ordner nur Dateien mit Endung.
  case "$group${name%.yml}" in *[!a-z0-9-]*) echo "verteilen: ungültiger Name übersprungen" >&2; rc=1; continue ;; esac
  case "$group" in -*) continue ;; esac
  [ -n "${name%.yml}" ] && [ -n "$value" ] || { echo "verteilen: $group/$name ist leer, alte Datei bleibt" >&2; rc=1; continue; }
  # z. B. ein Schlüssel mit Leerzeichen; base64 von busybox überliest fremde Zeichen
  case "$value" in *[!A-Za-z0-9+/=]*) echo "verteilen: $group/$name ist ungültig, alte Datei bleibt" >&2; rc=1; continue ;; esac
  dir=$root/$group
  if mkdir -p "$dir" && rm -f "$tmp" && printf '%s' "$value" | base64 -d >"$tmp" && [ -s "$tmp" ] && chmod 0444 "$tmp"; then
    cmp -s "$tmp" "$dir/$name" && continue
    mv -f "$tmp" "$dir/$name" && echo "verteilen: $group/$name geschrieben" && continue
  fi
  echo "verteilen: $group/$name nicht geschrieben, alte Datei bleibt" >&2
  rc=1
done <"$werte"
rm -f "$tmp" "$werte"
[ $rc = 0 ] || echo "verteilen: nicht alles geschrieben" >&2
exit 0   # ein Fehler darf den Agent nicht beenden; bao-sync zählt abweichende Dateien (Alert BaoAgentFilesStale)
