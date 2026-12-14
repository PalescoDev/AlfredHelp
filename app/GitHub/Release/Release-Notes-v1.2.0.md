# AlfredHelp 1.2.0

Diese Fassung macht die Antworten vor allem **ehrlicher und treffsicherer**. AlfredHelp kann
jetzt in deinen eigenen Unterlagen nachsehen und gibt häufiger zu, wenn eine Information fehlt.

## Was sich verbessert hat

| Was | Vorher (1.1.0) | Jetzt (1.2.0) | Was du davon hast |
|---|---|---|---|
| Richtige Antworten im Test | 48 % | **87 %** | Du kannst dich öfter auf den Vorschlag verlassen |
| Antwort, obwohl niemand gefragt hat (56 Testsätze) | 7-mal | **1-mal** | Weniger Karten, die nur ablenken |
| Übersehene Fragen (56 Testsätze) | 13 | **4** | Du musst seltener selbst nachhelfen |
| Fehlt eine Information | Antwort wurde oft erfunden | **Meist: „Das kläre ich und melde mich“** | Weniger falsche Namen und Zusagen |
| Wissen aus eigenen Dateien | ging nicht | **Ordner auswählen genügt** | Antworten mit deinen echten Daten |
| Erstes Wort der Antwort | **nach etwa 0,6–0,7 s** | nach etwa 1,2–1,4 s | Der Preis für die Prüfung, abschaltbar |

Gemessen mit `gemma3:4b` auf demselben Mac, an frischen Testsätzen, an denen nichts
abgestimmt wurde. Das erste Wort wurde zusätzlich am Abstimmsatz gemessen. Ein Teil der Testfragen
braucht eigene Unterlagen, die 1.1.0 noch nicht lesen konnte. Ohne diese Fragen steigt der
Anteil richtiger Antworten von 56 % auf 83 %.

## Neue Funktionen

**Eigene Unterlagen.** Wähle unter *Einstellungen › Antworten › Eigene Unterlagen* einen
Ordner mit `.md`-, `.txt`- oder PDF-Dateien, zum Beispiel Produktblätter, Preise oder
Notizen. Fragt jemand „Was wiegt die Pumpe?“, sucht AlfredHelp die passende Stelle heraus.
Die Dateien werden nur gelesen und bleiben auf deinem Mac. Ohne Ordner ändert sich nichts.

**Erst prüfen, dann antworten.** Fragt jemand nach einer konkreten Angabe, prüft AlfredHelp zuerst, ob sie
im Gespräch, in deinem Profil oder in deinen Unterlagen steht. Fehlt sie, schlägt die App
einen ehrlichen Satz vor, statt etwas zu erfinden. Wer lieber schneller Antworten hat,
schaltet die Prüfung unter *Einstellungen › Antworten* ab.

**Erfundene Personennamen werden verworfen.** Nennt das Modell eine „Frau Schmidt“, die nirgends
vorkommt, wird der Name nicht angezeigt.

**Fragen werden besser erkannt.** Ausrufe („Wie schnell das ging“), Wünsche und abgebrochene
Sätze lösen seltener eine Antwort aus. Fragen ohne Fragezeichen wie „Passen die in den Raum“
gehen seltener verloren.

## Bekannte Grenzen

AlfredHelp macht weiterhin Fehler: Im Test waren 13 von 100 Antworten nicht richtig. Manchmal
nennt die App noch etwas, das niemand gesagt hat. Prüfe wichtige Angaben, bevor du sie vorliest.

## Installation

1. `AlfredHelp-v1.2.0.zip` laden und entpacken.
2. `AlfredHelp.app` aus dem Ordner `dist` in den Programme-Ordner ziehen und öffnen.
3. macOS blockiert den ersten Start, denn die App ist **nicht von Apple notarisiert**. Öffne dann
   *Systemeinstellungen › Datenschutz & Sicherheit* und klicke bei AlfredHelp auf *Dennoch öffnen*.

Lade die App nur von dieser Release-Seite. Die Prüfsumme steht in `AlfredHelp-v1.2.0.zip.sha256`.

Beim ersten Start lädt AlfredHelp fehlende Teile wie Ollama und das Sprachmodell (rund 3,5 GB).
Danach läuft die App ohne Internet.

## Voraussetzungen

- macOS 26 oder neuer
- Apple-Chip
- 16 GB Arbeitsspeicher für `gemma3:4b`, 24 GB für `gemma3:12b`

## Datenschutz

Ton, Gespräche und deine Unterlagen werden nur auf deinem Mac verarbeitet. Der Ton wird nie als
Datei gespeichert.

Alle technischen Einzelheiten stehen im [Änderungsprotokoll](https://github.com/PalescoDev/AlfredHelp/blob/v1.2.0/CHANGELOG.md).
