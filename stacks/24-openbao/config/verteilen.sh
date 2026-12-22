#!/bin/sh
# Läuft im Container bao-agent (busybox) nach jedem Rendern: verteilt <wurzel>/_agent/werte auf <wurzel>/<gruppe>/<name>.
# Schreibt nur bei Änderung und immer erst vollständig daneben, dann umbenennen: ein Dienst sieht den alten oder den
# neuen Wert, nie einen halben. Leere Werte und ungültige Namen werden übersprungen. Gibt nur Namen aus, nie Werte.
set -u
root=$1
umask 022
rc=0
while read -r group name value; do
  [ -n "$group" ] || continue
  case "$group$name" in *[!a-z0-9-]*) echo "verteilen: ungültiger Name übersprungen" >&2; rc=1; continue ;; esac
  case "$group" in -*) continue ;; esac
  [ -n "$name" ] && [ -n "$value" ] || { echo "verteilen: $group/$name ist leer, alte Datei bleibt" >&2; rc=1; continue; }
  dir=$root/$group
  tmp=$root/_agent/neu
  # tmp liegt im selben Dataset (Umbenennen ist atomar), aber außerhalb der Ordner, die Container sehen.
  if mkdir -p "$dir" && rm -f "$tmp" && printf '%s' "$value" | base64 -d >"$tmp" && [ -s "$tmp" ] && chmod 0444 "$tmp"; then
    cmp -s "$tmp" "$dir/$name" && continue
    mv -f "$tmp" "$dir/$name" && echo "verteilen: $group/$name geschrieben" && continue
  fi
  echo "verteilen: $group/$name nicht geschrieben, alte Datei bleibt" >&2
  rc=1
done <"$root/_agent/werte"
rm -f "$root/_agent/neu" "$root/_agent/werte"
[ $rc = 0 ] || echo "verteilen: nicht alles geschrieben" >&2
exit 0   # ein Fehler darf den Agent nicht beenden; bao-sync zählt abweichende Dateien (Alert BaoAgentFilesStale)
