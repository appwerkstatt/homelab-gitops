#!/usr/bin/env bash
# secrets-openbao.sh mit nachgestelltem op, ssh und docker: schreibt nur, wenn alles zum laufenden OpenBao passt.
set -euo pipefail
cd "$(dirname "$0")/../.."
t=$(mktemp -d); mkdir "$t/bin" "$t/nas" "$t/lauf"
fehler() { echo "FEHLER: $1" >&2; exit 1; }
schluessel=$(printf '0123456789abcdef%.0s' 1 2 3 4)
cat > "$t/bin/op" <<EOF
#!/bin/sh
case "\$3" in */unseal-key) printf %s "\$(cat $t/schluessel)" ;; *) printf 'w:%s' "\${3##*/}" ;; esac
EOF
# Auf dem NAS schreibt root; der Test läuft auch ohne root, dafür braucht der Ordner Schreibrecht.
cat > "$t/bin/ssh" <<EOF
#!/bin/sh
[ "\$1" != -n ] || shift
if [ -e "$t/abbruch" ]; then case "\$2" in *"cat >"*) head -c 20 | sh -c "\$(printf %s "\$2" | sed 's#/mnt/fast/secrets#$t/nas#g')"; exit 255 ;; "test -e"*) [ ! -e "$t/abbruch-test" ] || exit 255 ;; esac; fi
exec sh -c "\$(printf %s "\$2" | sed 's#/mnt/fast/secrets#$t/nas#g; s#/mnt/fast/appdata#$t/appdata#g; s#chmod 0500#chmod 0700#')"
EOF
cat > "$t/bin/docker" <<EOF
#!/bin/sh
[ -e "$t/laeuft" ] || exit 0
case "\$1" in ps) echo id ;; exec) sha256sum "$t/lauf/\${4##*/}" ;; esac
EOF
printf '#!/bin/sh\n' > "$t/bin/chown"; printf '#!/bin/sh\n' > "$t/bin/mountpoint"
chmod +x "$t"/bin/*
export PATH="$t/bin:$PATH"
d=$t/nas/_openbao

printf %s "$schluessel" > "$t/schluessel"
touch "$t/laeuft"; printf %s "$schluessel" > "$t/lauf/unseal-key"; printf w:oidc-client-secret > "$t/lauf/oidc-client-secret"; printf anders > "$t/lauf/backup-secret-id"
! scripts/secrets-openbao.sh > "$t/aus" 2>&1 || fehler "Abweichung nicht bemerkt"
[ ! -e "$d" ] || fehler "trotz Abweichung geschrieben"
printf w:backup-secret-id > "$t/lauf/backup-secret-id"
touch "$t/abbruch"
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "Abbruch beim Schreiben nicht bemerkt"
[ -z "$(ls -A "$d")" ] || fehler "halber Schlüssel liegt da"
touch "$t/abbruch-test"
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "ssh-Fehler gilt als fehlende Datei"
rm "$t/abbruch" "$t/abbruch-test"
printf '%s\n' "$schluessel" > "$t/schluessel"; sed -i 's/printf %s "$(cat \(.*\))"/cat \1/' "$t/bin/op"   # 1Password-Feld mit Zeilenumbruch
scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || { cat "$t/aus"; fehler "Lauf"; }
[ "$(wc -c < "$d/unseal-key")" -eq 64 ] || fehler "Zeilenumbruch in der Datei"
[ "$(cat "$d/unseal-key")" = "$schluessel" ] && [ "$(cat "$d/backup-secret-id")" = w:backup-secret-id ] || fehler "Inhalt"
[ -n "$(find "$d/unseal-key" -perm 0400)" ] || fehler "Rechte"
scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "zweiter Lauf"

# Rotation: der laufende Container sieht noch den alten Wert
printf alt > "$t/lauf/backup-secret-id"; chmod 600 "$d/backup-secret-id"; printf alt > "$d/backup-secret-id"
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "Abweichung nach der Rotation nicht bemerkt"
scripts/secrets-openbao.sh --ersetzen backup-secret-id >> "$t/aus" 2>&1 || fehler "--ersetzen"
[ "$(cat "$d/backup-secret-id")" = w:backup-secret-id ] || fehler "nicht ersetzt"
! scripts/secrets-openbao.sh --ersetzen unseal-key >> "$t/aus" 2>&1 || fehler "Unseal-Schlüssel ersetzbar"

rm "$t/laeuft"   # Neuaufbau: kein Container, aber eine Datei mit anderem Wert
printf %s "$schluessel" | tr 0-9 1-90 > "$t/schluessel"
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "anderer Schlüssel in der Datei nicht bemerkt"
[ "$(cat "$d/unseal-key")" = "$schluessel" ] || fehler "Schlüssel überschrieben"
printf kurz > "$t/schluessel"
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "ungültiger Schlüssel angenommen"

# OpenBao mit Daten, aber ohne laufenden Container und ohne Datei: nicht vergleichbar
printf %s "$schluessel" > "$t/schluessel"; rm -rf "$d"; mkdir -p "$t/appdata/openbao"; touch "$t/appdata/openbao/vault.db"
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "ungeprüfter Schlüssel zu vorhandenen Daten geschrieben"
[ ! -e "$d" ] || fehler "trotz fehlendem Vergleich geschrieben"
scripts/secrets-openbao.sh --ohne-vergleich >> "$t/aus" 2>&1 || fehler "--ohne-vergleich"
# Feld ändert sich zwischen Prüfen und Schreiben
rm -rf "$d" "$t/appdata"
cat > "$t/bin/op" <<EOF
#!/bin/sh
echo x >> $t/zaehler
case "\$3" in */unseal-key) if [ \$(wc -l < $t/zaehler) -gt 3 ]; then printf %s $schluessel | tr 0-9 1-90; else cat $t/schluessel; fi ;; *) printf 'w:%s' "\${3##*/}" ;; esac
EOF
! scripts/secrets-openbao.sh >> "$t/aus" 2>&1 || fehler "Änderung zwischendurch nicht bemerkt"
[ ! -e "$d/unseal-key" ] || fehler "ungeprüften zweiten Wert geschrieben"
! grep -qE "w:|$schluessel" "$t/aus" || fehler "Wert in der Ausgabe"
echo ok
