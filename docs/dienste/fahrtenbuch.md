# Fahrtenbuch (Polo und Mini)

| | |
|---|---|
| **Zweck** | Kilometer der Kinder mit Polo und Mini zählen und die Polo-Kosten (Sprit, Reparaturen) danach verteilen |
| **Erfassung** | iPhone-Kurzbefehle: Bluetooth verbunden/getrennt (Fahrt) und „Kosten erfassen“; Papa: Beleg per Telegram an den Bot |
| **Adresse** | `https://hooks.appsfab.org/webhook/fahrtenbuch/fahrt` und `…/fahrtenbuch/kosten` (öffentlich, nur mit Token) |
| **Daten** | Schema `fahrtenbuch` in der n8n-Datenbank (`n8n-db`), damit im nächtlichen `pg_dump` offsite |
| **Bericht** | am 1. um 8:30 in den Telegram-Chat **Familie** |
| **Quelle** | Workflow [`fahrtenbuch.json`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/workflows/fahrtenbuch.json), gebaut aus [`stacks/13-n8n/fahrtenbuch/`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/fahrtenbuch) |

## Wie gerechnet wird

```mermaid
flowchart LR
    P[Polo-Kosten<br>Tanken, Reparatur, Reifen<br>letzte 12 Monate] --> S[Satz €/km]
    K[Polo-km<br>letzte 12 Monate] --> S
    S --> A[Anteil je Kind =<br>Satz × alle km<br>Polo + Mini]
    A --> SA[Saldo = bezahlt − Anteil]
```

- **Satz pro km** = Polo-Kosten der Arten *Tanken, Reparatur, Reifen* der letzten 12 Monate geteilt durch die
  Polo-km im selben Zeitraum. Zwölf Monate, damit eine teure Reparatur nicht nur den trifft, der in dem Monat
  gefahren ist. Solange es weniger als 300 Polo-km oder noch keine Kosten gibt, gilt der **Ersatzsatz** 0,15 €/km.
- Jedes Kind zahlt diesen Satz für **alle** seine km, also auch für die mit dem Mini. Der Mini ist so nie günstiger.
  Den Mini-Anteil bekommt Papa, weil er alle Mini-Kosten trägt.
- **Gutschrift**: Was ein Kind selbst bezahlt hat (Polo tanken, Mini unterwegs laden, eine Reparatur), wird
  abgezogen. Am Ende steht je Kind „zahlt X € an Papa“ oder „bekommt X € von Papa“. Papa ist die Kasse: Er bekommt
  seine Polo-Ausgaben und den Mini-Anteil zurück.
- **Fixkosten** (Versicherung, Steuer, Wartung, TÜV) zahlt Papa. Sie stehen nur zur Info im Bericht, samt
  „Ein Polo-km kostet inklusive Fixkosten wirklich etwa … €“. Papa schickt die Belege (Versicherung, Steuer,
  Inspektion, TÜV) per [Telegram](#3-belege-per-telegram); der Bericht zeigt die Summe der letzten 12 Monate und den
  Monatsschnitt. Nur wenn es keinen Beleg gibt, trägt man einen Jahresbetrag in `fixkostenProJahr` (Node **Config**)
  ein, z. B. `Polo Versicherung=650; Polo Steuer=110` (nicht beides, sonst zählt er doppelt).
- **Familienfahrt**: Wählt ein Kind beim Mini-Start oder Polo-Ende „Familienfahrt“, zählen die km je zur Hälfte
  für Tom und Cara (gleichmäßig auf alle in `personen`). Melden beide iPhones dieselbe Fahrt, wird sie nur einmal
  gespeichert. Starts von Mitfahrern (beide iPhones verbinden sich mit dem Auto) werden automatisch storniert.
- Die Frau fährt den Mini, ohne etwas zu erfassen. Gezählt werden nur Fahrten, die das iPhone eines Kindes meldet.
- Ladestrom des Mini zu Hause geht nicht in die Rechnung ein: Den zahlt Papa, und die Wallbox ist nicht in Home
  Assistant. Wer unterwegs lädt, erfasst das als Kosten *Laden* beim Mini und bekommt es gutgeschrieben.

## Wie eine Fahrt erfasst wird

| | Polo | Mini |
|---|---|---|
| Bluetooth verbunden | „Polo Start“: Start (Zeit, Position) | „Mini Start“: Frage „Fährst du selbst?“, dann Start |
| Bluetooth getrennt | Kilometerstand eintippen, Ende (Position) | Ende (Position), keine Eingabe |
| km | Stand jetzt − letzter bekannter Stand | aus MINI Connected über Home Assistant, 20 min nach dem Aussteigen |

Nach dem Aussteigen zeigt das iPhone eine Mitteilung, z. B. „✅ Polo: 23 km gespeichert. Diesen Monat: 312 km.“

Prüfungen (die Logik steht in [`schema.sql`](https://github.com/appwerkstatt/homelab-gitops/blob/main/stacks/13-n8n/fahrtenbuch/schema.sql)
und wird bei jedem PR gegen ein echtes Postgres getestet, `scripts/tests/fahrtenbuch.sh`):

- Ein Kilometerstand kleiner als der letzte wird abgelehnt („Tippfehler? Bitte nochmal.“).
- Mehr als 800 km in einer Fahrt (`maxKmProFahrt`) wird gespeichert, aber zur Prüfung markiert.
- Ist jemand anderes mit dem Polo losgefahren und hat kein Ende gemeldet, stecken dessen km in der nächsten Fahrt.
  Beide Fahrten kommen dann unter **Zu prüfen** in den Monatsbericht.
- Beim Mini ohne gemeldeten Start (z. B. nur mitgefahren) wird nichts gespeichert.
- Kommen beim Mini nach 24 h keine km aus Home Assistant, steht die Fahrt unter **Zu prüfen**.

Die Position (Breiten- und Längengrad beim Verbinden und Trennen) wird nur gespeichert, nicht ausgewertet.

## Einrichten (Papa)

### 1. Token und Credentials in n8n

1. Token erzeugen und in 1Password ablegen:
   `op item edit homelab-n8n --vault AppsFab "fahrtenbuch-token[password]=$(openssl rand -hex 24)"`
2. `scripts/render-n8n-workflows.sh fahrtenbuch` auf dem Mac, dann in n8n *Import from File* mit
   `~/Downloads/n8n-workflows/fahrtenbuch.json` (dort ist die Familien-Chat-ID schon eingesetzt).
3. Credentials anlegen (als **Owner**, nicht teilen):
   - **Fahrtenbuch** (*Header Auth*): Name `X-Fahrtenbuch-Token`, Value = Token aus Schritt 1. In beiden Webhook-Nodes.
   - **Fahrtenbuch DB** (*Postgres*): Host `n8n-db`, Database `n8n`, User `n8n`, Passwort
     `homelab-n8n/db-password`, SSL aus. In allen Postgres-Nodes.
   - **Home Assistant** (*Header Auth*): Name `Authorization`, Value `Bearer <Long-Lived Token>` (siehe unten).
     Im Node **HA-Verlauf**.
   - **Paperless Upload** (*Header Auth*): Name `Authorization`, Value `Token <dein Paperless-API-Token>`
     (Paperless → Profil → API-Token). Der Benutzer `n8n` darf nur lesen, deshalb dein eigener Token; die Belege
     gehören dann dir. Im Node **Beleg nach Paperless**.
   - **Telegram API**: das vorhandene Credential im Node **Telegram** (Monatsbericht in den Familien-Chat).
   - **Telegram Fahrtenbuch** (*Telegram API*): ein **eigener Bot** nur für Belege, in **Telegram-Beleg** und
     **Antwort Telegram**. Bei @BotFather `/newbot`, z. B. „Fahrtenbuch“, Token in 1Password
     `homelab-n8n/fahrtenbuch-bot-token`. Dann dem neuen Bot einmal `/start` schreiben.
4. Node **Config**: `personen` (Tom, Cara; genau so schreiben sie die Kurzbefehle), `miniKmEntity`. `haUrl` ist
   `http://192.168.70.113:8123`.
5. Oben bei *Execute workflow* den Trigger **Einrichten** wählen und ausführen. Das legt das Schema an. Nach jedem
   Update des Workflows noch einmal ausführen (ändert nur Funktionen, Daten bleiben). Geht das nicht, auf dem NAS
   von Hand: `docker exec -i n8n-n8n-db-1 psql -U n8n -d n8n -v ON_ERROR_STOP=1 < schema.sql`
   (Datei aus `stacks/13-n8n/fahrtenbuch/`).
6. Workflow auf **Active** stellen.

### 2. Mini-Kilometer aus MINI Connected (Home Assistant)

BMW hat die alte MyBMW-Schnittstelle 2025 dichtgemacht. Der offizielle Weg ist **BMW CarData**: ein Live-Stream
(MQTT, ohne Limit) und eine REST-API (50 Abfragen am Tag). Für Home Assistant gibt es dafür die Integration
[BavarianData](https://justchr.github.io/BavarianData/) (im HA-Marketplace, ab HA 2026.10; früher HACS) und
[bmw-cardata-ha](https://github.com/kvanbiesen/bmw-cardata-ha) (HACS). Beide streamen den km-Stand
(`vehicle.vehicle.travelledDistance`) in einen Sensor, und Home Assistant speichert den Verlauf. n8n liest daraus
den Stand zur Start- und Endzeit der Fahrt, braucht also keine eigene BMW-Anmeldung und kein Abfrage-Kontingent.

1. Im MINI-Kundenportal (mini.de → *My MINI* → Fahrzeug → *MINI CarData*) eine **Client ID** erzeugen, Zugriff
   auf *CarData API* und *CarData Stream* anfordern und unter *Datenstream konfigurieren* mindestens den
   Kilometerstand (`travelledDistance`) auswählen. Die Integration erklärt die Schritte im Einrichtungsdialog.
2. Integration in Home Assistant installieren, Client ID eintragen, im Browser bei MINI freigeben.
3. Unter *Einstellungen → Geräte → MINI* den Sensor für den Kilometerstand suchen und dessen Entity-ID in
   `miniKmEntity` eintragen. Prüfen: Nach einer Fahrt muss er sich ändern.
4. In Home Assistant *Profil → Sicherheit → Langlebige Zugriffstoken* einen Token `n8n-fahrtenbuch` anlegen
   (1Password `homelab-n8n/home-assistant-token`) und ins Credential **Home Assistant** eintragen.
5. `haUrl` = `http://192.168.70.113:8123` (Home-Assistant-Pi im VLAN 70). n8n auf dem NAS muss den Pi über die
   UniFi erreichen: Falls eine Firewall-Regel VLAN 40/80 → 70 sperrt, Port 8123 vom NAS (192.168.80.50 und
   192.168.40.168) zum Pi freigeben. Test auf dem NAS:
   `docker exec n8n-n8n-1 wget -qO- --header "Authorization: Bearer <Token>" http://192.168.70.113:8123/api/`
   muss `{"message":"API running."}` liefern.

Bis Home Assistant läuft, bleiben Mini-Fahrten auf „wartet auf km“ und kommen nach 24 h unter **Zu prüfen**.

### 3. Belege per Telegram

Für Papa: Foto oder PDF an den **Fahrtenbuch-Bot** schicken, im privaten Chat. Angenommen werden nur Nachrichten
von der Chat-ID des Admin-Chats (`homelab-alerting/telegram-chat-id`, bei einem privaten Chat = deine Telegram-User-ID;
ist der Admin-Chat eine Gruppe, im Trigger **Telegram-Beleg** unter *Restrict to Chat IDs* deine User-ID eintragen). Als Bildunterschrift Auto, Art und Betrag in beliebiger Reihenfolge:

- `Polo Versicherung 650,40`
- `Mini Steuer 120 Bescheid 2027` (übriger Text wird Notiz)
- `Polo Tanken 58,20 Cara` (mit Namen: Cara hat bezahlt und bekommt es gutgeschrieben)

Ohne Namen hat Papa bezahlt. Der Bot antwortet mit „✅ Versicherung Polo: 650,40 € gespeichert. Beleg ist in
Paperless.“, bei einem Fehler mit dem Format. Text ohne Anhang geht auch. `/hilfe` zeigt das Format.

!!! note "Warum ein eigener Bot"
    Telegram schickt alle Nachrichten an einen Bot an genau einen Webhook. Mit dem Homelab-Bot würde der Trigger
    **Telegram-Beleg** jeden anderen Telegram-Trigger desselben Bots verdrängen (z. B. ein früheres `/verkehr`),
    und umgekehrt. Der eigene Bot vermeidet das; der Homelab-Bot bleibt fürs Senden (Berichte, Alerts).

### 4. Korrigieren

Fahrten und Kosten liegen in Postgres. Auf dem NAS:

```bash
docker exec -it n8n-n8n-db-1 psql -U n8n -d n8n
```

```sql
-- Fahrten der letzten 30 Tage
select id, person, auto, start_at, end_at, km_start, km_end, km, status, hinweis
  from fahrtenbuch.fahrten where coalesce(end_at, start_at) > now() - interval '30 days' order by id;
-- Tippfehler: Fahrt stornieren (zählt nicht mehr, auch nicht als letzter km-Stand)
update fahrtenbuch.fahrten set status = 'storniert' where id = 42;
-- Geprüft und ok / km von Hand setzen
update fahrtenbuch.fahrten set status = 'fertig', km = 37 where id = 43;
-- Fahrt nachtragen (z. B. Mini ohne Start)
insert into fahrtenbuch.fahrten (person, auto, end_at, km, status) values ('Tom', 'Mini', '2026-12-05 18:00', 25, 'fertig');
-- Kosten löschen
delete from fahrtenbuch.kosten where id = 7;
```

Bericht für einen bestimmten Monat testen: `berichtMonat` im Node **Config** auf z. B. `2026-12` setzen, Trigger
**Monatlich am 1., 8:30** ausführen, danach wieder leeren.

## Kurzbefehle für die Kinder

Vier kleine Kurzbefehle, je einer pro Situation, ohne Variablen-Bastelei. Papa baut sie einmal und schickt sie per
AirDrop; die **Automationen** richtet jedes Kind auf seinem eigenen iPhone ein (auf Papas iPhone würden sonst seine
Fahrten als Toms zählen). Polo und MINI müssen per Bluetooth mit dem iPhone gekoppelt sein.

### 1. „Mini Ende“ bauen (Vorlage für alle)

1. Kurzbefehle → **+** → Name `Mini Ende`.
2. **Aktuellen Standort abrufen** (*Get Current Location*).
3. **Inhalte von URL abrufen** (*Get Contents of URL*): `https://hooks.appsfab.org/webhook/fahrtenbuch/fahrt`,
   dann **›**:
    - Methode **POST**
    - Header `X-Fahrtenbuch-Token` = Token (`op read -n op://AppsFab/homelab-n8n/fahrtenbuch-token | pbcopy` auf dem
      Mac, über die universelle Zwischenablage einfügen)
    - Hauptteil **JSON**, Felder vom Typ Text: `person` = `Tom`, `auto` = `Mini`, `ereignis` = `ende`,
      `lat` = *Aktueller Standort → Breitengrad*, `lon` = *Aktueller Standort → Längengrad*
4. **Mitteilung anzeigen** (*Show Notification*) mit *Inhalte von URL*.

Test: antippen → „ℹ️ Keine offene Mini-Fahrt, nichts gespeichert …“ (speichert nichts).

### 2. Die anderen drei (Vorlage duplizieren)

| Kurzbefehl | Änderungen gegenüber „Mini Ende“ |
|---|---|
| **Polo Start** | `auto` = `Polo`, `ereignis` = `start` |
| **Mini Start** | `ereignis` = `start`; ganz oben **Aus Menü auswählen** „Fährst du selbst?“ mit *Ja* / *Familienfahrt* / *Nein*: unter *Ja* **Text** `Tom`, unter *Familienfahrt* **Text** `Familie`, unter *Nein* **Kurzbefehl stoppen**; Feld `person` = *Menüergebnis* |
| **Polo Ende** | `auto` = `Polo`; ganz oben **Aus Menü auswählen** „Wer ist gefahren?“ mit *Ich* (**Text** `Tom`) / *Familienfahrt* (**Text** `Familie`) / *Nur mitgefahren* (**Kurzbefehl stoppen**), darunter **Nach Eingabe fragen** (*Zahl*, „Kilometerstand Polo?“); Feld `person` = *Menüergebnis*, neues Feld `km` (Typ Zahl) = *Angegebene Eingabe* |

Beim ersten **Polo Ende** den echten km-Stand eingeben: Das ist der Startwert („0 km gespeichert“).
Für Cara in allen vier `person` auf `Cara` ändern (bei Mini Start und Polo Ende im Menü-Text unter *Ja* bzw. *Ich*).

### 3. Automationen (auf dem iPhone des Kindes, viermal)

Kurzbefehle → **Automation** → **+** → **Bluetooth** → Gerät wählen → *Ist verbunden* bzw. *Ist getrennt* →
**Sofort ausführen**, *Bei Ausführung mitteilen* aus → Kurzbefehl wählen.

| Gerät | Wann | Kurzbefehl |
|---|---|---|
| Polo | Ist verbunden | Polo Start |
| Polo | Ist getrennt | Polo Ende |
| MINI | Ist verbunden | Mini Start |
| MINI | Ist getrennt | Mini Ende |

!!! note "Kilometerstand beim Polo"
    Das iPhone trennt sich, wenn der Motor aus ist. Schau dir den km-Stand **vor dem Ausschalten** an. Fragt das
    iPhone nicht sofort, kommt eine Mitteilung: antippen und Zahl eingeben. Nur mitgefahren: *Abbrechen*.

### 4. „Kosten erfassen“

Für Tanken, Laden unterwegs, Reparaturen, die **du** bezahlt hast. Auf den Home-Bildschirm legen.

1. **Aus Menü auswählen** „Welches Auto?“: *Polo*, *Mini*; unter jedem Punkt **Text** mit dem Namen → Variable `Auto`.
2. **Aus Menü auswählen** „Was?“: *Tanken*, *Laden*, *Reparatur*, *Sonstiges*, ebenso → `Art`.
3. **Nach Eingabe fragen**: *Zahl* „Betrag in €?“.
4. **Foto aufnehmen** (optional; ohne Foto die Aktion weglassen).
5. **Inhalte von URL abrufen**: `https://hooks.appsfab.org/webhook/fahrtenbuch/kosten`, **POST**, gleicher Header,
   Hauptteil **Formular**: `person` = dein Name, `auto` = `Auto`, `art` = `Art`, `betrag` = *Angegebene Eingabe*,
   `beleg` = *Datei* → *Foto*.
6. **Mitteilung anzeigen**: *Inhalte von URL* („✅ Tanken Polo: 61,37 € gespeichert. Beleg ist in Paperless.“).

Bei ❌ steht in der Mitteilung, was nicht passt (z. B. falsch geschriebener Name).
