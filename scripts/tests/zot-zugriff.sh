#!/usr/bin/env bash
# accessControl aus stacks/22-harbor/config/zot.json gegen einen echten Zot im Container: Wer darf was lesen und pushen?
# Alle Passwörter entstehen hier und gelten nur für diesen Lauf.
set -euo pipefail
cd "$(dirname "$0")/../.."
stack=stacks/22-harbor
t=$(mktemp -d); c=
aufraeumen() { [ -z "$c" ] || docker rm -f "$c" >/dev/null; rm -rf "$t"; }
trap aufraeumen EXIT
fehler() { echo "FEHLER: $1" >&2; [ -z "$c" ] || docker logs "$c" 2>&1 | tail -5 >&2; exit 1; }

image=$(sed -n 's/^ *image: \(ghcr.io\/project-zot\/zot:[^ ]*\).*/\1/p' "$stack/compose.yaml")
[ -n "$image" ] || fehler "Zot-Image nicht gefunden"
# Ohne Keycloak und CVE-Datenbank, die gibt es hier nicht. accessControl bleibt, wie es ist.
python3 - "$stack/config/zot.json" "$t/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
del c["http"]["auth"]["openid"], c["extensions"]
json.dump(c, open(sys.argv[2], "w"))
PY
pw=$(openssl rand -hex 16)
for u in ci pull labor; do printf %s "$pw-$u" | htpasswd -niB "$u" | sed '/^$/d'; done > "$t/htpasswd"
chmod 644 "$t/config.json" "$t/htpasswd"

c=$(docker create -p 127.0.0.1::5000 "$image")
docker cp -q "$t/config.json" "$c:/etc/zot/config.json"
docker cp -q "$t/htpasswd" "$c:/etc/zot/htpasswd"
docker start "$c" >/dev/null
url=http://$(docker port "$c" 5000/tcp | head -1)
for _ in $(seq 50); do [ "$(curl -s -o /dev/null -w '%{http_code}' "$url/v2/")" = 401 ] && break; sleep 0.2; done

# status <benutzer oder -> <weitere curl-Argumente>
status() {
  local u=$1; shift
  if [ "$u" = - ]; then curl -s -o /dev/null -w '%{http_code}' "$@"
  else printf 'user = "%s:%s"\n' "$u" "$pw-$u" | curl -s -K - -o /dev/null -w '%{http_code}' "$@"; fi
}
erwarte() { [ "$2" = "$3" ] || fehler "$1: $2 statt $3"; }

leer=sha256:44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a   # {}
printf '{}' > "$t/leer"
printf '{"schemaVersion":2,"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{"mediaType":"application/vnd.oci.empty.v1+json","digest":"%s","size":2},"layers":[{"mediaType":"application/vnd.oci.empty.v1+json","digest":"%s","size":2}]}' "$leer" "$leer" > "$t/manifest"
push() {   # push <benutzer> <repo>: legt ein leeres Image an, gibt den letzten Status aus
  local s
  s=$(status "$1" -X POST -H 'Content-Type: application/octet-stream' --data-binary "@$t/leer" "$url/v2/$2/blobs/uploads/?digest=$leer")
  [ "$s" = 201 ] || { echo "$s"; return; }
  status "$1" -X PUT -H 'Content-Type: application/vnd.oci.image.manifest.v1+json' --data-binary "@$t/manifest" "$url/v2/$2/manifests/t"
}
lies() { status "$1" -H 'Accept: application/vnd.oci.image.manifest.v1+json' "$url/v2/$2/manifests/t"; }

for r in netzdemo-grid netzdemo-grid-solver labor-konsole labor-operator; do
  erwarte "ci pusht $r" "$(push ci "library/$r")" 201
  erwarte "pull liest $r" "$(lies pull "library/$r")" 200
done
for r in netzdemo-grid netzdemo-grid-solver; do
  erwarte "labor liest $r" "$(lies labor "library/$r")" 200
  erwarte "labor pusht $r" "$(push labor "library/$r")" 403
done
erwarte "labor liest labor-konsole" "$(lies labor library/labor-konsole)" 403
erwarte "labor pusht labor-konsole" "$(push labor library/labor-konsole)" 403
erwarte "ohne Anmeldung labor-konsole" "$(lies - library/labor-konsole)" 401
erwarte "ohne Anmeldung netzdemo-grid-solver" "$(lies - library/netzdemo-grid-solver)" 401
erwarte "ohne Anmeldung labor-operator" "$(lies - library/labor-operator)" 200
erwarte "ohne Anmeldung netzdemo-grid" "$(lies - library/netzdemo-grid)" 200
echo ok
