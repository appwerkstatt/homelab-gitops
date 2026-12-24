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
    ("13-n8n", "n8n"): ("n8n", set()),
    ("13-n8n", "n8n-db"): ("n8n-db", set()),
    ("13-n8n", "searxng"): ("searxng", set()),
    ("21-garage", "garage"): ("garage", set()),
    ("03-oauth2-proxy", "oauth2-proxy"): ("oauth2-proxy", set()),
}
# vmauth liest keine einzelnen Werte, sondern die Benutzerdatei, die bao-agent daraus baut (config/agent.hcl). Ordner statt Datei:
# Der Agent benennt um, ein Mount der Datei bliebe auf der alten.
VMAUTH = "/mnt/fast/secrets/vmauth:/etc/vmauth:ro"
# Zugänge, mit denen die Konsole Zugänge je Aufbau verwaltet: legt scripts/secrets-einrichten.sh an, sie stehen nicht in secrets.yaml.
KONSOLE = "/mnt/fast/secrets/_konsole:/run/konsole:ro"
KONSOLE_FILES = {"openbao-secret-id", "garage-admin-token"}
EXTRA_MOUNTS = {("20-observability", "vmauth", VMAUTH), ("31-labor-konsole", "konsole", KONSOLE)}
# E2c: Gruppen, deren Dateien schon da sind, die aber noch kein Container einbindet. Beim Umstellen eines Stacks nach GROUPS.
PENDING = {
    "keycloak", "keycloak-db", "keycloak-config", "traefik",
}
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

# Werte, die andere Stacks noch aus der Arcane-Env lesen, müssen auf dasselbe 1Password-Feld zeigen.
SHARED = {
    "oidc-client-secret": "LABOR_KONSOLE_OIDC_CLIENT_SECRET",   # 02-keycloak
}
env = dict(re.findall(r"^([A-Z0-9_]+)=op://(\S+)", open(".env.example").read(), re.M))
for name, var in SHARED.items():
    src = refs("labor-konsole", name)
    if src != ("onepassword", env.get(var)):
        errors.append(f"nas/labor-konsole/{name}: zeigt auf {src}, {var} aber auf {env.get(var)}")
for (stack, service), (group, extra) in GROUPS.items():
    svc = yaml.safe_load(open(f"stacks/{stack}/compose.yaml"))["services"][service]
    mounted = f"/mnt/fast/secrets/{group}:/run/secrets:ro" in (svc.get("volumes") or [])
    if bool(svc.get("secrets")) == mounted:
        errors.append(f"{stack}/{service}: braucht entweder secrets: aus der Env oder /mnt/fast/secrets/{group}")
    text = yaml.safe_dump({k: svc.get(k) for k in ("entrypoint", "command", "environment")}, width=10**6)
    want = set(re.findall(r"/run/secrets/([a-z0-9-]+)", text)) | extra
    have = set(plan["nas"].get(group, {}))
    if want - have:
        errors.append(f"{stack}/{service}: fehlt in secrets.yaml, Gruppe {group}: {sorted(want - have)}")
    if have - want:
        errors.append(f"{stack}/{service}: liest niemand, Gruppe {group}: {sorted(have - want)}")
used = {g for g, _ in GROUPS.values()} | {"vmauth"}
for g in sorted(PENDING & used):
    errors.append(f"nas/{g}: umgestellt, steht aber noch in PENDING")
for g in sorted(set(plan["nas"]) - PENDING - used):
    errors.append(f"nas/{g}: bindet kein Container ein, steht nicht in PENDING")
for g in sorted(PENDING - set(plan["nas"])):
    errors.append(f"nas/{g}: steht in PENDING, fehlt aber in secrets.yaml")
# Jedes Secret aus der Arcane-Env muss es auch als Datei geben. OPENBAO_* bleibt außerhalb (Spec E2 §9).
fields = {src["onepassword"] for v in plan["nas"].values() for src in v.values() if "onepassword" in src}
for var, ref in sorted(env.items()):
    if ref not in fields and var not in ("OPENBAO_UNSEAL_KEY", "OPENBAO_BACKUP_SECRET_ID"):
        errors.append(f".env.example: {var} zeigt auf {ref}, das fehlt in secrets.yaml")
vmauth = yaml.safe_load(open("stacks/20-observability/compose.yaml"))["services"]["vmauth"]
if VMAUTH not in vmauth["volumes"] or "-auth.config=/etc/vmauth/auth" not in vmauth["command"]:
    errors.append(f"20-observability/vmauth: liest nicht /etc/vmauth/auth aus {VMAUTH}")
if not any(c.startswith("-configCheckInterval=") for c in vmauth["command"]):
    errors.append("20-observability/vmauth: ohne -configCheckInterval wirkt ein neues Token erst nach einem Neustart")
want = set(re.findall(r'index \.Data\.data "([a-z0-9-]+)"', open("stacks/24-openbao/config/agent.hcl").read()))
if want != set(plan["nas"].get("vmauth", {})):
    errors.append(f"nas/vmauth: agent.hcl liest {sorted(want)}, secrets.yaml hat {sorted(plan['nas'].get('vmauth', {}))}")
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
