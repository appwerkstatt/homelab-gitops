#!/usr/bin/env bash
# secrets-von-hand.sh mit nachgestelltem op und ssh: Werte, Verweise, Modus, vorhandene Dateien, unbekannte Gruppe.
set -euo pipefail
cd "$(dirname "$0")/../.."
t=$(mktemp -d); mkdir "$t/bin" "$t/nas"
printf '#!/bin/sh\nprintf "w:%%s" "$3"\n' > "$t/bin/op"
cat > "$t/bin/ssh" <<EOF
#!/bin/sh
[ "\$1" != -n ] || shift
exec sh -c "\$(printf %s "\$2" | sed 's#/mnt/fast/secrets#$t/nas#g')"
EOF
printf '#!/bin/sh\n[ -e "%s/dataset" ]\n' "$t" > "$t/bin/mountpoint"
printf '#!/bin/sh\n' > "$t/bin/chown"
chmod +x "$t"/bin/*
export PATH="$t/bin:$PATH"
fehler() { echo "FEHLER: $1" >&2; exit 1; }

! scripts/secrets-von-hand.sh keycloak 2> /dev/null || fehler "ohne eigenes Dataset"
[ -z "$(ls "$t/nas")" ] || fehler "ohne Dataset geschrieben"
touch "$t/dataset"
aus=$(scripts/secrets-von-hand.sh keycloak keycloak-db keycloak-config labor-boot)
[ "$(cat "$t/nas/keycloak/db-password")" = "w:op://AppsFab/homelab-keycloak/db-password" ] || fehler "Wert"
cmp -s "$t/nas/keycloak/db-password" "$t/nas/keycloak-db/db-password" || fehler "same"
[ "$(cat "$t/nas/keycloak-config/labor-konsole-client-secret")" = "w:op://AppsFab/homelab-labor-konsole/oidc-client-secret" ] || fehler "same in andere Gruppe"
[ -n "$(find "$t/nas/keycloak/db-password" -perm 0444)" ] || fehler "Modus"
[ ! -e "$t/nas/labor-boot/internal-token" ] || fehler "generate darf nicht geschrieben werden"
case "$aus" in *w:op*) fehler "Wert in der Ausgabe" ;; esac
soll=$(awk '/^  keycloak-config:/{f=1;next} /^  [a-z]/{f=0} f&&/^    [a-z]/' stacks/24-openbao/config/secrets.yaml | wc -l)
[ "$(ls "$t/nas/keycloak-config" | wc -l)" -eq "$soll" ] || fehler "Anzahl keycloak-config"

chmod 644 "$t/nas/keycloak/db-password"; printf alt > "$t/nas/keycloak/db-password"
scripts/secrets-von-hand.sh keycloak > /dev/null
[ "$(cat "$t/nas/keycloak/db-password")" = alt ] || fehler "vorhandene Datei überschrieben"
! scripts/secrets-von-hand.sh gibtsnicht 2> /dev/null || fehler "unbekannte Gruppe"
echo ok
