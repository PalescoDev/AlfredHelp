# AlfredHelp

**AlfredHelp übersetzt den Mac-Ton live und hilft bei Fragen im Gespräch. Die Verarbeitung bleibt auf deinem Mac.**

[![CI](https://github.com/PalescoDev/AlfredHelp/actions/workflows/ci.yml/badge.svg)](https://github.com/PalescoDev/AlfredHelp/actions/workflows/ci.yml)
[![Lizenz: MIT](https://img.shields.io/badge/Lizenz-MIT-blue.svg)](LICENSE)

© 2026 PalescoDev

## Was die App macht

- Sie erfasst den Systemton, zum Beispiel aus Teams, Zoom oder dem Browser.
- Sie übersetzt live ins Deutsche und erkennt Fragen.
- Sie schlägt kurze Antworten vor.
- Sie kann das eigene Fenster bei einer Bildschirmfreigabe verbergen.
- Sie schreibt das Gespräch auf Wunsch lokal mit und legt es als lesbares Transskript ab.

## So sieht es aus

![Das Overlay vor dem Start: links das Gespräch, rechts die Antwortvorschläge](app/docs/bilder/overlay.jpg)

*Das Overlay. Die Kopfzeile trägt nur Start und den Pegel; alles Weitere liegt in der Menüleiste.*

![Einstellungen mit dem Abschnitt Protokolle und der Ordnerwahl](app/docs/bilder/einstellungen-protokolle.jpg)

*Protokolle lassen sich abschalten, und der Zielordner ist frei wählbar.*

![Der Einstellungsbereich Datenschutz](app/docs/bilder/datenschutz.jpg)

*Was den Mac verlässt: nichts.*

## Was die neue Fassung besser macht

Alle Zahlen sind am laufenden Dienst gemessen, nicht geschätzt – jeweils gegen den
eingespielten Vorgängerstand, auf derselben Maschine und mit demselben Modell.

### Tempo

| | vorher | nachher |
|---|---|---|
| Modell-Neustarts bei 19 Anfragen | 13 | **0** |
| Antwort bis zum ersten Wort | 1188 ms | **103 ms** |
| … unter Speicherdruck | 4791–5604 ms, teils gar keine Antwort | **103 ms** |
| Antwort, während eine Übersetzung läuft | 1053–1115 ms | **678–746 ms** |
| Antworttext mit einer Zahl darin sichtbar nach | 2563–3751 ms | **sofort, Satz für Satz** |
| Frage erkannt, Median | 544 ms | **187 ms** |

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

**Offen:** neun Fehlalarme bleiben, alle aus neu formulierten Fällen derselben vier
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

### Neu in dieser Fassung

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

Nach dem Release findest du das signierte ZIP auf der [Release-Seite](https://github.com/PalescoDev/AlfredHelp/releases). Entpacke es und ziehe `dist/AlfredHelp.app` in den Programme-Ordner.

Beim ersten Start richtet AlfredHelp fehlende Komponenten ein. Dafür braucht es Internet. Für die Nutzung danach nicht.

## Voraussetzungen

- macOS 26 oder neuer und ein Apple-Chip
- 16 GB Arbeitsspeicher für `gemma3:4b`, 24 GB für `gemma3:12b`

## Datenschutz

- Mithören startet erst nach einem Klick. Der Autostart ist standardmäßig aus.
- Der Ton wird verarbeitet, aber nicht als Audiodatei gespeichert.
- Spracherkennung, Übersetzung und Antworten laufen lokal.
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
