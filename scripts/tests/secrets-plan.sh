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
}
errors = []
plan = yaml.safe_load(open("stacks/24-openbao/config/secrets.yaml"))
for mount, groups in plan.items():
    for group, values in groups.items():
        for name, src in values.items():
            where = f"{mount}/{group}/{name}"
            if not isinstance(src, dict) or len(src) != 1:
                errors.append(f"{where}: genau eine Quelle nötig")
                continue
            kind, ref = next(iter(src.items()))
            ok = {
                "onepassword": lambda: len(ref.split("/")) == 3 and all(ref.split("/")),
                "generate": lambda: ref == "hex32",
                "same": lambda: ref.count("/") == 1 and "same" not in groups.get(ref.split("/")[0], {}).get(ref.split("/")[1], {"same": 1}),
            }.get(kind, lambda: False)()
            if not ok:
                errors.append(f"{where}: ungültige Quelle")
for (stack, service), (group, extra) in GROUPS.items():
    svc = yaml.safe_load(open(f"stacks/{stack}/compose.yaml"))["services"][service]
    text = yaml.safe_dump({k: svc.get(k) for k in ("command", "environment")}, width=10**6)
    want = set(re.findall(r"/run/secrets/([a-z0-9-]+)", text)) | extra
    have = set(plan["nas"].get(group, {}))
    if want - have:
        errors.append(f"{stack}/{service}: fehlt in secrets.yaml, Gruppe {group}: {sorted(want - have)}")
    if have - want:
        errors.append(f"{stack}/{service}: liest niemand, Gruppe {group}: {sorted(have - want)}")
# Jeder Container, der Dateien vom Agent einbindet, muss oben stehen und genau seinen Ordner nutzen.
import glob
for f in glob.glob("stacks/*/compose.yaml"):
    stack = f.split("/")[1]
    if stack == "24-openbao":
        continue
    for service, svc in (yaml.safe_load(open(f)).get("services") or {}).items():
        for v in svc.get("volumes") or []:
            src = v if isinstance(v, str) else v.get("source", "")
            if not src.startswith("/mnt/fast/secrets"):
                continue
            group = GROUPS.get((stack, service), (None,))[0]
            if v != f"/mnt/fast/secrets/{group}:/run/secrets:ro":
                errors.append(f"{stack}/{service}: erwartet /mnt/fast/secrets/{group}:/run/secrets:ro, gefunden {v}")
if errors:
    print("\n".join("FAIL: " + e for e in errors))
    sys.exit(1)
print("ok")
PY
