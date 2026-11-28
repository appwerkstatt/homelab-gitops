#!/usr/bin/env bash
# renovate.json (Review 2026-11-28, #7/#8): Compose-Images per Digest gepinnt; Minor-Automerge
# nur für zustandslose Images — nie für Apps mit DB-Migration oder für Datenbanken.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
r=renovate.json
fail() { echo "FAIL: $*"; exit 1; }
n=$(jq '[.packageRules[] | select(.description // "" | startswith("Minor zustandslos"))] | length' $r)
[ "$n" = 1 ] || fail "genau eine Regel 'Minor zustandslos…' erwartet, gefunden $n"
rule=$(jq '.packageRules[] | select(.description // "" | startswith("Minor zustandslos"))' $r)
[ "$(jq -c '.matchUpdateTypes' <<<"$rule")" = '["minor"]' ] || fail "matchUpdateTypes muss [\"minor\"] sein"
[ "$(jq '.automerge' <<<"$rule")" = true ] || fail "automerge fehlt"
for bad in quay.io/keycloak/keycloak ghcr.io/paperless-ngx/paperless-ngx clusterzx/paperless-ai n8nio/n8n \
           'makeplane/**' codeberg.org/forgejo/forgejo postgres redis valkey/valkey rabbitmq traefik \
           grafana/grafana grafana/loki dxflrs/garage ghcr.io/project-zot/zot quay.io/oauth2-proxy/oauth2-proxy \
           cloudflare/cloudflared adorsys/keycloak-config-cli pgsty/silo; do
  jq -e --arg b "$bad" '.matchPackageNames | index($b)' <<<"$rule" >/dev/null && fail "$bad darf nicht automergen"
done
# jedes gelistete Image muss es im Repo geben (Tippfehler = Regel greift nie)
for p in $(jq -r '.matchPackageNames[]' <<<"$rule"); do
  pat=${p%/\*\*}
  grep -rqE "image:[[:space:]]*${pat}[:/@]" stacks/*/compose.yaml || [ "$p" = mkdocs-material ] || fail "$p kommt in keinem compose.yaml vor"
done
jq -e '.packageRules[] | select(.pinDigests == true and .matchManagers == ["docker-compose"]
       and .matchPackageNames == ["!127.0.0.1:5000/**"])' $r >/dev/null || fail "pinDigests-Regel fehlt"
echo ok
