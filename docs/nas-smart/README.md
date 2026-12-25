# Plattenüberwachung (SMART)

Ziel: eine Telegram-Nachricht, **bevor** eine Platte ausfällt. `ZpoolUnhealthy` feuert erst, wenn ein Pool schon degradiert
ist. Bei `backup` und `boot-pool` ist das zu spät, denn beide haben nur eine Platte.

[`nas-smart.py`](https://github.com/appwerkstatt/homelab-gitops/blob/main/docs/nas-smart/nas-smart.py) läuft per
TrueNAS-Cron auf dem NAS:

| Cronjob | Wann | Was |
|---|---|---|
| `nas-smart: SMART-Metriken` | alle 30 min | schreibt `smart.prom` für node-exporter, daraus feuern die `Smart*`-Regeln ([Alarme](../monitoring/alerts.md)) |
| `nas-smart: SMART-Selbsttests` | mittwochs 05:00 | erste Woche des Monats langer Test, sonst kurzer, auf allen Platten, die es können |

Lange Tests laufen Stunden im Hintergrund und weichen normalen Zugriffen aus. Mittwoch, weil Scrubs sonntags laufen.

## Warum nicht TrueNAS allein

TrueNAS 25.10 plant keine Selbsttests mehr und fragt SMART alle 90 min selbst ab, wertet aber wenig davon aus (geprüft im
Quellcode von 25.10.3, `alert/source/smart.py`):

- SATA: nur Attribut 187 (Reported Uncorrect), das die WD- und die Hitachi-Platte gar nicht haben. Reallocated,
  Pending, Offline-Uncorrectable und der SMART-Gesamtstatus fehlen.
- SATA-Selbsttests: gesucht wird unter `ata_smart_self_test_log.table`, smartctl schreibt sie eine Ebene tiefer
  (`extended.table`). Ein Fehlschlag wird deshalb vermutlich nicht erkannt.
- NVMe: nur Selbsttests, weder Verschleiß noch Media Errors noch Critical Warning.

## Ausrollen

Auf dem **Mac** (im Repo), auch nach jeder Änderung am Skript:

```bash
scp docs/nas-smart/nas-smart.py truenas.server:/tmp/
ssh truenas.server 'sudo install -d -m 700 /mnt/fast/appdata/nas-smart && sudo install -m 700 /tmp/nas-smart.py /mnt/fast/appdata/nas-smart/ && sudo /mnt/fast/appdata/nas-smart/nas-smart.py metriken && sudo /mnt/fast/appdata/nas-smart/nas-smart.py einrichten'
```

`einrichten` legt die Cronjobs und den TrueNAS-Alarmdienst Telegram an, falls sie fehlen. Bot-Token und Chat-ID liest es
aus `/mnt/fast/secrets/alertmanager` ([OpenBao](../dienste/openbao.md)). Beim Anlegen verschickt TrueNAS eine Testnachricht.

## Probealarm

Meldet eine erfundene defekte Platte `TESTPLATTE` über den ganzen Weg (Textfile → vmalert → Alertmanager → Telegram). Nach
wenigen Minuten kommt `SmartDiskErrors`, nach dem Ausschalten die Entwarnung:

```bash
sudo /mnt/fast/appdata/nas-smart/nas-smart.py testalarm
sudo /mnt/fast/appdata/nas-smart/nas-smart.py testalarm aus
```

## Wenn ein Alarm kommt

1. Welche Platte? Die Nachricht nennt Modell, Seriennummer und Pool. `sda`/`sdb` können nach einem Neustart tauschen, die
   Seriennummer auf dem Aufkleber nicht.
2. `sudo smartctl -a /dev/<platte>` und `sudo zpool status -v` ansehen.
3. **`data` oder `fast` (Spiegel):** Platte in TrueNAS unter *Storage → Manage Devices* ersetzen, der Pool läuft weiter.
4. **`backup` (eine Platte):** sofort prüfen, ob das Offsite-Backup aktuell ist. Time Machine liegt nur hier.
5. **`boot-pool` (eine Platte):** Konfig-Export sichern, TrueNAS neu installieren, Export einspielen
   ([Neuaufbau](../betrieb/neuaufbau.md)).

Bleibt eine Platte mit wenigen, stabilen Fehlern vorerst drin, den Alarm mit `amtool` für diese `disk`
[stummschalten](../monitoring/alerts.md#stummschalten); `SmartDiskErrorsGrowing` meldet sich weiter, wenn es mehr werden.
