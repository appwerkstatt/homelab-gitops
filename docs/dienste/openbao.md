# 24-openbao

| | |
|---|---|
| **Zweck** | Secret-Quelle für die Labor-Cluster: External Secrets Operator liest per AppRole aus dem KV-Mount `labor/` (ClusterSecretStore `labor`) |
| **Adresse** | `https://bao.lab.appsfab.org` (nur LAN, nicht im Cloudflare-Tunnel) |
| **Login** | UI per Keycloak-OIDC (Client `openbao`), nur Benutzer `christian`, Policy `labor-admin`. Kein Root-Token im Alltag. Maschinen: AppRole `labor-cluster` (lesen) und `backup` (nur Snapshot) |
| **Daten** | `fast/appdata/openbao` (Raft, ein Node `nas`), im Container unter `/openbao/file` |
| **Backup** | Nachts Raft-Snapshot nach `backup/dumps/openbao/` (Tier 1, damit auch Offsite). **Ohne den Unseal-Schlüssel wertlos** |
| **Quelle** | [`stacks/24-openbao/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/24-openbao) (`compose.yaml`, `config/config.hcl`) |

OpenBao 2.7.4, Image gepinnt mit Digest. Speicher `raft`, Seal `static`, TLS endet an Traefik (Port 8200 nur im Netz
`edge-openbao`). Speicherlimit 256 MiB (Betrieb ca. 100–200 MiB).

## Aufbau (einmalig)

Reihenfolge wie in [Neuen Stack anlegen](../betrieb/neuer-stack.md):

1. 1Password-Item `homelab-openbao` mit den Feldern `unseal-key` (`openssl rand -hex 32`, genau 64 Hex-Zeichen),
   `oidc-client-secret` (`openssl rand -hex 32`) und `backup-secret-id` (`uuidgen | tr 'A-Z' 'a-z'`) anlegen. Im Item
   `homelab-labor-konsole` die Felder `openbao-secret-id` (`uuidgen | tr 'A-Z' 'a-z'`) und `onepassword-token` anlegen.
2. Ordner anlegen, Besitzer ist der Container-Benutzer `openbao` (uid 100, gid 1000; im Image 2.7.4 auf dem NAS
   geprüft):
   ```sh
   mkdir -p /mnt/fast/appdata/openbao && chown 100:1000 /mnt/fast/appdata/openbao
   ```
   Nach einem Image-Update bei Rechtefehlern neu prüfen:
   `docker run --rm --entrypoint id quay.io/openbao/openbao:<version> openbao`.
3. Datei für das Backup: `homelab-openbao/backup-secret-id` (nur der Wert, eine Zeile) nach
   `/mnt/fast/appdata/_secrets/openbao-backup-secret-id`, `chmod 600`, Besitzer root.
4. Arcane: **traefik** (Netz `edge-openbao`), **keycloak** (Client `openbao`, Env mit `OPENBAO_OIDC_CLIENT_SECRET`),
   dann neue Gitsync-App `openbao` auf `stacks/24-openbao`, Env per `scripts/render-env.sh openbao`, deployen.
   Danach **observability** und **homepage**. Die Konsole (`render-env labor-konsole`) wird nicht während eines
   laufenden Aufbaus neu ausgerollt.
5. Backup-Skript aufs NAS kopieren (`docs/nas-backup/backup-offsite.sh`).

Das Audit-Device `file` nach stdout (Loki) steht als Stanza `audit` in `config.hcl` (per API oder Self-Init
lässt es OpenBao seit 2.3.2 nicht anlegen). Beim ersten Start legt der Self-Init (`initialize "labor"`) an:
KV v2 unter `labor/`, Policies `labor-lesen`, `labor-admin`, `raft-snapshot`, AppRole `labor-cluster` und `backup`
(Role-ID fest `labor-cluster` bzw. `backup`, Secret-ID aus Datei per `custom-secret-id`), OIDC gegen Keycloak mit Role
`admin`. **Keycloak (Client `openbao`) muss vor dem ersten Start von OpenBao deployt und `auth.appsfab.org` aus
`edge-openbao` erreichbar sein:** Der Self-Init schreibt `auth/oidc/config` und holt dabei die Discovery-URL; sonst
scheitert er, und die Daten (`fast/appdata/openbao`) müssen geleert werden. Er läuft nur einmal; der Eintrag `labor/labor-probe` entsteht nicht dabei, den legt Christian im Gate an.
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

Startet das NAS neu, ist OpenBao sofort entsiegelt (Seal `static`, Schlüssel aus dem Compose-Secret), kein manuelles
Unseal. Health: `GET /v1/sys/health` (200 = initialisiert, entsiegelt, active); die Probe steht in
*Homelab · Dienste & Erreichbarkeit*.

Secrets für die Cluster pflegt Christian in der UI (Mount `labor`, KV v2) nach dem OIDC-Login.
ExternalSecrets lesen mit `dataFrom.extract` den Eintrag unter seinem Namen.

## Unseal

`seal "static"` mit 32 Byte als 64 Hex-Zeichen in `OPENBAO_UNSEAL_KEY`, `current_key_id` mit Datum
(`20261221-1`). Der Schlüssel liegt nur in 1Password und in der Arcane-Env, nie im Ordner `fast/appdata/openbao`.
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

- **AppRole-Secret-ID** (`labor-cluster`, `backup`): neuen Wert erzeugen, in 1Password ändern, `render-env` für
  `openbao` (und `labor-konsole`) neu setzen, Stack neu deployen. Der Self-Init läuft nur beim ersten Start; auf einer
  bestehenden Instanz die neue Secret-ID zusätzlich einmal per
  `bao write auth/approle/role/<role>/custom-secret-id secret_id=-` setzen und die alte per
  `.../secret-id-accessor/destroy` löschen. Die Backup-Datei auf dem NAS gleichzeitig ersetzen.
- **1Password-Token und OpenBao-Secret-ID der Konsole**: neu erzeugen → 1Password → `render-env labor-konsole` →
  Arcane → Redeploy → Abgleichen. Kein Rollout der Konsole während eines laufenden Aufbaus.
- **Werte in der Quelle**: ändern, ESO holt sie nach `refreshInterval`.
- **OIDC-Client-Secret**: in 1Password ändern, Env von `keycloak` und `openbao` neu setzen, beide deployen, dann
  `auth/oidc/config` mit dem neuen Wert aktualisieren (der Self-Init überschreibt eine bestehende Instanz nicht).
- **Unseal-Schlüssel**: nur mit Key-Wechsel (`previous_key` in `config.hcl`), nie ersatzlos.

## Fehlersuche

| Symptom | Ursache |
|---|---|
| `permission denied` auf `vault.db` | Volume nicht unter `/openbao/file` oder Besitzer des Ordners nicht `100:1000` |
| Login per OIDC scheitert | Keycloak neu deployt? Alias `auth.appsfab.org` an `edge-openbao`? Benutzer ist nicht `christian` (`bound_claims`) |
| Instanz bleibt `sealed` | Unseal-Schlüssel in der Env fehlt oder ist nicht der ursprüngliche |
| Probe rot, Status 503 | sealed oder nicht initialisiert; 429 = Standby (gibt es bei einem Node nicht) |
| Self-Init hat nichts angelegt | Daten waren schon vorhanden; ohne Daten (`fast/appdata/openbao` leeren) neu initialisieren, vor dem Gate unkritisch |
