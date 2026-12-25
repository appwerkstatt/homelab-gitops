# Secrets (1Password)

**1Password, Vault `AppsFab`, ist die einzige Quelle der Wahrheit.** OpenBao holt die Werte von dort und legt sie als Dateien auf
das NAS. Im Repo und in der Arcane-Env steht kein Secret.

```mermaid
flowchart LR
  op[(1Password<br/>AppsFab)] -->|bao-sync, alle 15 min| bao[(OpenBao)]
  bao -->|bao-agent| f["/mnt/fast/secrets/gruppe/name"]
  f -->|/run/secrets| c[Container]
  repo[secrets.yaml<br/>nur Verweise] -.-> bao
```

## Bestandteile

- **[`secrets.yaml`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/24-openbao/config/secrets.yaml)** sagt je Datei, woher der Wert kommt.
  Betrieb: [OpenBao](../dienste/openbao.md#dateien-fur-die-nas-dienste).
- **[`.env.example`](https://github.com/appwerkstatt/homelab-gitops/blob/main/.env.example)** listet die unkritischen Variablen, die ein `compose.yaml` per `${VAR}` liest.
- **CI**: `scripts/check-env.sh` meldet fehlende Variablen, `scripts/tests/secrets-plan.sh` prüft, dass jeder Container genau die
  Dateien bekommt, die er liest, und dass kein Secret in `.env.example` steht.
- **Ausnahme OpenBao**: seine eigenen drei Secrets legt `scripts/secrets-openbao.sh` an.

## Abläufe

**Secret rotieren**: nur in 1Password ändern, höchstens 17 min auf die neue Datei warten, Dienst neu starten. Datenbank-Passwörter
zuerst in der Datenbank ändern (`ALTER USER`), Client-Secrets nach [Keycloak](../dienste/keycloak.md#realm-andern).

### Neues Secret

1. Feld in 1Password anlegen, Item `homelab-<dienst>`.
2. Zeile in `secrets.yaml`, Gruppe je Container, damit er nichts anderes sieht.
3. Im `compose.yaml` den Ordner nach `/run/secrets` einbinden. Kann das Image `*_FILE`, den Pfad setzen, sonst die Variable im
   Start-Befehl aus der Datei lesen und bei leerer Datei abbrechen (Muster: `stacks/14-plane/compose.yaml`).
4. Container in `scripts/tests/secrets-plan.sh` eintragen. Erst deployen, wenn die Datei da ist.

`docker exec` sieht Variablen aus dem Start-Befehl nicht.

## Datei-Secrets

Manche Dienste brauchen Dateien statt Variablen. Sie liegen auf dem NAS unter `fast/appdata/…` (`chmod 600`)
und als **Dokument** in 1Password; die Zuordnung steht unten in `.env.example`.

| Datei | Dienst |
|---|---|
| `cloudflared/credentials.json` | Tunnel |
| `registry/htpasswd` | Zot-Robots `ci`, `pull` |
| `forgejo/jwt/private.pem` | Forgejo |
| `_secrets/restic-b2.env` | Offsite-Backup |
| `_secrets/openbao-backup-secret-id` | Offsite-Backup (AppRole `backup` von OpenBao, nur eine Zeile mit dem Wert) |

## Secrets, die man nie neu erzeugt

| Secret | Folge bei Verlust oder Wechsel |
|---|---|
| `homelab-n8n/encryption-key` | alle gespeicherten n8n-Credentials unlesbar |
| `homelab-plane/secret-key` | Sitzungen weg, gespeicherte Login-Secrets in Plane unlesbar |
| `homelab-homebox/api-key-pepper` | alle Homebox-API-Keys ungültig (n8n-Credential *Homebox* neu anlegen) |
| restic-Passwort (`restic-b2.env`) | **Offsite-Backup nicht mehr lesbar** |
| `homelab-openbao/unseal-key` | OpenBao-Daten und jeder Snapshot unlesbar. Snapshot ohne diesen Schlüssel wertlos; Restore nur in eine Wegwerf-Instanz ([OpenBao](../dienste/openbao.md#backup-und-restore)) |
| Schlüssel des Pools `backup` | lokale Replika nicht entsperrbar (steckt im nächtlichen Konfig-Export) |

## Realm-Client-Secrets

Sie liegen in 1Password und kommen über OpenBao als Dateien zu Keycloak (Gruppe `keycloak-config`) und zum jeweiligen Dienst.
keycloak-config-cli setzt sie beim Reconcile in den Realm (`$(env:…)`). Fehlt eine Datei oder Variable,
bricht er ab und lässt den Realm, wie er ist.

!!! note "Geschichte"
    Bis 2026-11 gab es zusätzlich SOPS/age (`secrets.enc.env`). Die Datei war unvollständig und wurde von
    Arcane nie gelesen. Zwei Quellen führten zu Drift, deshalb wurde SOPS entfernt.
