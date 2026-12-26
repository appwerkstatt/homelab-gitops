# 24-openbao

| | |
|---|---|
| **Zweck** | Secret-Quelle für die Labor-Cluster und die NAS-Dienste. External Secrets Operator liest je Aufbau aus einem eigenen Mount `clusters/<entwurf>-<aufbau>` (ClusterSecretStore `labor`) |
| **Adresse** | `https://bao.lab.appsfab.org` (nur LAN, nicht im Cloudflare-Tunnel) |
| **Login** | UI per Keycloak-OIDC (Client `openbao`), nur Benutzer `christian`, Policy `labor-admin`. Kein Root-Token im Alltag. Maschinen: AppRole `backup` (nur Snapshot), `nas-agent` (liest `nas/` und `obs/`), `bao-sync` (schreibt `nas/` und `labor/`), `konsole` ([Zugänge je Aufbau](#zugange-je-aufbau)) |
| **Daten** | `fast/appdata/openbao` (Raft, ein Node `nas`), im Container unter `/openbao/file` |
| **Backup** | Nachts Raft-Snapshot nach `backup/dumps/openbao/` (Tier 1, damit auch Offsite). **Ohne den Unseal-Schlüssel wertlos** |
| **Quelle** | [`stacks/24-openbao/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/24-openbao) (`compose.yaml`, `config/config.hcl`) |

OpenBao 2.7.4, Image gepinnt mit Digest. Speicher `raft`, Seal `static`, TLS endet an Traefik (Port 8200 nur im Netz
`edge-openbao`). Speicherlimit 256 MiB (Betrieb ca. 100–200 MiB).

## Aufbau (einmalig)

Reihenfolge wie in [Neuen Stack anlegen](../betrieb/neuer-stack.md):

1. 1Password-Item `homelab-openbao` mit den Feldern `unseal-key` (`openssl rand -hex 32`, genau 64 Hex-Zeichen),
   `oidc-client-secret` (`openssl rand -hex 32`) und `backup-secret-id` (`uuidgen | tr 'A-Z' 'a-z'`) anlegen. Im Item
   `homelab-labor-konsole` das Feld `onepassword-token` anlegen.
2. Ordner anlegen, Besitzer ist der Container-Benutzer `openbao` (uid 100, gid 1000; im Image 2.7.4 auf dem NAS
   geprüft):
   ```sh
   mkdir -p /mnt/fast/appdata/openbao && chown 100:1000 /mnt/fast/appdata/openbao
   ```
   Nach einem Image-Update bei Rechtefehlern neu prüfen:
   `docker run --rm --entrypoint id quay.io/openbao/openbao:<version> openbao`.
3. Datei für das Backup: `homelab-openbao/backup-secret-id` (nur der Wert, eine Zeile) nach
   `/mnt/fast/appdata/_secrets/openbao-backup-secret-id`, `chmod 600`, Besitzer root.
4. Arcane: **traefik** (Netz `edge-openbao`), **keycloak** (Client `openbao`),
   dann neue Gitsync-App `openbao` auf `stacks/24-openbao`, Env nur `LAB_DOMAIN`. **Vorher** das Dataset
   `fast/secrets` anlegen ([Dateien für die NAS-Dienste](#dateien-fur-die-nas-dienste), Schritt 1) und auf dem Mac `scripts/secrets-openbao.sh` starten.
   Ohne den Ordner `_openbao` starten weder OpenBao noch `bao-agent` und `bao-sync` (sie legen ein tmpfs darüber). Arcane deployt jeden Merge
   auf `main` sofort: Eine Änderung, die hier eine neue Datei braucht, erst nach dem Skript mergen.
   Danach **observability** und **homepage**. Dann die [Dateien für die NAS-Dienste](#dateien-fur-die-nas-dienste) einrichten,
   erst danach **labor-konsole** und **labor-boot**.
5. Backup-Skript aufs NAS kopieren (`docs/nas-backup/backup-offsite.sh`).

Das Audit-Device `file` nach stdout (Loki) steht als Stanza `audit` in `config.hcl` (per API oder Self-Init
lässt es OpenBao seit 2.3.2 nicht anlegen). Beim ersten Start legt der Self-Init (`initialize "labor"`) an:
KV v2 unter `labor/`, Policies `labor-admin`, `raft-snapshot`, AppRole `backup`
(Role-ID fest `backup`, Secret-ID aus Datei per `custom-secret-id`), OIDC gegen Keycloak mit Role
`admin`. **Keycloak (Client `openbao`) muss vor dem ersten Start von OpenBao deployt und `auth.appsfab.org` aus
`edge-openbao` erreichbar sein:** Der Self-Init schreibt `auth/oidc/config` und holt dabei die Discovery-URL; sonst
scheitert er, und die Daten (`fast/appdata/openbao`) müssen geleert werden. Er läuft nur einmal; der Eintrag `labor/labor-probe` entsteht nicht dabei, `wert` kommt per `bao-sync` aus 1Password (Vault `Labor`).
Die Log-Warnungen „no recovery key found“, „cannot find peer“ und „ignoring duplicate configuration“ beim ersten Start
sind harmlos.

!!! warning "Stolperfalle: Volume nur unter `/openbao/file`"
    Das Image gibt nur `/openbao/file` dem Benutzer `openbao`. Ein Volume unter `/openbao/data` endet mit
    `failed to open bolt file: open /openbao/data/vault.db: permission denied`. Der Befehl ist nur `server`; der
    Entrypoint hängt `-config=/openbao/config` selbst an.

## Betrieb

```sh
docker exec openbao-openbao-1 bao status        # Projekt heißt "openbao", Container openbao-openbao-1
```

Startet das NAS neu, ist OpenBao sofort entsiegelt (Seal `static`, Schlüssel aus dem Dateimount `_openbao`), kein manuelles
Unseal. Health: `GET /v1/sys/health` (200 = initialisiert, entsiegelt, active); die Probe steht in
*Homelab · Dienste & Erreichbarkeit*.

Secrets für die Cluster pflegt Christian in der UI (Mount `labor`, KV v2) nach dem OIDC-Login.
ExternalSecrets lesen mit `dataFrom.extract` den Eintrag unter seinem Namen.

## Dateien für die NAS-Dienste

```mermaid
flowchart LR
  op[(1Password)] -->|bao-sync, alle 15 min| bao[(OpenBao<br/>nas/gruppe)]
  bao -->|bao-agent| f["/mnt/fast/secrets/gruppe/name"]
  f -->|/run/secrets| c[Container]
```

- **`config/secrets.yaml`** sagt je Wert, woher er kommt: `onepassword`, `generate` oder `same`. Eine Änderung dort wirkt
  beim nächsten Lauf, ohne Neustart.
- **`bao-sync`** gleicht nur in eine Richtung ab, schreibt nur bei Änderung und löscht nie. Fehlt ein Feld in 1Password,
  bleibt der alte Wert.
- **`bao-agent`** schreibt je Wert eine Datei, nur bei Änderung und atomar (`config/verteilen.sh`). Die Dateien bleiben liegen: Nach einem Neustart des NAS starten die Dienste
  auch ohne OpenBao.
- Ein Container bindet nur den Ordner seiner Gruppe ein, z. B. `/mnt/fast/secrets/labor-boot:/run/secrets:ro`.
- **War OpenBao länger aus, brauchen die Cluster danach etwa eine Viertelstunde** (gemessen am 2026-12-26 nach 17 Minuten Pause).
  So lange steht `secrets-openbao` auf „reconciling“ und was davon abhängt auf „waiting“. Laufen die Pods, ist nichts kaputt.
- **Werte, die ein Dienst nur beim Start liest, wirken erst nach seinem Neustart.** Das sind die meisten.
- Ein entfernter Eintrag bleibt als Datei und in OpenBao stehen und wird von Hand gelöscht: erst in OpenBao, dann die Datei.
  Einzelner Wert: in der UI eine neue Version ohne diesen Schlüssel anlegen. Ganze Gruppe: *Delete metadata and all
  versions*. Nur die neueste Version zu löschen reicht nicht, dann meldet `bao-agent` die Gruppe dauerhaft als fehlend.

**Einrichten (einmal, auf dem Mac, `op` angemeldet):**

1. Auf dem NAS: `midclt call pool.dataset.create '{"name": "fast/secrets"}'`. Keine Snapshot- oder Replikations-Aufgabe dafür.
2. `scripts/secrets-einrichten.sh`. Es fragt nach einem OpenBao-Token (UI → Benutzermenü → *Copy token*) und legt an, was fehlt.
3. Stack deployen, dann prüfen: `ls -R /mnt/fast/secrets` und `cat /mnt/fast/appdata/node-exporter/textfile/bao-sync.prom`
   (`missing_values` und `stale_files` müssen 0 sein; die zweite Zahl stimmt erst nach dem zweiten Lauf).

## Zugänge je Aufbau

Die Labor-Konsole legt für jeden Aufbau eigene Zugänge an und widerruft sie beim Abbau. `<name>` ist `<entwurf>-<aufbau>`,
z. B. `k0s-pi5-39`.

| Mount | Inhalt | schreibt | liest |
|---|---|---|---|
| `clusters/<name>` | Werte eines Aufbaus, ein eigener Mount | `konsole` | nur dieser Aufbau |
| `obs/<name>` | Monitoring-Token des Aufbaus | `konsole` | `nas-agent` |
| `konsole/` | was die Konsole für sich erzeugt | `konsole` | `konsole` |

- **AppRole `konsole`** (`policies/konsole.hcl`): verwaltet Mounts unter `clusters/` und Rollen `build-…`, liest `labor/`. Kein
  Recht auf `nas/`, Policies und andere Rollen. An einer Rolle darf sie nur `token_policies` (nur `build`), `token_ttl`, `token_max_ttl`,
  `secret_id_ttl` und `role_id` setzen, an einem Mount nur `type` (nur `kv`) und `options`. Jedes andere Feld gibt 403.
- **Policy `build`** (`policies/build.hcl.tmpl`): eine für alle Aufbauten. Die Role-ID setzt den Mount ein, ein Aufbau liest nur
  seinen eigenen.
- **Zugänge der Konsole** liegen in `/mnt/fast/secrets/_konsole/`: `openbao-secret-id` und `garage-admin-token`
  ([Garage](garage.md#admin-api-fur-die-labor-konsole)). Die Konsole bindet nur diesen Ordner ein und läuft als uid 10001,
  deshalb 0755 und 0444. `/mnt/fast/secrets` selbst bleibt 0700.

**Benutzerdatei von vmauth:** `bao-agent` schreibt `/mnt/fast/secrets/vmauth/auth` aus zwei Quellen (zweites Template in
`config/agent.hcl`):

- `nas/vmauth`: Lese-Token von n8n.
- `obs/<name>`: Felder `cluster`, `token` und beim Erneuern `previous`. Beide Tokens gelten, nur zum Schreiben und fest mit dem
  Label `cluster`. Änderungen kommen nach etwa einer Minute an, ohne Neustart von vmauth.

Ein unvollständiger Eintrag wird übersprungen, ein doppeltes Token steht nur einmal da: vmauth lehnt sonst die ganze Datei ab.
Fehlt `bao-agent` das Recht auf `obs/` (403), bleibt nur diese Datei stehen, die anderen Werte kommen weiter an.
`delete_version_after` darf an `obs/` nicht gesetzt sein: solche Einträge überspringt das Template.

**Bei einer Änderung an `config/agent.hcl` `AGENT_CONFIG_REV` im `compose.yaml` hochzählen**, sonst läuft der Agent mit der alten
weiter. Vor dem ersten Deploy von 20-observability prüfen, dass `vmauth/auth` da ist und den
Zugang von n8n enthält (`grep -c bearer_token` gibt mindestens 1). Ohne die Datei startet vmauth nicht.

Mounts, Policies, Rolle und Dateien legt `scripts/secrets-einrichten.sh` an. **Nach einer Änderung in `policies/` neu starten**,
sonst gilt der alte Stand.

## Unseal

`seal "static"` mit 32 Byte als 64 Hex-Zeichen in `/mnt/fast/secrets/_openbao/unseal-key`, `current_key_id` mit Datum
(`20261221-1`). Der Schlüssel liegt nur in 1Password und in dieser Datei (`scripts/secrets-openbao.sh`),
nie im Ordner `fast/appdata/openbao`. `fast/secrets` hat keine Snapshots und keine Replikation; `bao-agent` und `bao-sync` sehen den Ordner nicht.
Wer Raft-Daten und Schlüssel hat, liest alles. **Den Schlüssel nie neu erzeugen**: ohne ihn sind Daten und jeder
Snapshot unlesbar (siehe [Secrets](../sicherheit/secrets.md#secrets-die-man-nie-neu-erzeugt)).

## Backup und Restore

Nachts im Offsite-Skript: Login mit AppRole `backup` (Token 5 min, Policy `raft-snapshot`), `bao operator raft
snapshot save`, Ablage als `backup/dumps/openbao/openbao-<datum>.snap`, Aufbewahrung 14 Tage lokal wie die anderen
Dumps, Offsite über restic.

Restore:

!!! danger "Nur in eine Wegwerf-Instanz, Schlüssel vorher prüfen"
    Ein Restore mit dem falschen Unseal-Schlüssel wird von der API angenommen (204), danach bleibt die Instanz
    sealed und ist verloren (Spike S2).

1. Neuer, leerer Stack (eigener Projektname, eigenes Volume) mit **demselben** Unseal-Schlüssel.
2. `bao operator raft snapshot restore -force <datei>`.
3. Prüfen (Cluster-ID, `labor/` lesbar), erst dann die produktive Instanz ersetzen.

## Rotation

- **AppRole-Secret-ID** `backup`: neuen Wert erzeugen, in 1Password ändern, dann
  `scripts/secrets-openbao.sh --ersetzen backup-secret-id`. Der Self-Init läuft nur beim ersten Start; auf einer
  bestehenden Instanz die neue Secret-ID zusätzlich einmal per
  `bao write auth/approle/role/<role>/custom-secret-id secret_id=-` setzen und die alte per
  `.../secret-id-accessor/destroy` löschen. Die Backup-Datei auf dem NAS gleichzeitig ersetzen.
- **1Password-Token der Konsole**: neu erzeugen → 1Password → warten, bis die Datei neu ist
  (höchstens 17 min) → Abgleichen. Die Konsole liest es bei jeder Verwendung neu.
- **Zugänge eines Aufbaus** (OpenBao, S3, Monitoring): Knopf „Zugänge erneuern“ auf der Karte in der Labor-Konsole.
- **Werte in der Quelle**: ändern, ESO holt sie nach `refreshInterval`.
- **Secret-ID von `nas-agent`, `bao-sync` oder `konsole`**: `scripts/secrets-einrichten.sh --rotate <rolle>`.
- **Garage-Token der Konsole**: `scripts/secrets-einrichten.sh --rotate garage`.
- **Token von `nas-sync`** (1Password-Zugang von `bao-sync`): Service Account in 1Password löschen,
  `/mnt/fast/secrets/_bootstrap/onepassword-token` löschen, `scripts/secrets-einrichten.sh`, `bao-sync` neu starten.
- **OIDC-Client-Secret**: in 1Password ändern, `scripts/secrets-openbao.sh --ersetzen oidc-client-secret`, `KCC_REALM_REV` hochzählen, deployen, dann
  `auth/oidc/config` mit dem neuen Wert aktualisieren (der Self-Init überschreibt eine bestehende Instanz nicht).
- **Unseal-Schlüssel**: nur mit Key-Wechsel (`previous_key` in `config.hcl`), nie ersatzlos.

## Fehlersuche

| Symptom | Ursache |
|---|---|
| `permission denied` auf `vault.db` | Volume nicht unter `/openbao/file` oder Besitzer des Ordners nicht `100:1000` |
| Login per OIDC scheitert | Keycloak neu deployt? Alias `auth.appsfab.org` an `edge-openbao`? Benutzer ist nicht `christian` (`bound_claims`) |
| Instanz bleibt `sealed` | `_openbao/unseal-key` fehlt oder ist nicht der ursprüngliche |
| Probe rot, Status 503 | sealed oder nicht initialisiert; 429 = Standby (gibt es bei einem Node nicht) |
| Self-Init hat nichts angelegt | Daten waren schon vorhanden; ohne Daten (`fast/appdata/openbao` leeren) neu initialisieren, vor dem Gate unkritisch |
| `BaoSyncStale` | 1Password oder OpenBao nicht erreichbar, Token von `nas-sync` ungültig oder Tageslimit erreicht (`op service-account ratelimit`) |
| `BaoAgentFilesStale` | `bao-agent` steht oder darf nicht lesen: `docker logs openbao-bao-agent-1` |
| `vmauth/auth` fehlt nach einer Änderung an `agent.hcl` | `openbao-bao-agent-1` neu starten |
| `vmauth/auth` fehlt oder ist alt, im Log von `bao-agent` steht 403 auf `obs/metadata` | Policy `nas-agent` ist noch alt: `scripts/secrets-einrichten.sh`. Danach dauert es bis zu einer Minute |
