#!/usr/bin/env python3
"""SMART-Überwachung der NAS-Platten. Läuft als root auf dem NAS; Einrichtung und Hintergrund: README.md daneben.

  metriken        SMART-Werte aller Platten als Textfile für node-exporter schreiben (Cron, alle 30 min)
  selbsttest      Selbsttest auf allen Platten starten: lang in der ersten Woche des Monats, sonst kurz (Cron, mittwochs)
  testalarm       erfundene defekte Platte "TESTPLATTE" melden; "testalarm aus" nimmt sie zurück
  einrichten      Cronjobs und TrueNAS-Alarmdienst Telegram anlegen, falls sie fehlen (idempotent)
"""
import datetime
import json
import os
import re
import subprocess
import sys
import time

TEXTFILE_DIR = os.environ.get("TEXTFILE_DIR", "/mnt/fast/appdata/node-exporter/textfile")
SECRETS_DIR = os.environ.get("SECRETS_DIR", "/mnt/fast/secrets/alertmanager")
INSTALL = "/mnt/fast/appdata/nas-smart/nas-smart.py"
P = "homelab_smart_"

# ATA-Attribute, deren Rohwert auf einer gesunden Platte 0 ist
ATA_ERRORS = {5: "reallocated", 187: "reported_uncorrect", 197: "pending", 198: "offline_uncorrectable"}


def out(*cmd):
    """stdout eines Befehls. Exit-Code egal: smartctl kodiert darin auch Plattenbefunde."""
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=120).stdout


def disks():
    devs = json.loads(out("lsblk", "-dnJ", "-o", "NAME,TYPE"))["blockdevices"]
    return [d["name"] for d in devs if d["type"] == "disk" and re.match(r"(sd[a-z]+|nvme\d+n\d+)$", d["name"])]


def pools():
    """{Platte: Pool} aus `zpool status -LP` (echte Pfade wie /dev/sda1 oder /dev/nvme0n1p3)."""
    res, pool = {}, ""
    for line in out("zpool", "status", "-LP").splitlines():
        if m := re.match(r"\s*pool: (\S+)", line):
            pool = m[1]
        elif m := re.match(r"\s+/dev/(nvme\d+n\d+|sd[a-z]+)", line):
            res[m[1]] = pool
    return res


def read_smart(disk):
    try:
        return json.loads(out("smartctl", "-x", "-j", f"/dev/{disk}"))
    except (ValueError, subprocess.TimeoutExpired):
        return {}


def selftests(d):
    """Einheitliche Liste (neueste zuerst): (art, bestanden|None, Betriebsstunden). None = abgebrochen oder läuft noch."""
    tests = []
    log = d.get("ata_smart_self_test_log", {})
    for t in (log.get("extended") or log.get("standard") or {}).get("table", []):
        kind = {1: "short", 2: "long"}.get(t["type"]["value"] & 0x7F)
        # Ergebnis steht im oberen Halbbyte. Nicht status.passed nehmen: smartctl setzt es auch bei laufendem Test (0xF) auf true.
        code = t["status"]["value"] >> 4
        if kind:
            tests.append((kind, True if code == 0 else False if 3 <= code <= 8 else None, t["lifetime_hours"]))
    for t in filter(None, d.get("nvme_self_test_log", {}).get("table", [])):   # leere Plätze sind null
        kind = {1: "short", 2: "long"}.get(t["self_test_code"]["value"])
        result = t["self_test_result"]["value"]
        if kind:
            tests.append((kind, True if result == 0 else False if result in (5, 6, 7) else None, t["power_on_hours"]))
    return tests


def supports_selftest(d):
    if "nvme_self_test_log" in d:   # liest smartctl nur, wenn die NVMe Selbsttests kann
        return True
    return d.get("ata_smart_data", {}).get("capabilities", {}).get("self_tests_supported", False)


def measure(d):
    """smartctl-JSON -> Liste (Metrik, Zusatz-Labels, Wert)."""
    m = []
    if "passed" in d.get("smart_status", {}):
        m.append(("passed", {}, int(d["smart_status"]["passed"])))
    for a in d.get("ata_smart_attributes", {}).get("table", []):
        if a["id"] in ATA_ERRORS:
            m.append(("errors", {"art": ATA_ERRORS[a["id"]]}, a["raw"]["value"]))
        elif a["id"] == 199:
            m.append(("crc_errors", {}, a["raw"]["value"]))
    if n := d.get("nvme_smart_health_information_log"):
        m.append(("errors", {"art": "media_errors"}, n["media_errors"]))
        m.append(("nvme_critical_warning", {}, n["critical_warning"]))
        m.append(("nvme_used_ratio", {}, n["percentage_used"] / 100))
    if (temp := d.get("temperature", {}).get("current")) is not None:
        m.append(("temperature_celsius", {}, temp))
    hours = d.get("power_on_time", {}).get("hours")
    if hours is not None:
        m.append(("power_on_hours", {}, hours))
    if hours is not None and supports_selftest(d):
        tests = selftests(d)
        done = [t for t in tests if t[1] is not None]
        m.append(("selftest_failed", {}, int(bool(done) and not done[0][1])))
        for kind in ("short", "long"):
            # Ein langer Test deckt den kurzen mit ab. ATA speichert die Stunde mit 16 Bit, daher modulo.
            # Nie getestet = so alt wie die Platte.
            age = next(((hours - h) % 65536 for k, ok, h in tests if ok and k in (kind, "long")), hours)
            m.append(("selftest_age_hours", {"art": kind}, age))
    return m


def fmt(name, labels, value):
    pairs = []
    for k, v in labels.items():
        v = str(v).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")
        pairs.append(f'{k}="{v}"')
    return f"{P}{name}{{{','.join(pairs)}}} {value}" if pairs else f"{P}{name} {value}"


def write(filename, rows):
    # node-exporter verlangt, dass alle Zeilen einer Metrik zusammenstehen
    text = ""
    for name in sorted({r[0] for r in rows}):
        text += f"# TYPE {P}{name} gauge\n" + "".join(fmt(*r) + "\n" for r in rows if r[0] == name)
    tmp = os.path.join(TEXTFILE_DIR, f".{filename}.tmp")
    with open(tmp, "w") as f:
        f.write(text)
    os.chmod(tmp, 0o644)   # node-exporter läuft als nobody
    os.replace(tmp, os.path.join(TEXTFILE_DIR, filename))


def metriken():
    pool_of, rows = pools(), []
    for disk in disks():
        d = read_smart(disk)
        labels = {"disk": disk, "modell": d.get("model_name", "?"), "seriennummer": d.get("serial_number", "?"),
                  "pool": pool_of.get(disk, "keiner")}
        try:
            values = measure(d)
        except (KeyError, TypeError) as e:   # eine unerwartete Platte darf die anderen nicht verdecken
            print(f"{disk}: SMART-Ausgabe nicht lesbar: {e!r}", file=sys.stderr)
            values = []
        rows.append(("read_ok", labels, int(any(v[0] in ("passed", "nvme_critical_warning") for v in values))))
        rows += [(name, {**labels, **extra}, value) for name, extra, value in values]
    rows.append(("last_run_timestamp_seconds", {}, int(time.time())))
    write("smart.prom", rows)


def selbsttest(today=None):
    kind = "long" if (today or datetime.date.today()).day <= 7 else "short"
    for disk in disks():
        if supports_selftest(read_smart(disk)):
            print(f"{disk}: {kind}")
            # läuft schon ein Test, lehnt smartctl ab; ein ausbleibender Test fällt über SmartSelftestOverdue auf
            subprocess.run(["smartctl", "-t", kind, f"/dev/{disk}"], stdout=subprocess.DEVNULL, timeout=120)


def testalarm(aus=False):
    if aus:
        path = os.path.join(TEXTFILE_DIR, "smart-test.prom")
        if os.path.exists(path):
            os.remove(path)
        return
    write("smart-test.prom", [("errors", {"disk": "TESTPLATTE", "modell": "Probealarm, keine echte Platte",
                                          "seriennummer": "TEST", "pool": "keiner", "art": "pending"}, 1)])


def einrichten():
    from truenas_api_client import Client   # gibt es nur auf dem NAS
    with Client() as c:
        for cmd, desc, minute, hour, dow in (
            ("metriken", "nas-smart: SMART-Metriken (homelab-gitops docs/nas-smart)", "*/30", "*", "*"),
            ("selbsttest", "nas-smart: SMART-Selbsttests (homelab-gitops docs/nas-smart)", "0", "5", "3"),
        ):
            if c.call("cronjob.query", [["description", "=", desc]]):
                print("vorhanden:", desc)
                continue
            c.call("cronjob.create", {
                "user": "root", "command": f"/usr/bin/python3 -I {INSTALL} {cmd}", "description": desc, "enabled": True,
                "stdout": True, "stderr": False,   # True = Ausgabe unterdrücken
                "schedule": {"minute": minute, "hour": hour, "dom": "*", "month": "*", "dow": dow}})
            print("angelegt:", desc)

        if any(s["attributes"]["type"] == "Telegram" for s in c.call("alertservice.query")):
            print("vorhanden: TrueNAS-Alarmdienst Telegram")
            return
        secret = lambda n: open(os.path.join(SECRETS_DIR, n)).read().strip()
        service = {"name": "Telegram", "level": "WARNING", "enabled": True, "attributes": {
            "type": "Telegram", "bot_token": secret("telegram-bot-token"), "chat_ids": [int(secret("telegram-chat-id"))]}}
        if not c.call("alertservice.test", service):
            sys.exit("TrueNAS konnte die Testnachricht nicht an Telegram senden, Alarmdienst nicht angelegt")
        c.call("alertservice.create", service)
        print("angelegt: TrueNAS-Alarmdienst Telegram (Testnachricht verschickt)")


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["metriken"]: metriken()
        case ["selbsttest"]: selbsttest()
        case ["testalarm"]: testalarm()
        case ["testalarm", "aus"]: testalarm(aus=True)
        case ["einrichten"]: einrichten()
        case _: sys.exit(__doc__)
