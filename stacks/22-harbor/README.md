# 22-harbor — Zot (OCI-Registry)

Hier läuft **Zot** (ein Container, `compose.yaml` + `config/zot.json`), **nicht** Harbor. Der Ordnername
ist historisch und bleibt, weil die Arcane-Gitsync-App auf diesen Pfad zeigt (Projekt-Slug `registryzot`,
Container `registryzot-zot-1`). Umbenennen hieße: Arcane-App neu anlegen, sonst entsteht ein zweites Projekt.

- **Zweck:** private Registry für eigene Images (labor-konsole, labor-bootd, gmb-*). Kein Pull-Through-Cache
  (Docker Hub cached `23-registry-cache`).
- **Erreichbar:** `https://registry.lab.appsfab.org` (LAN, über Traefik) und NAS-lokal `127.0.0.1:5000`
  (der NAS-Host erreicht Traefik `.48` wegen macvlan-Hairpin nicht).
- **Daten:** `/mnt/data/harbor/zot`. **Extras:** UI, Suche, Trivy-CVE-Scan, scrub.
- **Zugang:** kein anonymer Zugriff (Ausnahmen: `library/labor-operator`, `library/cnpg-timescaledb` und `library/netzdemo-grid`, siehe unten). Menschen per Keycloak-SSO (UI) bzw. Zot-API-Key (CLI),
  Robots per htpasswd (`/mnt/fast/appdata/registry/htpasswd`, Original als 1Password-Dokument
  `homelab-zot-htpasswd`): `ci` = Push aus CI, `pull` = nur Lesen (NAS über Arcane-Registry-Credentials,
  k3s über `registries.yaml` im Cluster-Repo), `labor` = nur `library/netzdemo-*` lesen ([Labor-Cluster](#robot-labor-für-die-labor-cluster)).
- **Rechte prüfen:** `scripts/tests/zot-zugriff.sh` startet dieselbe Zot-Version mit `zot.json` und Wegwerf-Passwörtern und
  prüft, wer was lesen und pushen darf.
- **Monitoring:** blackbox-Probe `probe-registry` (`/v2/` → 401 = lebt).
- **Speicher-Grenze (Retention, 2026-12):** CI pusht bei jedem Merge ein neues Git-SHA-Tag, ohne Aufräumen
  wächst `data/harbor/zot` endlos (Ordner, kein Dataset, also keine Quota). `zot.json` → `storage.retention`
  behält pro Repo die **10 zuletzt gepushten Tags** plus jedes Tag, das in den **letzten 30 Tagen gepullt**
  wurde; der Rest und untagged Manifeste (nach 24 h) werden gelöscht, `gc` gibt die Blobs danach frei
  (alle 24 h). Ältere Tags sind aus Forgejo neu baubar. Was gelöscht wird, steht im Zot-Log
  (`module=retention`, `decision=delete`). Probelauf: `"dryRun": true`, dann nur loggen.

## Pflicht-Login für Lesen (seit 2026-11, #123)

`anonymousPolicy` ist leer: ohne Credentials antwortet Zot mit 401. Zwei Robot-User im htpasswd:
`ci` (read/create/update, Push) und `pull` (nur read, für NAS + Cluster).

Einmaliger Rollout (erledigt 2026-11-21; für einen Neuaufbau):

1. Passwort erzeugen und in 1Password ablegen: Item `homelab-zot`, Feld `pull-password`
   (`openssl rand -base64 24`).
2. User anhängen und Dokument in 1Password aktualisieren:
   ```sh
   htpasswd -nbB pull "$(op read op://AppsFab/homelab-zot/pull-password)" \
     | ssh truenas.server 'sudo tee -a /mnt/fast/appdata/registry/htpasswd >/dev/null'
   ```
   Zot liest das htpasswd beim Start → nach dem Merge Recreate (passiert durch den Deploy).
   Danach `homelab-zot-htpasswd` in 1Password durch die neue Datei ersetzen.
3. NAS-Pulls (`localhost:5000/library/labor-*`): In Arcane unter Settings → Container
   Registries **exakt** `localhost:5000` mit User `pull` anlegen (muss zum Image-Präfix in den Stacks passen, sonst
   findet Arcane keine Credentials; oder auf dem NAS `sudo docker login localhost:5000`).
4. Cluster (`christian/cluster`, k3s `registries.yaml`): unter `configs:` für
   `registry.lab.appsfab.org` `auth: {username: pull, password: ...}` setzen und auf die Nodes ausrollen
   (k3s neu starten).
5. Test vor dem Merge: `curl -u pull:… https://registry.lab.appsfab.org/v2/_catalog` → 200.
   Nach dem Merge: ohne `-u` → 401, und labor-konsole bzw. ein Pod mit Zot-Image lässt sich neu pullen.

Rollback: `"anonymousPolicy": ["read"]` zurück.

**Ausnahme (2026-12-16):** `library/labor-operator` ist anonym lesbar. Die Labor-Cluster (k0s, Baustein
`restore-test` aus `labor-katalog`) ziehen das Operator-Image ohne Credentials; das Image enthält nichts
Geheimes. Der Eintrag wiederholt die Policies von `**`, weil in Zot das längste passende Muster allein gilt.
Alle anderen Repos bleiben gesperrt. Rollback: Eintrag `library/labor-operator` entfernen.

**Ausnahme (2026-12-24):** `library/cnpg-timescaledb` ebenso. Die Postgres-Server der Klasse `timeseries` binden das Image als
Extension ein. Es enthält nur TimescaleDB aus den öffentlichen Debian-Paketen samt Lizenzen. Rollback: Eintrag entfernen.

**Ausnahme (2026-12-25):** `library/netzdemo-grid` ebenso. Der Baustein `grid` (Demo-App für Stromnetze) läuft auf den Labor-Clustern, die keine
Zugangsdaten für die Registry haben. Das Image enthält keine Secrets. Rollback: Eintrag `library/netzdemo-grid` entfernen.

## Robot `labor` für die Labor-Cluster

Die Labor-Cluster melden sich mit dem Robot `labor` an. Er liest nur `library/netzdemo-*`. Zugangsdaten: 1Password, Vault `Labor`, Eintrag
`registry-pull` → `bao-sync` → OpenBao `labor/registry-pull` → Mount des Aufbaus → Pull-Secret im Baustein `grid`.

Einrichten, **vor** dem Merge des Eintrags in `secrets.yaml` (sonst meldet `bao-sync` einen fehlenden Wert). Kein Befehl enthält das Passwort,
es steht also auch nicht in der Shell-History:

1. 1Password, Vault `Labor`: neuer Eintrag `registry-pull` mit den Feldern `username` (Wert `labor`) und `password` (dort erzeugen lassen, 32 Zeichen, ohne Sonderzeichen).
2. Robot anhängen. `op read` gibt das Passwort direkt an `htpasswd` weiter:
   ```sh
   op read --no-newline op://Labor/registry-pull/password | htpasswd -niB labor | sed '/^$/d' \
     | ssh truenas.server 'sudo tee -a /mnt/fast/appdata/registry/htpasswd >/dev/null'
   ```
   Vorher mit `ssh truenas.server "sudo cut -d: -f1 /mnt/fast/appdata/registry/htpasswd"` prüfen, dass es `labor` noch nicht gibt. Danach das
   Dokument `homelab-zot-htpasswd` in 1Password durch die neue Datei ersetzen.
3. Merge. Zot liest das htpasswd beim Start, der Deploy startet es neu.
4. Prüfen, erwartet ist 200:
   ```sh
   op read --no-newline op://Labor/registry-pull/password | sed 's/.*/user = "labor:&"/' \
     | curl -s -K - -o /dev/null -w '%{http_code}\n' https://registry.lab.appsfab.org/v2/library/netzdemo-grid/tags/list
   ```

Der Eintrag `library/netzdemo-*` wiederholt die Policies von `**`, weil in Zot das längste passende Muster allein gilt. Aus demselben Grund
nennt auch `library/netzdemo-grid` den Robot, solange es die Ausnahme gibt: Wer sich anmeldet, bekommt die anonymen Rechte nicht dazu.

## Web-UI-Login über Keycloak (OIDC, #124)

Die Zot-UI (`https://registry.lab.appsfab.org`) zeigt „Sign in with Keycloak“ statt nur des
Passwort-Formulars. Rechte kommen aus den Keycloak-Gruppen (Claim `groups`):
`lab-admins` → read/create/update/delete, `devs` → read. Benutzername = `preferred_username`.

- Keycloak-Client `zot` (Realm-JSON, kcc), Redirect `https://registry.lab.appsfab.org/zot/auth/callback/oidc`,
  Post-Logout `https://registry.lab.appsfab.org/login` (#127). Issuer `https://auth.appsfab.org/realms/AppsFab`.
- Secret: 1Password `homelab-zot` / Feld `oidc-client-secret` → über OpenBao als Datei im Container (Gruppe `zot`), für `keycloak`
  in der Gruppe `keycloak-config`. Der One-Shot `zot-oidc-creds` rendert daraus `/etc/zot/oidc/oidc.json` (Zot kann keine Env-Variablen in der Config).
- Server-seitige OIDC-Calls laufen über den Traefik-Netz-Alias `auth.appsfab.org` (kein Hairpin, kein Umweg übers Internet).
- CLI/CI (docker, k3s, Arcane) bleiben bei htpasswd (`ci`, `pull`). Persönliche CLI-Zugänge:
  nach dem OIDC-Login in der UI einen API-Key erzeugen (`apikey: true`) und mit
  `docker login -u <keycloak-user> -p <api-key> registry.lab.appsfab.org` nutzen.

Rollout-Reihenfolge für einen Neuaufbau (sonst brechen kcc und `zot-oidc-creds` ab):

1. `openssl rand -base64 32 | tr -d '/+=' ` → 1Password `homelab-zot`, Feld `oidc-client-secret`.
2. Warten, bis die Dateien für Zot und Keycloak da sind (`bao-sync`, höchstens 15 min).
3. Deploy keycloak (kcc legt Client `zot` an) und registryzot.
4. Test: UI → „Sign in with Keycloak“ → Repos sichtbar; `curl -u pull:… …/v2/_catalog` weiterhin 200.

Rollback: `openid`-Block aus `zot.json` entfernen (htpasswd-Login bleibt unverändert).
