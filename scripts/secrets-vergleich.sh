#!/usr/bin/env bash
# Vergleicht auf dem NAS (als root), womit die Container heute laufen, mit den Dateien aus OpenBao unter /mnt/fast/secrets.
# Vor der Umstellung eines Stacks (Secrets E2c). Liest nur. Gibt nur Namen und das Ergebnis aus, nie Werte oder Hashes.
#   ssh root@<nas> 'bash -s' < scripts/secrets-vergleich.sh               # alle Stacks
#   ssh root@<nas> 'bash -s' -- plane n8n < scripts/secrets-vergleich.sh  # nur diese Compose-Projekte
# Einmalig für E2c, kommt danach aus dem Repo. Umgestellte Stacks melden NICHT GESETZT: Der Container hat
# den Wert dann nicht mehr in der Env. Genau das ist das Ziel.
set -uo pipefail
root=${SECRETS_ROOT:-/mnt/fast/secrets}

# <projekt> <service> <art> <schlüssel> <gruppe>/<name>
#   env    Variable des Containers
#   arg    Argument --<schlüssel>=<wert>
#   label  Label des Containers
#   json   Feld "secret" in einer JSON-Variablen
#   file   Datei im laufenden Container
read -r -d '' table <<'TABLE' || true
homepage homepage-admin env HOMEPAGE_VAR_GRAFANA_TOKEN homepage/grafana-token
homepage homepage-admin env HOMEPAGE_VAR_PAPERLESS_TOKEN homepage/paperless-token
homepage homepage-admin env HOMEPAGE_VAR_KONSOLE_TOKEN homepage/konsole-token
registry-cache dockerhub env REGISTRY_PROXY_USERNAME registry-cache/dockerhub-username
registry-cache dockerhub env REGISTRY_PROXY_PASSWORD registry-cache/dockerhub-token
registryzot zot-oidc-creds env ZOT_OIDC_CLIENT_SECRET zot/oidc-client-secret
observability grafana env GF_SECURITY_ADMIN_PASSWORD grafana/admin-password
observability grafana env GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET grafana/oidc-client-secret
observability alertmanager env TELEGRAM_BOT_TOKEN alertmanager/telegram-bot-token
observability alertmanager env TELEGRAM_CHAT_ID alertmanager/telegram-chat-id
observability alertmanager env N8N_ALERT_WEBHOOK_TOKEN alertmanager/n8n-webhook-token
observability alertmanager env HC_WATCHDOG_URL alertmanager/hc-watchdog-url
observability vm-labor file /run/secrets/konsole-status-token vm-labor/konsole-status-token
plane plane-api env SECRET_KEY plane/secret-key
plane plane-api env LIVE_SERVER_SECRET_KEY plane/live-secret-key
plane plane-api env POSTGRES_PASSWORD plane/db-password
plane plane-api env RABBITMQ_PASSWORD plane/mq-password
plane plane-api env AWS_ACCESS_KEY_ID plane/s3-access-key
plane plane-api env AWS_SECRET_ACCESS_KEY plane/s3-secret-key
plane plane-live env LIVE_SERVER_SECRET_KEY plane-live/live-secret-key
plane plane-db env POSTGRES_PASSWORD plane-db/db-password
plane plane-mq env RABBITMQ_DEFAULT_PASS plane-mq/mq-password
plane plane-minio env MINIO_ROOT_USER plane-minio/s3-access-key
plane plane-minio env MINIO_ROOT_PASSWORD plane-minio/s3-secret-key
paperless paperless env PAPERLESS_DBPASS paperless/db-password
paperless paperless env PAPERLESS_SECRET_KEY paperless/secret-key
paperless paperless json PAPERLESS_SOCIALACCOUNT_PROVIDERS paperless/oidc-client-secret
paperless paperless-db env POSTGRES_PASSWORD paperless-db/db-password
paperless paperless-ai env PAPERLESS_API_TOKEN paperless-ai/api-token
garages3 garage env GARAGE_RPC_SECRET garage/rpc-secret
garages3 garage env GARAGE_ADMIN_TOKEN garage/admin-token
garages3 garage env GARAGE_METRICS_TOKEN garage/metrics-token
n8n n8n env DB_POSTGRESDB_PASSWORD n8n/db-password
n8n n8n env N8N_ENCRYPTION_KEY n8n/encryption-key
n8n n8n env N8N_SSO_SECRET_SHA256 n8n/sso-secret-sha256
n8n n8n env N8N_SANDBOX_SERVICE_API_KEY n8n/sandbox-api-key
n8n n8n label traefik.http.middlewares.n8n-sso-secret.headers.customrequestheaders.X-N8n-Sso-Secret traefik/n8n-sso-secret
n8n n8n-db env POSTGRES_PASSWORD n8n-db/db-password
n8n searxng env SEARXNG_SECRET searxng/secret
oauth2-proxy oauth2-proxy arg client-secret oauth2-proxy/client-secret
oauth2-proxy oauth2-proxy arg cookie-secret oauth2-proxy/cookie-secret
keycloak keycloak env KC_DB_PASSWORD keycloak/db-password
keycloak keycloak env KC_BOOTSTRAP_ADMIN_PASSWORD keycloak/bootstrap-admin-password
keycloak keycloak-db env POSTGRES_PASSWORD keycloak-db/db-password
keycloak keycloak-config-cli env KEYCLOAK_CLIENTSECRET keycloak-config/kcc-client-secret
keycloak keycloak-config-cli env GRAFANA_OIDC_CLIENT_SECRET keycloak-config/grafana-client-secret
keycloak keycloak-config-cli env FORGEJO_OIDC_CLIENT_SECRET keycloak-config/forgejo-client-secret
keycloak keycloak-config-cli env LABOR_KONSOLE_OIDC_CLIENT_SECRET keycloak-config/labor-konsole-client-secret
keycloak keycloak-config-cli env CLAUDE_CODE_MCP_CLIENT_SECRET keycloak-config/claude-code-mcp-client-secret
keycloak keycloak-config-cli env OAUTH2_PROXY_CLIENT_SECRET keycloak-config/oauth2-proxy-client-secret
keycloak keycloak-config-cli env ZOT_OIDC_CLIENT_SECRET keycloak-config/zot-client-secret
keycloak keycloak-config-cli env OPENBAO_OIDC_CLIENT_SECRET keycloak-config/openbao-client-secret
keycloak keycloak-config-cli env PLANE_OIDC_CLIENT_SECRET keycloak-config/plane-client-secret
keycloak keycloak-config-cli env PAPERLESS_OIDC_CLIENT_SECRET keycloak-config/paperless-client-secret
keycloak keycloak-config-cli env ARGOCD_OIDC_CLIENT_SECRET keycloak-config/argocd-client-secret
keycloak keycloak-config-cli env GRAFANA_K8S_OIDC_CLIENT_SECRET keycloak-config/grafana-k8s-client-secret
keycloak keycloak-config-cli env OAUTH2_PROXY_K8S_OIDC_CLIENT_SECRET keycloak-config/oauth2-proxy-k8s-client-secret
keycloak keycloak-config-cli env OAUTH2_PROXY_DEMO_K8S_OIDC_CLIENT_SECRET keycloak-config/oauth2-proxy-demo-k8s-client-secret
traefik traefik env CF_DNS_API_TOKEN traefik/cf-dns-api-token
TABLE

# Der heutige Wert auf stdout, nur für $(...). Rückgabe 1: Container oder Schlüssel fehlt.
current() { # <container> <art> <schlüssel>
  local line all
  case $2 in
    env|json)
      all=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null) || return 1
      line=$(grep -m1 "^$3=" <<<"$all") || return 1
      line=${line#*=}
      [ "$2" = env ] || { [[ $line =~ \"secret\":\ *\"([^\"]*)\" ]] || return 1; line=${BASH_REMATCH[1]}; }
      ;;
    arg)
      all=$(docker inspect -f '{{range .Config.Cmd}}{{println .}}{{end}}' "$1" 2>/dev/null) || return 1
      line=$(grep -m1 -- "^--$3=" <<<"$all") || return 1
      line=${line#*=} ;;
    label) line=$(docker inspect -f "{{index .Config.Labels \"$3\"}}" "$1" 2>/dev/null) || return 1 ;;
    file) line=$(docker exec "$1" cat "$3" 2>/dev/null) || return 1 ;;
  esac
  printf %s "$line"
}

same=0 bad=0
report() { bad=$((bad + 1)); printf '%-22s %s\n' "$1" "$2"; }
while read -r project service kind key file; do
  [ $# -eq 0 ] || [[ " $* " == *" $project "* ]] || continue
  id=$(docker ps -aq --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=$service" </dev/null | head -1)
  [ -n "$id" ] || { report "CONTAINER FEHLT" "$file ($project/$service)"; continue; }
  old=$(current "$id" "$kind" "$key" </dev/null) || { report "NICHT GESETZT" "$file ($project/$service)"; continue; }
  [ -s "$root/$file" ] || { report "DATEI FEHLT" "$file"; continue; }
  if [ -z "$old" ]; then report "HEUTE LEER" "$file ($project/$service)"
  elif cmp -s <(printf %s "$old") "$root/$file"; then same=$((same + 1)); printf '%-22s %s\n' gleich "$file"
  else report ABWEICHUNG "$file ($project/$service)"; fi
done <<<"$table"
echo "$same gleich, $bad auffällig"
[ "$bad" = 0 ] && [ "$same" -gt 0 ]
