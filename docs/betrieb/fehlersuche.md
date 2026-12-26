# Fehlersuche

Bekannte Probleme aus dem Betrieb, jeweils mit Ursache und Lösung.

## Erst mal schauen

1. Telegram: welcher Alarm, was sagt der Alert-Erklärer?
2. Grafana *Homelab · Übersicht* → *Dienste & Erreichbarkeit* → *Logs* (Filter auf den Container).
3. Arcane: läuft der Stack, gab es einen Deploy-Fehler?
4. Zuletzt gemergte PRs (Renovate!) im Tagesbericht oder auf GitHub.

## Doppelte Container

**Symptom**: Login klappt nur manchmal, `authentication_expired` oder fehlendes CSRF-Cookie, 403 auf `home.lab`.
**Ursache**: Ein verwaister Container aus einem alten Arcane-Projekt hat dieselben Traefik-Labels. Traefik verteilt
abwechselnd, Docker-DNS löst auf den falschen auf.
**Lösung**: `docker ps --format '{{.Names}} {{.Label "com.docker.compose.project"}}'` nach Dubletten durchsehen,
den alten Container in Arcane entfernen. Nach jedem Umzug eines Stacks prüfen.

## Hairpin: NAS erreicht `*.lab` nicht

**Symptom**: `curl https://registry.lab.appsfab.org` vom NAS hängt.
**Ursache**: macvlan, der Host kann `.48` nicht erreichen ([Netzwerk](../architektur/netzwerk.md#traefik-auf-eigener-ip-macvlan)).
**Lösung**: vom NAS `127.0.0.1:5000` (Zot) bzw. `:5001` (Cache) nehmen oder aus einem Container testen.

## Alle `*.lab`-Seiten laden ewig und brechen ab

**Symptom**: Safari meldet „server unexpectedly dropped the connection“, `curl` zeigt `000` ohne TCP-Verbindung. Alle Container
laufen, der Cloudflare-Tunnel geht weiter. Vorfall 2026-12-25 nach einem NAS-Update mit Neustart.
**Ursache**: Traefik hängt an vielen Netzen, und seine Standardroute zeigt auf eine Docker-Bridge statt auf `192.168.80.1`.
Antworten in andere VLANs gehen dann den falschen Weg.
**Prüfen**: In der TrueNAS-Shell muss die erste Zeile `default via 192.168.80.1` lauten:
`sudo nsenter -t $(sudo docker inspect -f '{{.State.Pid}}' $(sudo docker ps -q --filter name=traefik-traefik)) -n ip route`
**Lösung**: `gw_priority: 1` am Netz `vlan80` und `net.ipv6.conf.all.disable_ipv6` in `00-traefik` legen die Route zusammen
fest. `gw_priority` allein reicht nicht: Docker vor 29.4.1 bevorzugt jedes Netz mit IPv4 und IPv6, und TrueNAS gibt allen
Bridges IPv6 ([moby #51999](https://github.com/moby/moby/issues/51999)). Sofort, bis zum nächsten Start von Traefik:
denselben `nsenter`-Befehl mit `ip route replace default via 192.168.80.1 dev <Interface mit 192.168.80.48>`.

## Änderung an einer Config-Datei wirkt nicht

**Ursache**: Arcane deployt nur bei Änderungen am `compose.yaml`; manche Dienste lesen Dateien nur beim Start.
**Lösung**: `KCC_REALM_REV` (Keycloak-Realm) bzw. `CF_INGRESS_REV` (Tunnel) hochzählen; Grafana-Provisioning:
Grafana neu starten. Grafana 13 zeigt neue Ordner in der Ordneransicht manchmal verspätet, Seite neu laden.

## Tunnel-Host liefert 404

**Ursache**: cloudflared läuft noch mit alten Ingress-Regeln, oder der Ziel-Router fehlt.
**Lösung**: `CF_INGRESS_REV` geprüft? Traefik-Router für genau diesen Host und Pfad vorhanden?

## OIDC-Login eines Dienstes bricht nach Deploy

**Ursache**: Realm und Dienst haben verschiedene Client-Secrets, meist nach einem Wechsel in 1Password ohne neuen Lauf von kcc.
Oder kcc brach ab: `docker logs keycloak-keycloak-config-cli-1` („Cannot resolve variable“ = Zeile im Start-Befehl fehlt).
**Lösung**: Fehlende Zeile im `compose.yaml` von `02-keycloak` ergänzen, `KCC_REALM_REV` hochzählen, deployen. Bei `invalid_scope`: `groups` aus den
angefragten Scopes entfernen. Bei „Invalid redirect_uri“: Callback im Realm-Client ergänzen.

## Nächtlicher Job bricht ab

**Ursache**: Um 04:00 startet TrueNAS `middlewared` neu. Die Replikation hing so ab 2026-11-08 fest.
**Lösung**: nichts um 04:00 planen. Replikation läuft deshalb um 04:30.

## SSH vom Mac zum NAS hängt

**Symptom**: Timeout bei SSH, Ping und HTTPS gehen. Am 2026-11-22 kam das von selbst wieder.
**Vermutung**: UniFi-IPS (Threat Management) hat den Mac kurz geblockt.
**Prüfen**: auf dem NAS `sudo tcpdump -ni enp3s0 port 22`; in UniFi *Insights → Threat Management* nach der
Mac-IP suchen. Für SSH immer `192.168.80.50` nehmen ([Netzwerk](../architektur/netzwerk.md)).

## Container wird OOM-gekillt

**Ursache**: `mem_limit` zu knapp (Beispiele: paperless-ai beim Embedding, Grafana, Homepage).
**Lösung**: im Dashboard *Container & Stacks* RAM gegen Limit ansehen, Limit im `compose.yaml` begründet anheben.

## Postgres startet nach Update nicht

**Ursache**: Major-Sprung (z. B. 17 → 18) braucht `pg_upgrade`, ein Tag-Tausch reicht nicht.
**Lösung**: Image auf die alte Major zurück (Revert-PR). Renovate macht Postgres-Majors bewusst nicht.

## Renovate legt keine PRs mehr an

**Symptom**: Updates stehen tagelang im Dependency-Dashboard unter *Awaiting Schedule* oder ganz ohne PR, Häkchen
im Dashboard wirken nicht. Im Log des `renovate`-Workflows steht `Repository has changed during renovation -
aborting` und `"result": "repository-changed"`.
**Ursache**: Renovate bricht den ganzen Lauf beim ersten Branch ab, dessen Status-Check (z. B.
`renovate/stability-days`) es nicht setzen darf. Danach kommt es weder zu weiteren Branches noch zum Dashboard.
Vorfall 2026-11-23 bis 11-27: Branch `renovate/pin-dependencies` hing so fest. Zusätzlich lag das Zeitfenster
2–6 Uhr außerhalb der Zeit, zu der GitHub den Cron wirklich startete (10–13 Uhr UTC).
**Lösung**: Lauf mit `log_level: debug` starten und nach `Caught error` suchen. Status-Checks entweder per
`statusCheckNames` abschalten oder der GitHub-App *Commit statuses: Read and write* geben. Kein `schedule` in
`renovate.json` wieder einführen, das zum Cron nicht passt.

## Mac Studio nach Stromausfall nicht erreichbar

**Ursache**: FileVault wartet auf das Passwort; LaunchDaemon und LM Studio starten erst danach.
**Lösung**: am Mac anmelden. Details im [Mac-Studio-Runbook](../mac-studio-llm.md).

## Wer steckt hinter einem Login-Fehler von außen?

Keycloak und Forgejo sehen jeden Zugriff über den Cloudflare-Tunnel nur als `172.31.253.3` (cloudflared). Die echte
Client-IP steht im Traefik-Access-Log, das nur für den Tunnel-Entrypoint läuft. In Grafana → Explore → Loki:

```logql
{compose_service="traefik"} | json | RequestHost=~"(auth|git|hooks).appsfab.org"
  | line_format "{{.StartUTC}} {{.request_Cf_Connecting_Ip}} {{.request_Cf_Ipcountry}} {{.RequestMethod}} {{.RequestHost}}{{.RequestPath}} {{.DownstreamStatus}}"
```

Zeitstempel mit dem `LOGIN_ERROR` in `{compose_service="keycloak"}` abgleichen. Achtung: Keycloak und Forgejo loggen in
CET, `StartUTC` ist UTC. Typischer harmloser Fall: Web-Scanner (`/.env`, `/.git/config`, `/swagger`) laufen über
git.appsfab.org in den Keycloak-Login und erzeugen eine Serie `expired_code` (Vorfall 2026-12-20).

