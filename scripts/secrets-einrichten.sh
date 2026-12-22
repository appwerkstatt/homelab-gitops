#!/usr/bin/env bash
# Richtet die Zugänge für bao-agent und bao-sync (24-openbao) ein. Auf dem Mac starten, `op` muss angemeldet sein.
#   scripts/secrets-einrichten.sh                      # legt an, was fehlt; mehrfach startbar
#   scripts/secrets-einrichten.sh --rotate bao-sync    # neue Secret-ID, die alten verfallen (auch: nas-agent)
#
# Fragt einmal verdeckt nach einem OpenBao-Token: https://bao.lab.appsfab.org -> anmelden -> Benutzermenü -> Copy token.
# Kein Wert erscheint in der Ausgabe, in einer Kommandozeile oder in einer Datei auf dem Mac.
# Den Unseal-Schlüssel fasst das Skript nicht an. Betrieb: docs/dienste/openbao.md.
set -euo pipefail
cd "$(dirname "$0")/.."

BAO_ADDR=${BAO_ADDR:-https://bao.lab.appsfab.org}
NAS_SSH=${NAS_SSH:-root@192.168.80.50}
SECRETS_DIR=${SECRETS_DIR:-/mnt/fast/secrets}
BOOT=$SECRETS_DIR/_bootstrap
ROLES="nas-agent bao-sync"

die() { echo "Fehler: $*" >&2; exit 1; }

rotate=""
case "${1:-}" in
  "") ;;
  --rotate)
    rotate=${2:-}
    [ $# -eq 2 ] || die "--rotate braucht genau eine Rolle: $ROLES"
    case "$rotate" in nas-agent|bao-sync) ;; *) die "--rotate braucht eine dieser Rollen: $ROLES" ;; esac ;;
  *) die "unbekannte Option: $1" ;;
esac
for c in curl jq op ssh; do command -v "$c" >/dev/null || die "$c fehlt"; done

# --- NAS: eigenes Dataset, sonst landen die Werte in den Snapshots von fast ---
# -n: ssh darf die Eingabe (Token) nicht verschlucken.
nas() { ssh -n "$NAS_SSH" "$1"; }
nas true || die "keine SSH-Verbindung zu $NAS_SSH"
nas "mountpoint -q '$SECRETS_DIR'" || die "$SECRETS_DIR ist kein eigenes Dataset. Einmal auf dem NAS:
  midclt call pool.dataset.create '{\"name\": \"fast/secrets\"}'"
nas "chown root:root '$SECRETS_DIR' && chmod 0700 '$SECRETS_DIR' && mkdir -p '$BOOT' && chmod 0700 '$BOOT'"
# 0 = da, 1 = fehlt; alles andere (ssh: 255) ist ein Abbruch und nie "fehlt".
nas_has() {
  local rc=0
  nas "test -s '$BOOT/$1'" || rc=$?
  [ $rc -le 1 ] || die "ssh zu $NAS_SSH abgebrochen, bitte neu starten"
  return $rc
}
# Wert per stdin, erst vollständig schreiben, dann umbenennen.
# shellcheck disable=SC2029  # BOOT und Name sollen hier eingesetzt werden
nas_put() { ssh "$NAS_SSH" "umask 077 && cat > '$BOOT/.$1' && test -s '$BOOT/.$1' && chmod 0400 '$BOOT/.$1' && mv '$BOOT/.$1' '$BOOT/$1'"; }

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
if jq -e '.data["nas/"]' >/dev/null <<<"$mounts"; then
  echo "Mount nas: schon da"
else
  bao POST sys/mounts/nas '{"type":"kv","options":{"version":"2"}}' >/dev/null
  echo "Mount nas: angelegt"
fi

for role in $ROLES; do
  bao PUT "sys/policies/acl/$role" "$(jq -Rs '{policy: .}' "stacks/24-openbao/policies/$role.hcl")" >/dev/null
  bao POST "auth/approle/role/$role" "{\"token_policies\":[\"$role\"],\"token_ttl\":\"1h\",\"secret_id_ttl\":\"0\"}" >/dev/null
  bao POST "auth/approle/role/$role/role-id" "{\"role_id\":\"$role\"}" >/dev/null
  echo "Rolle $role: Stand aus dem Repo gesetzt"

  if [ "$rotate" != "$role" ] && nas_has "$role-secret-id"; then
    echo "Secret-ID $role: schon da"
    continue
  fi
  answer=$(bao POST "auth/approle/role/$role/secret-id" '{}')
  # printf statt <<<: bash 3.2 legt Here-Strings als Datei in $TMPDIR ab.
  printf '%s' "$answer" | jq -rj '.data.secret_id' | nas_put "$role-secret-id"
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
if nas_has onepassword-token; then
  echo "Service Account nas-sync: schon da"
else
  echo "Lege Service Account nas-sync an. Bricht es hier ab: vorhandenen nas-sync in 1Password löschen, dann neu starten."
  # Erst in eine Variable: scheitert op, entsteht keine Datei.
  sa=$(op service-account create nas-sync --vault AppsFab:read_items --vault Labor:read_items --raw) || die "op konnte nas-sync nicht anlegen"
  printf '%s' "$sa" | nas_put onepassword-token || die "Token von nas-sync nicht gespeichert. nas-sync in 1Password löschen und neu starten"
  sa=""
  echo "Service Account nas-sync: angelegt"
fi
echo "Fertig."
