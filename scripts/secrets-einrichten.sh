#!/usr/bin/env bash
# Richtet die Zugänge für bao-agent, bao-sync und die Labor-Konsole (OpenBao, Garage) ein. Auf dem Mac starten, `op` muss angemeldet sein.
#   scripts/secrets-einrichten.sh                      # legt an, was fehlt; mehrfach startbar
#   scripts/secrets-einrichten.sh --rotate bao-sync    # neue Secret-ID, die alten verfallen (auch: nas-agent, konsole)
#   scripts/secrets-einrichten.sh --rotate garage      # neues Admin-Token der Konsole in Garage, das alte wird gelöscht
#
# Fragt einmal verdeckt nach einem OpenBao-Token: https://bao.lab.appsfab.org -> anmelden -> Benutzermenü -> Copy token.
# Kein Wert erscheint in der Ausgabe, in einer Kommandozeile oder in einer Datei auf dem Mac.
# Den Unseal-Schlüssel fasst das Skript nicht an. Betrieb: docs/dienste/openbao.md.
set -euo pipefail
cd "$(dirname "$0")/.."

BAO_ADDR=${BAO_ADDR:-https://bao.lab.appsfab.org}
NAS_SSH=${NAS_SSH:-root@192.168.80.50}
SECRETS_DIR=${SECRETS_DIR:-/mnt/fast/secrets}
GARAGE_CONTAINER=${GARAGE_CONTAINER:-garages3-garage-1}
BOOT=$SECRETS_DIR/_bootstrap
KONSOLE=$SECRETS_DIR/_konsole   # diesen Ordner bindet die Konsole (uid 10001) ein, daher 0755 und Dateien 0444
ROLES="nas-agent bao-sync konsole"
# Nie GetKeyInfo: das gibt die Secrets aller S3-Schlüssel aus.
GARAGE_SCOPE=CreateBucket,GetBucketInfo,ListBuckets,UpdateBucket,CreateKey,ListKeys,DeleteKey,AllowBucketKey

die() { echo "Fehler: $*" >&2; exit 1; }
# Mehr als ein Zugang: ein früherer Lauf brach vor dem Aufräumen ab. Nur ein Hinweis, die Datei gilt ja.
warn_extra() {   # warn_extra <Anzahl oder leer> <Was> <Name für --rotate>
  case "$1" in
    ""|*[!0-9]*) echo "  $2: Anzahl nicht prüfbar" >&2 ;;
    0|1) ;;
    *) echo "  Achtung: $1 $2 gelten. Aufräumen: scripts/secrets-einrichten.sh --rotate $3" >&2 ;;
  esac
}

rotate=""
case "${1:-}" in
  "") ;;
  --rotate)
    rotate=${2:-}
    [ $# -eq 2 ] || die "--rotate braucht genau einen Namen: $ROLES garage"
    case "$rotate" in nas-agent|bao-sync|konsole|garage) ;; *) die "--rotate braucht einen dieser Namen: $ROLES garage" ;; esac ;;
  *) die "unbekannte Option: $1" ;;
esac
for c in curl jq op ssh; do command -v "$c" >/dev/null || die "$c fehlt"; done

# --- NAS: eigenes Dataset, sonst landen die Werte in den Snapshots von fast ---
# -n: ssh darf die Eingabe (Token) nicht verschlucken.
nas() { ssh -n "$NAS_SSH" "$1"; }
nas true || die "keine SSH-Verbindung zu $NAS_SSH"
nas "mountpoint -q '$SECRETS_DIR'" || die "$SECRETS_DIR ist kein eigenes Dataset. Einmal auf dem NAS:
  midclt call pool.dataset.create '{\"name\": \"fast/secrets\"}'"
nas "chown root:root '$SECRETS_DIR' && chmod 0700 '$SECRETS_DIR' && mkdir -p '$BOOT' '$KONSOLE' && chmod 0700 '$BOOT' && chmod 0755 '$KONSOLE'"
# 0 = da, 1 = fehlt; alles andere (ssh: 255) ist ein Abbruch und nie "fehlt".
nas_has() {   # nas_has <Datei>
  local rc=0
  nas "test -s '$1'" || rc=$?
  [ $rc -le 1 ] || die "ssh zu $NAS_SSH abgebrochen, bitte neu starten"
  return $rc
}
# Wert per stdin, erst vollständig schreiben, dann umbenennen.
nas_put() {   # nas_put <Datei> <Rechte>
  local tmp=${1%/*}/.${1##*/}
  # shellcheck disable=SC2029  # die Pfade sollen hier eingesetzt werden
  ssh "$NAS_SSH" "umask 077 && cat > '$tmp' && test -s '$tmp' && chmod $2 '$tmp' && mv -f '$tmp' '$1'"
}

# --- OpenBao ---
printf 'OpenBao-Token (Eingabe bleibt unsichtbar): ' >&2
IFS= read -rs token || true
echo >&2
[ -n "$token" ] || die "kein Token eingegeben"
case "$token" in *[!A-Za-z0-9._-]*) die "das ist kein OpenBao-Token" ;; esac

# bao <Methode> <Pfad> [JSON]: Token geht per stdin (-K -), nicht als Argument. Antworttexte nie ausgeben.
bao() {
  local args=(-sS --fail --max-time 20 -X "$1" -K -)
  [ $# -lt 3 ] || args+=(-H 'Content-Type: application/json' --data "$3")
  printf 'header = "X-Vault-Token: %s"\n' "$token" | curl "${args[@]}" "$BAO_ADDR/v1/$2"
}
bao GET auth/token/lookup-self >/dev/null || die "OpenBao nimmt das Token nicht an"

mounts=$(bao GET sys/mounts)
for mount in nas obs konsole; do
  if jq -e --arg m "$mount/" '.data[$m]' >/dev/null <<<"$mounts"; then
    echo "Mount $mount: schon da"
  else
    bao POST "sys/mounts/$mount" '{"type":"kv","options":{"version":"2"}}' >/dev/null
    echo "Mount $mount: angelegt"
  fi
done

policy() { bao PUT "sys/policies/acl/$1" "$(jq -Rs '{policy: .}')" >/dev/null; }   # policy <Name>, Text per stdin
# Policy build gilt für alle Aufbauten. Der Platzhalter braucht den Accessor von auth/approle dieser Instanz.
approle=$(bao GET sys/auth | jq -r '.data["approle/"].accessor // empty')
[[ "$approle" =~ ^[A-Za-z0-9_]+$ ]] || die "auth/approle fehlt in OpenBao"
sed "s/__APPROLE__/$approle/g" stacks/24-openbao/policies/build.hcl.tmpl | policy build
echo "Policy build: Stand aus dem Repo gesetzt"

for role in $ROLES; do
  policy "$role" <"stacks/24-openbao/policies/$role.hcl"
  bao POST "auth/approle/role/$role" "{\"token_policies\":[\"$role\"],\"token_ttl\":\"1h\",\"secret_id_ttl\":\"0\"}" >/dev/null
  bao POST "auth/approle/role/$role/role-id" "{\"role_id\":\"$role\"}" >/dev/null
  echo "Rolle $role: Stand aus dem Repo gesetzt"

  file=$BOOT/$role-secret-id mode=0400
  [ "$role" != konsole ] || file=$KONSOLE/openbao-secret-id mode=0444
  if [ "$rotate" != "$role" ] && nas_has "$file"; then
    echo "Secret-ID $role: schon da"
    n=$(bao LIST "auth/approle/role/$role/secret-id" | jq '.data.keys | length') || n=""
    warn_extra "$n" "Secret-IDs von $role" "$role"
    continue
  fi
  answer=$(bao POST "auth/approle/role/$role/secret-id" '{}')
  # printf statt <<<: bash 3.2 legt Here-Strings als Datei in $TMPDIR ab.
  printf '%s' "$answer" | jq -rj '.data.secret_id' | nas_put "$file" "$mode"
  keep=$(printf '%s' "$answer" | jq -r '.data.secret_id_accessor')
  answer=""
  # Erst wenn die neue Datei liegt: alle anderen Secret-IDs der Rolle ungültig machen.
  old="alte Secret-IDs von $role gelten noch. Neu starten mit: --rotate $role"
  accs=$(bao LIST "auth/approle/role/$role/secret-id" | jq -r '.data.keys[]') || die "$old"
  for acc in $accs; do
    [ "$acc" = "$keep" ] || bao POST "auth/approle/role/$role/secret-id-accessor/destroy" "{\"secret_id_accessor\":\"$acc\"}" >/dev/null || die "$old"
  done
  echo "Secret-ID $role: angelegt"
done

# --- 1Password: Service Account des Syncs, nur lesen ---
if nas_has "$BOOT/onepassword-token"; then
  echo "Service Account nas-sync: schon da"
else
  echo "Lege Service Account nas-sync an. Bricht es hier ab: vorhandenen nas-sync in 1Password löschen, dann neu starten."
  # Erst in eine Variable: scheitert op, entsteht keine Datei.
  sa=$(op service-account create nas-sync --vault AppsFab:read_items --vault Labor:read_items --raw) || die "op konnte nas-sync nicht anlegen"
  printf '%s' "$sa" | nas_put "$BOOT/onepassword-token" 0400 || die "Token von nas-sync nicht gespeichert. nas-sync in 1Password löschen und neu starten"
  sa=""
  echo "Service Account nas-sync: angelegt"
fi

# --- Garage: Admin-Token der Konsole ---
# Zuletzt: ist Garage aus, ist alles andere schon eingerichtet.
# Es entsteht auf dem NAS und bleibt dort. Der Container hat keine Shell: dort läuft nur /garage, der Rest auf dem Host.
gfile=$KONSOLE/garage-admin-token
garage="docker exec $GARAGE_CONTAINER /garage"
if [ "$rotate" != garage ] && nas_has "$gfile"; then
  echo "Garage-Token labor-konsole: schon da"
  n=$(nas "$garage json-api ListAdminTokens" | jq '[.[] | select(.name == "labor-konsole")] | length') || n=""
  warn_extra "$n" "Garage-Tokens labor-konsole" garage
else
  gtmp=$KONSOLE/.garage-admin-token
  # -q: nur das Token, Form <ID>.<Geheimnis>. $t bleibt eine Shell-Variable, printf ist eingebaut: nichts davon in argv.
  rc=0
  nas "umask 077
    t=\$($garage admin-token create -q --scope $GARAGE_SCOPE labor-konsole) || exit 3
    case \"\$t\" in *[!A-Za-z0-9._-]*|.*|*.) exit 4 ;; *.*) ;; *) exit 4 ;; esac
    printf %s \"\$t\" > '$gtmp' && [ \"\$(cat '$gtmp')\" = \"\$t\" ] && chmod 0444 '$gtmp' && mv -f '$gtmp' '$gfile' || { rm -f '$gtmp'; exit 5; }" || rc=$?
  case $rc in
    0) ;;
    3) why="garage admin-token create ist gescheitert" ;;
    4) why="unerwartete Ausgabe von garage admin-token create" ;;
    5) why="$gfile lässt sich nicht schreiben" ;;
    *) why="ssh abgebrochen" ;;
  esac
  [ $rc = 0 ] || die "Garage-Token nicht gespeichert: $why.
  In Garage kann jetzt ein Token labor-konsole übrig sein, das niemand kennt. Aufräumen: Ursache beheben, dann
    scripts/secrets-einrichten.sh --rotate garage
  Das legt ein neues an und löscht alle anderen mit diesem Namen. Oder von Hand auf dem NAS:
    $garage admin-token list
    $garage admin-token delete --yes <ID>
  Gültig ist nur die ID aus: cut -s -d. -f1 $gfile"

  # Erst wenn die neue Datei liegt: alle anderen Tokens mit diesem Namen löschen. IDs sind nicht geheim.
  old="alte Garage-Tokens labor-konsole gelten noch. Neu starten mit: scripts/secrets-einrichten.sh --rotate garage"
  keep=$(nas "cut -s -d. -f1 '$gfile'") || die "$old"
  ids=$(nas "$garage json-api ListAdminTokens" | jq -r --arg keep "$keep" '
    if any(.[]; .id == $keep) then .[] | select(.name == "labor-konsole" and .id != $keep) | .id | select(test("^[0-9a-f]+$"))
    else error("neues Token fehlt in der Liste") end') || die "$old"
  for id in $ids; do
    nas "$garage admin-token delete --yes $id" >/dev/null || die "$old"
  done
  echo "Garage-Token labor-konsole: angelegt"
fi
echo "Fertig."
