# 16-homebox

| | |
|---|---|
| **Zweck** | Hausinventar für die Versicherung (Homebox): was wir besitzen, wann gekauft, Preis, Seriennummer, Raum, Fotos, Link zur Rechnung |
| **Adresse** | `https://inventar.lab.appsfab.org` |
| **Login** | Keycloak (OIDC, Client `homebox`), nur Gruppe `family`; lokaler Login und Registrierung sind aus |
| **Daten** | `fast/appdata/homebox` (SQLite `homebox.db` und Fotos), Besitzer `65532:65532` |
| **Backup** | Tier 2; nachts SQLite-Kopie nach `backup/dumps/homebox` und samt Fotos offsite |
| **Abhängig von** | Keycloak (Login). Der Workflow braucht n8n, Paperless und Ollama auf dem Mac Studio (`192.168.80.30:11434`) |
| **Quelle** | [`stacks/16-homebox/compose.yaml`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/16-homebox/compose.yaml), Workflow [`stacks/13-n8n/inventar/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/inventar) |

## Inventar aus Rechnungen

```mermaid
flowchart LR
  P[Paperless<br/>Rechnungen] -->|täglich 20:30| N[n8n]
  N -->|Text der Rechnung| O[Ollama<br/>qwen2.5:14b]
  O -->|Gegenstände| N
  N -->|CSV-Import| H[Homebox]
  N -->|neue Einträge| T[Telegram<br/>Haushalt]
```

Der Workflow nimmt jede Rechnung, die in Paperless das Feld `Betrag` hat und noch nicht gelesen wurde. Das Modell sucht
die Gegenstände heraus und lässt Lebensmittel, Verbrauchsmaterial, Handwerker, Abos und Ähnliches weg. Was unter
`mindestpreis` (50 € je Stück) liegt, kommt nicht ins Inventar.

Dem Modell wird nicht blind geglaubt:

- Eine Seriennummer, die nicht im Text der Rechnung steht, fällt weg.
- Steht der Preis nicht im Text, bleibt er leer. Dann, oder wenn die Summe höher als der Rechnungsbetrag ist, bekommt der Eintrag das Tag **Prüfen**
  und die Notiz sagt, warum. Ebenso bei Verdacht auf ein Abo und bei kostenlosen Artikeln, deren Wert du ergänzen musst.
- Nettopreise rechnet der Code mit 19 % um, wenn der Bruttopreis auf der Rechnung steht oder die Summe dann zum
  Rechnungsbetrag passt. Der Nettopreis steht in der Notiz.

!!! warning "Fotografierte Kassenbons"
    Erkennt Paperless auf dem Foto die Artikel oder Preise nicht, kann das Modell sie auch nicht finden. Solche Einträge
    tragen meist **Prüfen**, es können aber Artikel fehlen. Bei Kassenbons lohnt der Blick auf das Original.

Neue Einträge stehen im Ort **Noch ohne Raum**. Raum und Fotos kennt keine Rechnung, das bleibt Handarbeit: in Homebox den
Eintrag öffnen, Ort wählen, Foto hinzufügen (geht am Handy). Die PDF bleibt in Paperless, das Feld *Rechnung* zeigt darauf.

Bestehende Einträge fasst der Workflow nie an. Löschst du einen, kommt er nicht wieder. Ausnahme: Wird der Workflow in n8n
neu importiert, ist seine Merkliste leer. Rechnungen, von denen noch ein Eintrag in Homebox steht, überspringt er weiterhin.

## Einrichtung

1. **Vor dem Merge** das 1Password-Item anlegen, sonst bricht der Keycloak-Import ab:
   `op item create --vault AppsFab --category "API Credential" --title homelab-homebox "oidc-client-secret[password]=$(openssl rand -hex 32)" "api-key-pepper[password]=$(openssl rand -hex 32)"`
2. Auf dem NAS: `zfs create fast/appdata/homebox && chown 65532:65532 /mnt/fast/appdata/homebox`.
3. Mergen und warten, bis `/mnt/fast/secrets/homebox/` und `keycloak-config/homebox-client-secret` da sind (höchstens 17 min).
4. In Arcane der Reihe nach deployen: `traefik`, `keycloak`, neue Gitsync-App `homebox` (Env `LAB_DOMAIN`, `TZ`),
   `observability`, `homepage`.
5. Anmelden. Das Konto braucht in Keycloak *Email verified*. Homebox legt beim ersten Login eine eigene Sammlung mit englischen
   Beispielräumen an: umbenennen oder löschen. Andere Personen aus der Familie per Einladung in die Sammlung holen, sonst
   sehen sie nur ihre eigene, leere.
6. In Homebox unter *Profil* einen API-Key anlegen und das **Ablaufdatum selbst setzen** (z. B. in 5 Jahren): Ohne Angabe
   läuft er nach 30 Tagen ab. Der Workflow meldet einen abgelaufenen Key per Telegram.
7. In n8n als Owner ein Credential *Header Auth* **Homebox** anlegen: Name `Authorization`, Value `Bearer hb_…`.
8. `scripts/render-n8n-workflows.sh inventar` auf dem Mac, Datei importieren, Credentials zuordnen (*Paperless lesen*,
   *Homebox*, Telegram).
9. *Execute workflow*: Im Node **Config** steht `testlauf` auf `true`, es kommt nur eine Telegram-Nachricht mit den Funden.
   Passt das Ergebnis, `testlauf` auf `false` stellen und den Workflow aktivieren.
10. `backup-offsite.sh` aufs NAS kopieren ([Backup](../backup/index.md)).

Der Bestand wird von neu nach alt abgearbeitet, `maxProLauf` (15) Rechnungen am Tag.

## Betrieb

- **Liste für die Versicherung:** In Homebox unter *Sammlung → Werkzeuge* auf *Stückliste generieren* klicken: eine CSV
  mit Preis, Menge und Summe je Gegenstand. Der vollständige Export (dort ebenfalls) enthält auch Kaufdatum, Händler und Raum.
  Beides einmal im Jahr außer Haus ablegen, z. B. in iCloud: Nach einem Brand ist das NAS auch weg.
- **Prompt ändern:** `stacks/13-n8n/inventar/prompt.txt`, dann `build-workflow.py`. Mit `probelauf.mjs` auf dem Mac an
  echten Rechnungen ausprobieren, ohne etwas zu schreiben (Aufruf im Kopf der Datei). Danach neu importieren.
- **Eine Rechnung noch einmal lesen:** Es gibt keinen Schalter. Den Gegenstand von Hand eintragen geht schneller.

## Stolperfallen

- **Sicherheitslücke [CVE-2026-144598](https://nvd.nist.gov/vuln/detail/CVE-2026-144598)** (bis 0.27.1, noch ohne Update): Homebox
  ordnet einen Keycloak-Login einem bestehenden Konto allein nach der E-Mail zu. Hier entschärft: Keycloak hat keine
  Selbstregistrierung, `HBOX_OIDC_VERIFY_EMAIL` lässt nur bestätigte Adressen zu, nur `family` darf hinein, und Homebox ist nur
  im LAN erreichbar. Diese Einstellungen nicht lockern. *Email verified* in Keycloak nur für Adressen setzen, die der Person gehören.
- **`api-key-pepper` nie ändern**, sonst sind alle API-Keys ungültig.
- **CSV von Hand importieren:** Eine Zeile mit vorhandener `HB.import_ref` überschreibt den Eintrag samt Raum und Tags.
- Läuft Keycloak beim Start nicht, beendet sich Homebox und startet neu, bis Keycloak antwortet.
