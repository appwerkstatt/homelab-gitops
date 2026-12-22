#!/usr/bin/env bash
# Einmalig nach Gate E2b: löscht die gemeinsamen Zugänge der Labor-Cluster, die seit den Zugängen je Aufbau niemand mehr nutzt.
# Auf dem Mac starten, erst wenn der PR dazu ausgerollt ist und kein Aufbau läuft. Mehrfach startbar.
#   scripts/secrets-e2b-aufraeumen.sh             # zeigt nur, was noch da ist
#   scripts/secrets-e2b-aufraeumen.sh --loeschen  # löscht es
# Bleibt stehen: Bucket labor-cluster (Aufbau 38 läuft am 05.01.2027 ab) und das Token von 1Password.
# Kein Wert erscheint in der Ausgabe oder in einer Kommandozeile.
set -euo pipefail

BAO_ADDR=${BAO_ADDR:-https://bao.lab.appsfab.org}
NAS_SSH=${NAS_SSH:-root@192.168.80.50}
SECRETS_DIR=${SECRETS_DIR:-/mnt/fast/secrets}
GARAGE_CONTAINER=${GARAGE_CONTAINER:-garages3-garage-1}
S3_KEY=labor-cluster
FIELDS="labor-konsole/cluster-s3-access-key-id labor-konsole/cluster-s3-secret-access-key labor-konsole/obs-token
  labor-konsole/openbao-secret-id vmauth/labor-write-token"

die() { echo "Fehler: $*" >&2; exit 1; }
nas() { ssh -n "$NAS_SSH" "$1"; }
case "${1:-}" in "") delete="" ;; --loeschen) delete=1 ;; *) die "unbekannte Option: $1" ;; esac
for c in curl jq ssh; do command -v "$c" >/dev/null || die "$c fehlt"; done

printf 'OpenBao-Token (Eingabe bleibt unsichtbar): ' >&2
IFS= read -rs token || true
echo >&2
case "$token" in ""|*[!A-Za-z0-9._-]*) die "das ist kein OpenBao-Token" ;; esac
# bao <Methode> <Pfad> [JSON]: setzt $code und $answer. Token und JSON gehen per stdin an curl (-K -), nicht als Argument.
bao() {
  local args=(-sS --max-time 20 -w '\n%{http_code}' -X "$1" -K -)
  [ $# -lt 3 ] || args+=(-H 'Content-Type: application/json')
  answer=$({ printf 'header = "X-Vault-Token: %s"\n' "$token"
    [ $# -lt 3 ] || printf 'data = %s\n' "$(printf '%s' "$3" | jq -Rs .)"; } | curl "${args[@]}" "$BAO_ADDR/v1/$2") || die "OpenBao antwortet nicht"
  code=${answer##*$'\n'}; answer=${answer%$'\n'*}
}
bao GET auth/token/lookup-self; [ "$code" = 200 ] || die "OpenBao nimmt das Token nicht an"

# --- Läuft der neue Stand schon? Sonst schriebe die alte Fassung alles wieder hin, oder die Konsole startete nicht mehr. ---
nas true || die "keine SSH-Verbindung zu $NAS_SSH"
env=$(nas "docker inspect labor-konsole-konsole-1 --format '{{range .Config.Env}}{{println .}}{{end}}' | cut -d= -f1") || die "Konsole nicht gefunden"
[ -n "$env" ] || die "Konsole nicht prüfbar"
! grep -qE '^KONSOLE_(S3_|OBS_TOKEN|OPENBAO_SECRET_ID)' <<<"$env" || die "die Konsole nutzt die alten Zugänge noch, erst den PR ausrollen"
plan=$(nas "docker exec openbao-bao-sync-1 cat /config/secrets.yaml 2>/dev/null || cat \$(docker inspect openbao-bao-agent-1 --format '{{range .Mounts}}{{if eq .Destination \"/config\"}}{{.Source}}{{end}}{{end}}')/secrets.yaml") || die "secrets.yaml auf dem NAS nicht lesbar"
grep -q '^nas:' <<<"$plan" || die "secrets.yaml auf dem NAS nicht lesbar"
! grep -qE '^ *(cluster-s3-|obs-token|openbao-secret-id|labor-write-token)' <<<"$plan" || die "secrets.yaml auf dem NAS ist noch der alte Stand"

left=0
melde() { echo "  $1"; left=$((left + 1)); }

echo "OpenBao: Rolle und Policy"
for p in auth/approle/role/labor-cluster sys/policies/acl/labor-lesen; do
  bao GET "$p"
  case "$code" in
    404) ;;
    200) if [ -n "$delete" ]; then bao DELETE "$p"; [ "$code" = 204 ] || die "$p nicht gelöscht (HTTP $code)"; echo "  gelöscht: $p"; else melde "$p"; fi ;;
    *) die "$p: HTTP $code" ;;
  esac
done

echo "OpenBao: Werte unter nas/"
for g in labor-konsole vmauth; do
  names=$(tr ' ' '\n' <<<"$FIELDS" | sed -n "s#^$g/##p" | jq -Rn '[inputs]')
  bao GET "nas/data/$g"; [ "$code" = 200 ] || die "nas/$g: HTTP $code"
  # printf statt <<<: bash 3.2 legt Here-Strings als Datei in $TMPDIR ab.
  found=$(printf '%s' "$answer" | jq -r --argjson n "$names" '.data.data | keys[] | select(IN($n[]))')
  [ -n "$found" ] || continue
  if [ -z "$delete" ]; then for f in $found; do melde "nas/$g/$f"; done; continue; fi
  # cas: Hat bao-sync inzwischen geschrieben, scheitert es, statt einen neuen Wert zu überschreiben.
  body=$(printf '%s' "$answer" | jq -c --argjson n "$names" '{options: {cas: .data.metadata.version}, data: (.data.data | delpaths([$n[] | [.]]))}')
  bao POST "nas/data/$g" "$body"; body=""
  [ "$code" = 200 ] || die "nas/$g nicht geändert (HTTP $code)"
  for f in $found; do echo "  gelöscht: nas/$g/$f"; done
done
answer=""

echo "NAS: Dateien"
if [ -n "$delete" ]; then
  # Neustart: bao-agent liest agent.hcl nur beim Start.
  nas "docker restart openbao-bao-agent-1 >/dev/null" || die "bao-agent nicht neu gestartet"
  sleep "${WARTEN:-75}"
fi
for f in $FIELDS; do
  rc=0; nas "test -e '$SECRETS_DIR/$f'" || rc=$?
  case $rc in 1) continue ;; 0) ;; *) die "ssh abgebrochen" ;; esac
  if [ -n "$delete" ]; then nas "rm -f -- '$SECRETS_DIR/$f'" || die "$f nicht gelöscht"; echo "  gelöscht: $f"; else melde "$SECRETS_DIR/$f"; fi
done
users=$(nas "grep -c bearer_token '$SECRETS_DIR/vmauth/auth'") || die "vmauth/auth fehlt"
echo "  vmauth/auth: $users Zugänge (n8n und je Aufbau einer, beim Erneuern zwei)"

echo "Garage: Schlüssel $S3_KEY"
# json-api: GetKeyInfo gibt das Geheimnis nur mit showSecretKey aus.
garage() { nas "docker exec $GARAGE_CONTAINER /garage json-api $1 2>/dev/null"; }
ids=$(garage ListKeys | jq -er --arg n "$S3_KEY" 'if length == 0 then error("leer") else [.[] | select(.name == $n) | .id] | join(" ") end') || die "Garage antwortet nicht"
case $(wc -w <<<"$ids" | tr -d ' ') in
  0) ;;
  1)
    buckets=$(garage "GetKeyInfo '{\"id\":\"$ids\"}'" | jq -er '[.buckets[] | (.globalAliases + [.id])[0]] | sort | join(" ")') || die "Rechte von $S3_KEY nicht lesbar"
    [ "$buckets" = "$S3_KEY" ] || die "$S3_KEY hat Rechte auf: $buckets. Bitte erst ansehen"
    if [ -n "$delete" ]; then
      nas "docker exec $GARAGE_CONTAINER /garage key delete --yes $ids >/dev/null 2>&1" || die "Schlüssel nicht gelöscht"
      echo "  gelöscht: $S3_KEY ($ids)"
    else melde "$S3_KEY ($ids)"; fi ;;
  *) die "mehrere Schlüssel heißen $S3_KEY" ;;
esac

if [ -n "$delete" ]; then echo "Fertig. Zur Kontrolle noch einmal ohne --loeschen starten."
elif [ "$left" = 0 ]; then echo "Fertig: nichts mehr da."
else echo "$left Reste. Löschen mit: $0 --loeschen"; fi
