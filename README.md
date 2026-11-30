# GTasks – Google Tasks für macOS

Native SwiftUI-App für Google Tasks mit Widgets, Mitteilungen, Menüleisten-Schnellzugriff und Zwei-Wege-Abgleich mit Apple Erinnerungen (und damit Kalender-App, iPhone, iPad).

```
Google Tasks API  ⇄  GTasks (lokale SQLite-DB, App-Group)  ⇄  Apple Erinnerungen (EventKit, iCloud)
                        │           │
                     Widgets   Mitteilungen (nur Mac)
```

## Einrichtung

### 1. Xcode vorbereiten (einmalig)

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

```bash
sudo xcodebuild -license accept
```

Dann in **Xcode → Settings → Accounts** deine Apple-ID hinzufügen. Ein kostenloses „Personal Team“ reicht für den Eigengebrauch. Die Team-ID (10 Zeichen) kommt in `Config/Local.xcconfig`:

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig   # und DEVELOPMENT_TEAM eintragen
```

### 2. Google-OAuth-Client anlegen (einmalig, ~5 Minuten)

1. <https://console.cloud.google.com/> öffnen und ein neues Projekt anlegen (z. B. „GTasks Mac“).
2. **APIs & Dienste → Bibliothek** öffnen und dort **Google Tasks API** aktivieren.
3. **Google Auth Platform → Branding/Zielgruppe** öffnen und als Nutzertyp **Extern** wählen. Trage App-Name und deine E-Mail ein.
4. ⚠️ **Zielgruppe → „App veröffentlichen“** (Status **In Produktion**). Im Status „Testen“ laufen die Anmeldungen nach 7 Tagen ab. Eine Verifizierung ist für den Eigengebrauch nicht nötig. Beim Login erscheint dann „Google hat diese App nicht überprüft“: Dort auf **Erweitert → Weiter zu … (unsicher)** klicken.
5. **Clients → Client erstellen**:
   - Anwendungstyp: **iOS** (gilt auch für macOS, ohne Client-Secret)
   - Bundle-ID: `de.gtasks.local.GTasks` (bzw. `<BUNDLE_ID_PREFIX>.GTasks`)
6. Die Client-ID (`…apps.googleusercontent.com`) beim ersten Start in GTasks eintragen.

### 3. Bauen

```bash
xcodegen generate && open GTasks.xcodeproj
```

Dann in Xcode das Schema **GTasks** wählen und ⌘R drücken. `GTasks.xcodeproj` wird aus `project.yml` erzeugt. Änderungen an Targets oder Entitlements also in `project.yml` machen.

Tests: `xcodebuild test -scheme GTasks`

## Funktionen

| Bereich | Umsetzung |
|---|---|
| Listen & Aufgaben | Anlegen, Bearbeiten, Löschen, Abhaken, Unteraufgaben, Drag & Drop-Sortierung, zwischen Listen verschieben, „Erledigte löschen“ |
| Ansichten | Pro Liste (Meine Reihenfolge / Datum), „Geplant“ (Überfällig, Heute, Morgen, …), Bereich „Erledigt“ |
| Google-Sync | Lokal zuerst (offline nutzbar). Änderungen werden sofort hochgeladen, Google wird alle 1–15 Minuten abgefragt, dazu beim Aufwachen und einmal pro Stunde komplett. Feldweiser 3-Wege-Merge bei Konflikten. |
| Erinnerungen-Sync | Pro Google-Liste eine gleichnamige Erinnerungsliste. Titel, Notizen, Datum, Uhrzeit und Erledigt-Status in beide Richtungen; neue, gelöschte und verschobene Einträge in beide Richtungen; Umbenennen von Listen. Termine erscheinen in der Kalender-App und über iCloud auf iPhone/iPad. |
| Mitteilungen | Zum Fälligkeitszeitpunkt (Aufgaben ohne Uhrzeit standardmäßig um 09:00, einstellbar), Aktionen „Erledigt“, „In 1 Stunde“, „Morgen“. Klick öffnet die Aufgabe. Nur auf dem Mac: Erinnerungen bekommen bewusst keine Apple-Alarme. |
| Widgets | Klein, Mittel, Groß. Eine Liste oder „Heute & überfällig“, direkt im Widget abhaken (interaktiv). |
| Menüleiste | Schnelleingabe (für heute), heute fällige und überfällige Aufgaben, Sync-Status. Die App läuft nach dem Schließen des Fensters weiter. |
| Sonstiges | Dock-Badge mit fälligen Aufgaben, Start bei Anmeldung, Deep Links `gtasks://task/<id>` (auch aus Erinnerungen heraus) |

## Grenzen der Google Tasks API (Stand: Nov. 2026)

Quelle: [Tasks API Referenz](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks)

- **Keine Uhrzeit:** `due` speichert nur das Datum, die Uhrzeit wird verworfen. Eine in Google gesetzte Uhrzeit kann GTasks nicht lesen. Eine in GTasks oder Erinnerungen gesetzte Uhrzeit bleibt lokal und in Erinnerungen erhalten, Google sieht nur das Datum.
- **Keine Wiederholungen** und **kein „Markiert/Stern“** in der API.
- **Keine Push-Benachrichtigungen/Webhooks:** Änderungen aus Google kommen nur per Abfrage an (Intervall einstellbar).
- **Unteraufgaben:** nur eine Ebene (wie in Google). In Erinnerungen erscheinen sie als normale Einträge, weil EventKit keine Unteraufgaben kennt.
- **Erledigte Aufgaben** aus Googles eigenen Apps sind in der API „hidden“. GTasks fragt sie mit `showHidden=true` ab und zeigt sie normal an.
- **Kontingent:** 50.000 Anfragen pro Tag (bei 10 Listen und einem 2-Minuten-Intervall etwa 7.200).

## Wie der Abgleich funktioniert

- **Datenbank:** `Shared/TaskStore.swift` (SQLite im App-Group-Container, gemeinsam mit dem Widget). Pro Aufgabe gibt es Flags `gDirty`/`gNeedsMove` (muss zu Google) und `ekDirty` (muss zu Erinnerungen), dazu `gBase` (letzter Google-Stand für den 3-Wege-Merge) und `ekSnapshot` (letzter Erinnerungen-Stand, um Apple-Änderungen zu erkennen).
- **Löschungen** werden als „Tombstones“ gespeichert, bis beide Seiten sie verarbeitet haben.
- **Google:** `App/Sync/GoogleSync.swift`. Erst holen (`updatedMin`, `showDeleted`), dann insert → move → patch.
- **Erinnerungen:** `App/Sync/RemindersSync.swift`. Jede Erinnerung trägt die URL `gtasks://task/<id>?g=<googleId>`. Darüber findet GTasks sie auch dann wieder, wenn sich die EventKit-ID ändert.
- **Steuerung:** `App/Sync/SyncCoordinator.swift`. Auslöser sind der Timer, lokale Änderungen (1,5 s entprellt), Änderungen in Erinnerungen (`EKEventStoreChanged`), Widget-Aktionen (Darwin-Notification) und das Aufwachen des Macs.
- **Sicherheitsnetze:**
  - Andere Erinnerungslisten werden nie angefasst.
  - Verschwinden auf einmal *alle* (mindestens 5) zugeordneten Erinnerungen einer Liste, legt GTasks sie neu an, statt sie in Google zu löschen.
  - Eine gleichnamige Erinnerungsliste wird nur übernommen, wenn sie nachweislich von GTasks stammt.

## Projektstruktur

```
project.yml            XcodeGen-Spezifikation (App, Widget, Tests)
Config/                xcconfig (Team-ID in Local.xcconfig, nicht eingecheckt)
Shared/                Modelle, SQLite, TaskStore – von App, Widget und Tests genutzt
App/Google/            OAuth (PKCE), Keychain, Tasks-API-Client
App/Sync/              GoogleSync, RemindersSync, SyncCoordinator
App/Support/           Mitteilungen
App/UI/                SwiftUI-Oberfläche, Menüleiste, Einstellungen
Widget/                WidgetKit-Erweiterung + App Intents (Abhaken, Listenauswahl)
Tests/                 Unit-Tests (Merge, Datum, Store)
scripts/make_icon.swift  erzeugt das App-Icon
```
