#!/usr/bin/env bash
# config/secrets.yaml (24-openbao) muss genau die Werte liefern, die die umgestellten Container als Datei lesen.
# Fehlt einer, startet der Dienst nicht; einer zu viel ist ein Zugang, den der Container nicht braucht.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import re, sys, yaml

# (Stack, Container) -> Gruppe. extra: Werte, die nicht im Compose stehen (Litestream-Schlüssel liest start.sh im Image).
GROUPS = {
    ("30-labor-boot", "bootd"): ("labor-boot", set()),
    ("31-labor-konsole", "konsole"): ("labor-konsole", {"s3-access-key-id", "s3-secret-access-key"}),
    ("31-labor-konsole", "katalog-sync"): ("katalog-sync", set()),
    ("40-homepage", "homepage-admin"): ("homepage", set()),
    ("23-registry-cache", "dockerhub"): ("registry-cache", set()),
    ("22-harbor", "zot-oidc-creds"): ("zot", set()),
    ("20-observability", "grafana"): ("grafana", set()),
    ("20-observability", "alertmanager"): ("alertmanager",
        {"telegram-bot-token", "telegram-chat-id", "n8n-webhook-token", "hc-watchdog-url"}),   # Start-Skript: cd /run/secrets
    ("20-observability", "vm-labor"): ("vm-labor", {"konsole-status-token"}),                  # config/scrape-labor.yml
    ("14-plane", "plane-migrator"): ("plane", set()),
    ("14-plane", "plane-api"): ("plane", set()),
    ("14-plane", "plane-worker"): ("plane", set()),
    ("14-plane", "plane-beat"): ("plane", set()),
    ("14-plane", "plane-live"): ("plane-live", set()),
    ("14-plane", "plane-db"): ("plane-db", set()),
    ("14-plane", "plane-mq"): ("plane-mq", set()),
    ("14-plane", "plane-minio"): ("plane-minio", set()),
    ("11-paperless", "paperless"): ("paperless", set()),
    ("11-paperless", "paperless-db"): ("paperless-db", set()),
    ("11-paperless", "paperless-ai"): ("paperless-ai", set()),
    ("16-homebox", "homebox"): ("homebox", set()),
    ("13-n8n", "n8n"): ("n8n", set()),
    ("13-n8n", "n8n-db"): ("n8n-db", set()),
    ("13-n8n", "searxng"): ("searxng", set()),
    ("21-garage", "garage"): ("garage", set()),
    ("03-oauth2-proxy", "oauth2-proxy"): ("oauth2-proxy", set()),
    ("02-keycloak", "keycloak"): ("keycloak", set()),
    ("02-keycloak", "keycloak-db"): ("keycloak-db", set()),
    ("02-keycloak", "keycloak-config-cli"): ("keycloak-config", set()),
    ("00-traefik", "traefik"): ("traefik", {"n8n-sso-secret"}),   # Traefik liest ihn aus traefik-dynamic/, gebaut von bao-agent
}
# vmauth liest keine einzelnen Werte, sondern die Benutzerdatei, die bao-agent daraus baut (config/agent.hcl). Ordner statt Datei:
# Der Agent benennt um, ein Mount der Datei bliebe auf der alten.
VMAUTH = "/mnt/fast/secrets/vmauth:/etc/vmauth:ro"
# Zugänge, mit denen die Konsole Zugänge je Aufbau verwaltet: legt scripts/secrets-einrichten.sh an, sie stehen nicht in secrets.yaml.
KONSOLE = "/mnt/fast/secrets/_konsole:/run/konsole:ro"
KONSOLE_FILES = {"openbao-secret-id", "garage-admin-token"}
# Middlewares mit geheimen Werten, baut bao-agent (config/agent.hcl). Auch hier der Ordner, damit Traefik Änderungen sieht.
TRAEFIK = "/mnt/fast/secrets/traefik-dynamic:/etc/traefik/dynamic:ro"
EXTRA_MOUNTS = {("20-observability", "vmauth", VMAUTH), ("31-labor-konsole", "konsole", KONSOLE), ("00-traefik", "traefik", TRAEFIK)}
errors = []
NAME = re.compile(r"^[a-z0-9][a-z0-9-]*$")
plan = yaml.safe_load(open("stacks/24-openbao/config/secrets.yaml"))


def refs(group, name):
    """Quelle eines Werts als (Art, Ziel) oder None."""
    src = (plan.get("nas", {}).get(group) or {}).get(name)
    return next(iter(src.items())) if isinstance(src, dict) and len(src) == 1 else None


for mount, groups in plan.items():
    if mount not in ("nas", "labor"):
        errors.append(f"{mount}: unbekannter Mount")
        continue
    for group, values in groups.items():
        for name in values:
            where = f"{mount}/{group}/{name}"
            if not (NAME.match(group) and NAME.match(name)):
                errors.append(f"{where}: ungültiger Name")
            src = values[name]
            kind, ref = next(iter(src.items())) if isinstance(src, dict) and len(src) == 1 else (None, None)
            parts = ref.split("/") if isinstance(ref, str) else []
            if kind == "onepassword":
                ok = len(parts) == 3 and all(parts)
            elif kind == "generate":
                ok = ref == "hex32"
            elif kind == "same":
                target = refs(*parts) if len(parts) == 2 else None
                ok = target is not None and target[0] != "same"
            else:
                ok = False
            if not ok:
                errors.append(f"{where}: ungültige Quelle")

for (stack, service), (group, extra) in GROUPS.items():
    svc = yaml.safe_load(open(f"stacks/{stack}/compose.yaml"))["services"][service]
    mounted = f"/mnt/fast/secrets/{group}:/run/secrets:ro" in (svc.get("volumes") or [])
    if svc.get("secrets") or not mounted:
        errors.append(f"{stack}/{service}: braucht /mnt/fast/secrets/{group} und kein secrets:")
    text = yaml.safe_dump({k: svc.get(k) for k in ("entrypoint", "command", "environment")}, width=10**6)
    want = set(re.findall(r"/run/secrets/([a-z0-9-]+)", text)) | extra
    have = set(plan["nas"].get(group, {}))
    if want - have:
        errors.append(f"{stack}/{service}: fehlt in secrets.yaml, Gruppe {group}: {sorted(want - have)}")
    if have - want:
        errors.append(f"{stack}/{service}: liest niemand, Gruppe {group}: {sorted(have - want)}")
used = {g for g, _ in GROUPS.values()} | {"vmauth"}
for g in sorted(set(plan["nas"]) - used):
    errors.append(f"nas/{g}: bindet kein Container ein")
# Kein Secret mehr in der Arcane-Env. Was OpenBao selbst zum Start braucht, legt scripts/secrets-openbao.sh an; außer OpenBao sieht das niemand.
for n, line in enumerate(open(".env.example"), 1):
    if re.match(r"[A-Z0-9_]+=op://", line) or re.match(r"[A-Z0-9_]*(SECRET|PASSWORD|TOKEN|UNSEAL)[A-Z0-9_]*=", line):
        errors.append(f".env.example:{n}: Secret in der Arcane-Env")
OPENBAO = "/mnt/fast/secrets/_openbao:/run/secrets:ro"
bao = yaml.safe_load(open("stacks/24-openbao/compose.yaml"))["services"]
if OPENBAO not in bao["openbao"]["volumes"]:
    errors.append(f"24-openbao/openbao: liest nicht {OPENBAO}")
for service, svc in bao.items():
    if any(v.startswith("/mnt/fast/secrets:") for v in svc["volumes"]) and "/secrets/_openbao:mode=0000" not in (svc.get("tmpfs") or []):
        errors.append(f"24-openbao/{service}: sieht den Unseal-Schlüssel")
want = set(re.findall(r"/run/secrets/([a-z-]+)", open("stacks/24-openbao/config/config.hcl").read()))
have = set(re.search(r'^namen="(.*)"$', open("scripts/secrets-openbao.sh").read(), re.M).group(1).split())
if want != have:
    errors.append(f"config.hcl liest {sorted(want)}, secrets-openbao.sh legt {sorted(have)} an")
vmauth = yaml.safe_load(open("stacks/20-observability/compose.yaml"))["services"]["vmauth"]
if VMAUTH not in vmauth["volumes"] or "-auth.config=/etc/vmauth/auth" not in vmauth["command"]:
    errors.append(f"20-observability/vmauth: liest nicht /etc/vmauth/auth aus {VMAUTH}")
if not any(c.startswith("-configCheckInterval=") for c in vmauth["command"]):
    errors.append("20-observability/vmauth: ohne -configCheckInterval wirkt ein neues Token erst nach einem Neustart")
want = set(re.findall(r'index \. "([a-z0-9-]+)"', open("stacks/24-openbao/config/agent.hcl").read()))
have = set(plan["nas"].get("vmauth", {})) | (set(plan["nas"].get("traefik", {})) & {"n8n-sso-secret"})
if want != have:
    errors.append(f"agent.hcl liest {sorted(want)}, secrets.yaml hat in vmauth und traefik {sorted(have)}")
traefik = yaml.safe_load(open("stacks/00-traefik/compose.yaml"))["services"]["traefik"]
if TRAEFIK not in traefik["volumes"] or "--providers.file.directory=/etc/traefik/dynamic" not in traefik["command"]:
    errors.append(f"00-traefik/traefik: liest nicht /etc/traefik/dynamic aus {TRAEFIK}")
konsole = yaml.safe_load(open("stacks/31-labor-konsole/compose.yaml"))["services"]["konsole"]
have = {m for v in konsole["environment"].values() for m in re.findall(r"^/run/konsole/(.+)$", str(v))}
if have != KONSOLE_FILES or KONSOLE not in konsole["volumes"]:
    errors.append(f"31-labor-konsole/konsole: liest {sorted(have)} aus /run/konsole, erwartet {sorted(KONSOLE_FILES)} aus {KONSOLE}")
# Jeder Container, der Dateien vom Agent einbindet, muss oben stehen und genau seinen Ordner nutzen.
import glob
for f in glob.glob("stacks/*/compose.yaml"):
    stack = f.split("/")[1]
    if stack == "24-openbao":
        continue
    for service, svc in (yaml.safe_load(open(f)).get("services") or {}).items():
        for v in svc.get("volumes") or []:
            src = v if isinstance(v, str) else v.get("source", "")
            if isinstance(v, str) and v.split(":")[0].rstrip("/") in ("/mnt", "/mnt/fast"):
                errors.append(f"{stack}/{service}: {v} zeigt alle Secrets")
            if not src.startswith("/mnt/fast/secrets"):
                continue
            group = GROUPS.get((stack, service), (None,))[0]
            if (stack, service, v) in EXTRA_MOUNTS:
                continue
            if v != f"/mnt/fast/secrets/{group}:/run/secrets:ro":
                errors.append(f"{stack}/{service}: erwartet /mnt/fast/secrets/{group}:/run/secrets:ro, gefunden {v}")
# localhost:5000 prüft check-images.sh nicht: hier wenigstens Platzhalter abfangen.
tag = re.search(r"library/labor-bao-sync:(\S+)", open("stacks/24-openbao/compose.yaml").read()).group(1)
if not re.fullmatch(r"[0-9a-f]{12}", tag):
    errors.append(f"24-openbao/bao-sync: Image-Tag {tag} ist kein Git-SHA")
if errors:
    print("\n".join("FAIL: " + e for e in errors))
    sys.exit(1)
print("ok")
PY
