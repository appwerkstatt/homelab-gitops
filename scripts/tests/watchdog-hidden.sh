#!/usr/bin/env bash
# Der Alarm "Watchdog" feuert immer (Herzschlag an healthchecks.io). Jede Abfrage der
# ALERTS-Serie (Dashboards, Homepage, n8n-Tagesbericht) muss ihn ausblenden, sonst zeigt
# alles dauerhaft "1 Alert aktiv". Community-Dashboards filtern eigene alertgroups.
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
grep -q 'alert: Watchdog' stacks/20-observability/config/alerts.yml || { echo "FAIL: Regel Watchdog fehlt"; exit 1; }
bad=$(grep -rnoE 'ALERTS(\{|%7B)[^}%]*' stacks --include=*.py --include=*.json --include=*.yaml --include=*.yml \
  | grep -v '/dashboards/community/' | grep -v 'Watchdog' || true)
[ -z "$bad" ] || { echo "FAIL: ALERTS-Abfragen ohne alertname!=\"Watchdog\":"; echo "$bad"; exit 1; }
echo ok
