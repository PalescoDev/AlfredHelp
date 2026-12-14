# AlfredHelp

**AlfredHelp übersetzt den Mac-Ton live und hilft bei Fragen im Gespräch. Die Verarbeitung bleibt auf deinem Mac.**

[![CI](https://github.com/PalescoDev/AlfredHelp/actions/workflows/ci.yml/badge.svg)](https://github.com/PalescoDev/AlfredHelp/actions/workflows/ci.yml)
[![Lizenz: MIT](https://img.shields.io/badge/Lizenz-MIT-blue.svg)](LICENSE)

© 2026 PalescoDev

## Was die App macht

- Sie erfasst den Systemton, zum Beispiel aus Teams, Zoom oder dem Browser.
- Sie übersetzt live ins Deutsche und erkennt Fragen.
- Sie schlägt kurze Antworten vor, auf Wunsch mit Wissen aus deinen eigenen Dateien.
- Sie prüft vorher, ob die Antwort belegt ist, und sagt meist ehrlich, wenn etwas fehlt.
- Sie kann das eigene Fenster bei einer Bildschirmfreigabe verbergen.
- Sie schreibt das Gespräch auf Wunsch lokal mit und legt es als lesbares Transskript ab.

## So sieht es aus

![Das Overlay vor dem Start: links das Gespräch, rechts die Antwortvorschläge](app/docs/bilder/overlay.jpg)

*Das Overlay. Die Kopfzeile trägt nur Start und den Pegel; alles Weitere liegt in der Menüleiste.*

![Einstellungen mit dem Abschnitt Protokolle und der Ordnerwahl](app/docs/bilder/einstellungen-protokolle.jpg)

*Protokolle lassen sich abschalten, und der Zielordner ist frei wählbar.*

![Der Einstellungsbereich Datenschutz](app/docs/bilder/datenschutz.jpg)

*Was den Mac verlässt: nichts.*

## Neu in Version 1.2.0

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

### Die neuen Funktionen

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

AlfredHelp macht weiterhin Fehler: Im Test waren 13 von 100 Antworten nicht richtig. Manchmal
nennt die App noch etwas, das niemand gesagt hat. Prüfe wichtige Angaben, bevor du sie vorliest.

## Was Version 1.1.0 verbessert hat

Die Zahlen sind am laufenden Dienst gemessen, auf derselben Maschine und mit demselben
Modell. „Vorher“ ist ein Zwischenstand der Entwicklung, nicht Version 1.0.1.

### Tempo

| | vorher | nachher |
|---|---|---|
| Modell-Neustarts bei 19 Anfragen | 13 | **0** |
| Antwort bis zum ersten Wort | 1188 ms | **103 ms** |
| Antwort, während eine Übersetzung läuft | 1053–1115 ms | **678–746 ms** |
| Antworttext mit einer Zahl darin sichtbar nach | 2563–3751 ms | **sofort, Satz für Satz** |

Ursache war in allen Fällen dieselbe: Ollama hält je Modellprozess genau ein
Kontextfenster, und vier Rollen forderten dasselbe Modell mit vier verschiedenen
Fenstern an. Jeder Wechsel verwarf den geladenen Prozess.

### Treffsicherheit der Frageerkennung

| | vorher | nachher |
|---|---|---|
| Fehlalarme auf 217 Beispielen | 34 | **9** |
| Precision (Haltedatensatz) | 0,614 | **0,857** |
| Übersehene Fragen auf 241 Beispielen | 2 | **0** |
| Recall (Abstimmsatz) | 0,986 | **1,000** |
| Recall (Haltedatensatz) | 0,964 | 0,964 |

Vier Satzfamilien fehlten im Prompt vollständig: Wünsche im Konjunktiv („Wäre schön,
wenn wir das bis Freitag hätten"), Bedingungssätze mit Verb vorn („Sollte das
schiefgehen, rollen wir zurück"), Ausrufe mit Fragewort („Was für ein Aufwand") und
Zusagen („Mach ich, bis morgen hast du das"). Jede davon löste vorher eine Antwort aus,
die niemand wollte – und belegte dabei den einzigen Ollama-Platz.

Dass der Recall gleich bleibt, ist der eigentliche Punkt: die Präzision ist nicht
dadurch gestiegen, dass die App vorsichtiger wurde und echte Fragen verpasst.

**Stand 1.1.0:** neun Fehlalarme blieben (in 1.2.0 ist es noch einer), alle aus neu formulierten Fällen derselben vier
Familien. Der Prompt hat die Wortlaute gelernt, nicht die Muster. Sie sind im Test
namentlich geduldet, damit kein *anderer* Fehlalarm unbemerkt dazukommt.

### Oberfläche

| | vorher | nachher |
|---|---|---|
| Elemente in der Kopfzeile | 9 | **2** |
| Felder auf der Antwortkarte | 11 | **5** |
| Orte für „letzte Äußerung beantworten" | 4 | **1** |
| Pegelanzeige sichtbar ab | 820 pt Breite | **jeder Breite** |

Zustände, die man im Gespräch umschaltet, liegen in der Menüleiste; Einstellungen in den
Einstellungen. Millisekunden und Tok/s sind von der Antwortkarte verschwunden – sie
standen neben dem Satz, den man vorlesen soll.

### Neu in 1.1.0

- **Lesbares Transskript.** Neben den JSON-Protokollen entsteht `Transskript.md`:
  neuestes Gespräch zuerst, mit Datum, Dauer und Ausgangssprache. Das lokale Modell
  gliedert es nach Themen – es bekommt die Äußerungen nummeriert und gibt nur
  Überschriften samt Nummern zurück, nie Text. Damit kann es nichts erfinden. Stimmt
  eine Nummer nicht, fällt die Gliederung weg und die Datei bleibt chronologisch.
- **Nichts geht mehr verloren.** Wer mit einem ungesicherten Gespräch beendet, wird
  gefragt. Weil bei einem Absturz niemand mehr fragen kann, schreibt die App alle 15
  Sekunden eine Rettungskopie und bietet sie beim nächsten Start an.
- **Protokollordner frei wählbar.** Fällt er weg – Platte abgezogen, Ordner verschoben –,
  schreibt die App in die Vorgabe und sagt es, statt das Gespräch zu verlieren.
- **Das Overlay lässt sich überall anfassen**, nicht mehr nur an einer Lücke neben der
  Kopfzeile: Griff am oberen Rand, ziehbare Flächen hinter den Überschriften, und mit
  gedrückter Befehlstaste an jeder Stelle. Die Lage überlebt den Programmstart.
- **„Zum Live-Gespräch" springt nicht mehr zurück.** Der Knopf bewegte die Liste, doch die
  gebundene Rollposition zog sie beim nächsten Layout wieder weg – bei laufendem Gespräch
  im Sekundentakt.

### Verlässlichkeit

| | vorher | nachher |
|---|---|---|
| Tests | 244 | **358 in 66 Suiten** |
| Mikrofon nach Gerätewechsel | stumm, ohne Hinweis | **baut sich neu auf** |
| Einrichtung auf einem Mac ohne Xcode | brach in Schritt 1 ab | **läuft durch** |
| Fremdes Ollama beim Beenden | konnte gestoppt werden | **bleibt unangetastet** |

Die Notarisierungsprüfung rief `/usr/bin/stapler` – kein Systemwerkzeug, sondern ein
`xcrun`-Platzhalter, der ohne Xcode abbricht. Auf Entwicklerrechnern war das unsichtbar,
auf jedem anderen Mac blieb die Selbstinstallation genau dort stehen.

Die vollständige Liste mit allen Messwerten steht im [Änderungsprotokoll](CHANGELOG.md).

## KI-Unterstützung

AlfredHelp wurde mit KI-Unterstützung entwickelt. Davon getrennt nutzt die App selbst lokale KI über Ollama für Übersetzung, Frageerkennung, Antwortvorschläge und Gesprächszusammenfassungen.

Wie ich KI im Entwicklungsprozess eingesetzt habe, welche Aufgaben die Subagenten übernahmen und wie ich die Ergebnisse geprüft habe, steht in der [Dokumentation zum KI-Entwicklungsprozess](app/docs/KI-Entwicklungsprozess.md). Die Laufzeit-Prompts der App liegen zentral in [`Prompts.swift`](app/Sources/AlfredHelpCore/Intelligence/Prompts.swift).

## Installation

**[Neueste Version herunterladen](https://github.com/PalescoDev/AlfredHelp/releases/latest)**

1. `AlfredHelp-v….zip` laden und entpacken.
2. `AlfredHelp.app` aus dem Ordner `dist` in den Programme-Ordner ziehen und öffnen.
3. macOS blockiert den ersten Start, denn die App ist **nicht von Apple notarisiert**. Öffne dann
   *Systemeinstellungen › Datenschutz & Sicherheit* und klicke bei AlfredHelp auf *Dennoch öffnen*.

Lade die App nur von der [Release-Seite](https://github.com/PalescoDev/AlfredHelp/releases). Die Prüfsumme steht in `AlfredHelp-v….zip.sha256`.

Beim ersten Start richtet AlfredHelp fehlende Komponenten ein. Dafür braucht es Internet. Für die Nutzung danach nicht.

## Voraussetzungen

- macOS 26 oder neuer und ein Apple-Chip
- 16 GB Arbeitsspeicher für `gemma3:4b`, 24 GB für `gemma3:12b`

## Datenschutz

- Mithören startet erst nach einem Klick. Der Autostart ist standardmäßig aus.
- Der Ton wird verarbeitet, aber nicht als Audiodatei gespeichert.
- Spracherkennung, Übersetzung und Antworten laufen lokal.
- Eigene Unterlagen liest die App nur, wenn du einen Ordner auswählst. Sie verändert sie nicht, und sie bleiben auf deinem Mac.
- Gesprächsprotokolle werden beim Stoppen unter `~/Library/Application Support/AlfredHelp/Protokolle` gespeichert; der Ordner lässt sich in den Einstellungen ändern. Du kannst das Mitschreiben auch ganz abschalten.
- macOS verwaltet die nötige Freigabe. AlfredHelp fragt sie höchstens einmal ab.

## Bedienung

| Tastenkürzel | Funktion |
|---|---|
| `⌥⌘L` | Mithören starten oder stoppen |
| `⌥⌘O` | Fenster ein- oder ausblenden |
| `⌥⌘A` | Letzte Äußerung beantworten |

## Entwicklung

Quellcode, Bauanleitung und Tests liegen in [`app/`](app/README.md). Messwerte und technische Details stehen in der [Dokumentation](app/docs/Technische-Dokumentation.md).

```bash
./build.sh
(cd app && swift test)
```

Release-Unterlagen und Versionsskript liegen in [`PalescoDev/`](PalescoDev/README.md).

## Lizenz

[MIT](LICENSE). Ollama ist ein eigenständiges Projekt unter eigener MIT-Lizenz.
