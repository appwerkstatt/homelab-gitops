# Konzept: Homepage für den konfigurierbaren Cluster

Status: **Konzept**, Stufe 1 umgesetzt. Stand: 2026-12-10.

## Ausgangslage

Der Pi-Cluster ist kein fester Aufbau mehr. Über das Bedienfeld der [Labor-Konsole](../dienste/labor-konsole.md)
wird pro Pi eine Basis (RPi OS Lite oder Talos) und eine Distribution (k0s oder Talos) gewählt
(`stacks/31-labor-konsole/profiles.yaml`). Welche Komponenten (ArgoCD, Longhorn, Demo-Apps …) danach laufen,
hängt vom jeweiligen Aufbau ab, und oft läuft gar kein Cluster.

Feste Kacheln wie früher (ArgoCD, Longhorn unter `*.k8s.cluster`) passen dazu nicht: Sie zeigen auf Dienste,
die es gerade nicht gibt, und jeder Umbau bräuchte einen PR an der Homepage.

## Grundsatz

**Die Homepage beschreibt nur das Feste, der Cluster beschreibt sich selbst.**

- Fest ist das Pi-Labor auf dem NAS: Labor-Konsole, Netboot, Registry, S3. Das bleibt Config-as-Code in
  `stacks/40-homepage/config/services.yaml`.
- Was im Cluster läuft, meldet der Cluster selbst über Kubernetes-Annotationen. Homepage liest sie per
  Service-Discovery (`gethomepage.dev/*` an Ingress, IngressRoute oder HTTPRoute). Ein neuer Aufbau mit anderen
  Komponenten erscheint damit ohne PR im Homelab-Repo.
- Die Familienseite (`home.lab`) zeigt nichts vom Cluster.

## Stufen

### Stufe 1: Pi-Labor statt fester Cluster-Kacheln (umgesetzt)

Die Gruppe **Pi-Labor** auf `admin.lab` enthält die Labor-Konsole als Einstieg (Register, Bedienfeld,
Ereignis-Log). Die Kacheln ArgoCD und Longhorn sind weg.

### Stufe 2: Status aus der Labor-Konsole (gewählt 2026-12-10, als Nächstes)

Die Konsole weiß, welches Profil gerade auf welchem Pi läuft. Eine kleine, nur lesende JSON-Schnittstelle
(z. B. `GET /api/status`: Distribution + Version, Pis gesamt/online/übernommen, offene Abweichungen) mit
eigenem Lese-Token genügt für ein `customapi`-Widget an der Kachel Labor-Konsole.

- Braucht eine Änderung im Code-Repo `christian/labor-konsole` (Forgejo).

Vorschlag für die Schnittstelle:

```http
GET /api/status
Authorization: Bearer <KONSOLE_STATUS_TOKEN>
```

```json
{
  "cluster": {"profil": "k0s", "version": "v1.36.4+k0s.1", "zustand": "aus"},
  "pis": {"gesamt": 8, "online": 6, "uebernommen": 4},
  "abweichungen": 1,
  "unifi": true,
  "stand": "2026-12-10T12:00:00Z"
}
```

- `zustand`: `aus` (kein Pi mit Profil), `baut` (Installation läuft), `laeuft`, `gestoert`.
- Nur lesend, keine Seriennummern, MACs oder Secrets. Eigenes Token (`KONSOLE_STATUS_TOKEN_FILE`, Compose-Secret wie
  die anderen), nicht das `internal-token` von bootd und kein Keycloak-Login, damit Homepage ohne Browser-Sitzung abfragen kann.
- Traefik-Router bleibt wie er ist (`/api/status` liegt nicht unter `/internal`).
- Homepage-Seite (in diesem Repo, sobald das Image die API hat): `customapi`-Widget an der Kachel Labor-Konsole mit
  Feldern Cluster (`cluster.profil` + `cluster.zustand`), Pis online (`pis.online`/`pis.gesamt`), Abweichungen;
  `HOMEPAGE_VAR_KONSOLE_TOKEN` in `homepage-admin`, `.env.example` und 1Password `homelab-homepage` und
  `homelab-labor-konsole` (gleicher Wert).
- Token als `HOMEPAGE_VAR_KONSOLE_TOKEN` (1Password `homelab-homepage`), Aufruf über den Alias `konsole.lab`
  in `edge-home`, der schon existiert.

### Stufe 3: Cluster-Seite mit Service-Discovery

Eine **dritte Homepage-Instanz** `cluster.lab.appsfab.org` (hinter `sso-admin@docker`) mit
`kubernetes.yaml` im Modus `default` und einer Kubeconfig für einen nur lesenden ServiceAccount
(`get/list/watch` auf nodes, pods, ingresses, ingressroutes, httproutes; dazu metrics-server).

- Kopfzeile: Widget `kubernetes` (Nodes, CPU, RAM).
- Dienste: alles, was im Cluster `gethomepage.dev/enabled: "true"` trägt. Die Cluster-Manifeste setzen dazu
  `gethomepage.dev/group`, `/name`, `/icon`, `/description` und `gethomepage.dev/instance: cluster`.
- `admin.lab` verlinkt die Seite aus der Gruppe Pi-Labor.

**Warum eine eigene Instanz statt `admin.lab`:** Discovery-Annotationen sind laut Homepage-Doku vollwertige
Homepage-Konfiguration. Wer im Cluster eine Ingress-Annotation schreiben darf (also jedes Experiment und jeder
Agent im Lern-Cluster), kann Widget-Anfragen an beliebige Ziele schicken und dabei `HOMEPAGE_VAR_*` einsetzen
lassen. `admin.lab` hat Tokens für Grafana und Paperless, die Cluster-Instanz bekommt **keine** Secrets.

**Ohne Cluster:** Die Kubeconfig liegt nicht vor oder der API-Server antwortet nicht. Vor der Umsetzung
prüfen, wie sich Homepage dann verhält (Ladezeit, Fehlermeldung). Notfalls schaltet ein Start-Skript
`mode: disabled`, solange keine Kubeconfig da ist.

**Kubeconfig:** Wer einen Cluster aufbaut, legt die Kubeconfig des Lese-Accounts auf der NAS-Freigabe ab
(z. B. `/mnt/data/provisioning/control/homepage-kubeconfig`, nie in Git). Später kann das die Labor-Konsole beim
Übernehmen erledigen.

**Netz:** Der Container erreicht den API-Server (`<pi>.kubernetes:6443` bzw. VIP im VLAN 80) über das NAT des
NAS, wie blackbox den Mac Studio. Die Namen `*.kubernetes` löst der CGU auf; prüfen, ob der Container sie
auflösen kann, sonst IP in die Kubeconfig.

## Offene Fragen

- Unter welcher Domain veröffentlicht der Cluster seine Dienste (`*.k8s.cluster`, `*.kubernetes`,
  `*.lab.appsfab.org` über einen zweiten Ingress)? Davon hängen Links und TLS ab.
- Stufe 2 oder 3 zuerst? Stufe 2 ist klein und hilft auch ohne laufenden Cluster.
