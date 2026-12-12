# AlfredHelp 1.1.0

Diese Fassung macht die App vor allem **schneller** und **ruhiger**: Antworten
erscheinen sofort statt nach Sekunden, und die App meldet sich deutlich seltener zu
Wort, wenn gar niemand gefragt hat.

Alle Zahlen sind am laufenden Dienst gemessen, jeweils gegen den eingespielten
Vorgängerstand, auf derselben Maschine und mit demselben Modell.

## Tempo

| | 1.0.1 | 1.1.0 |
|---|---|---|
| Modell-Neustarts bei 19 Anfragen | 13 | **0** |
| Antwort bis zum ersten Wort | 1188 ms | **103 ms** |
| … unter Speicherdruck | 4791–5604 ms, teils gar keine Antwort | **103 ms** |
| Antwort, während eine Übersetzung läuft | 1053–1115 ms | **678–746 ms** |
| Antworttext mit einer Zahl darin sichtbar nach | 2563–3751 ms | **sofort, Satz für Satz** |
| Frage erkannt, Median | 544 ms | **187 ms** |

Die Ursache war in allen Fällen dieselbe: Ollama hält je Modellprozess genau ein
Kontextfenster. Frageerkennung, Übersetzung, Zusammenfassung und Antwort forderten
dasselbe Modell mit vier verschiedenen Fenstern an, und jeder Wechsel verwarf den
geladenen Prozess. Die Kontextgröße kommt jetzt aus einer einzigen Stelle. Dazu hat die
Antwort Vorrang auf dem einen Platz, und die Zusammenfassung startet erst nach zwei
Sekunden Ruhe statt mitten in einer Äußerung.

Die Antwortanzeige fror außerdem bei jeder Zahl bis zum Ende ein: Konkrete Zahlen
bleiben verborgen, bis die Antwort gegen ihre Belege geprüft ist – diese Sperre galt
aber für den gesamten Text, auch für den Teil hinter dem Aufklapppfeil. Sie gilt jetzt
feldweise, der Vorlesesatz läuft weiter.

## Treffsicherheit der Frageerkennung

| | 1.0.1 | 1.1.0 |
|---|---|---|
| Fehlalarme auf 217 Beispielen | 34 | **9** |
| Precision (Haltedatensatz) | 0,614 | **0,857** |
| Übersehene Fragen auf 241 Beispielen | 2 | **0** |
| Recall (Abstimmsatz) | 0,986 | **1,000** |
| Recall (Haltedatensatz) | 0,964 | 0,964 |

Vier Satzfamilien fehlten im Prompt vollständig: Wünsche im Konjunktiv („Wäre schön,
wenn wir das bis Freitag hätten"), Bedingungssätze mit Verb vorn („Sollte das
schiefgehen, rollen wir zurück"), Ausrufe mit Fragewort („Was für ein Aufwand") und
Zusagen („Mach ich, bis morgen hast du das"). Jede davon löste eine Antwort aus, die
niemand wollte – und belegte dabei den einzigen Ollama-Platz, auf dem die echte Antwort
entstehen sollte.

Rückversicherungen am Satzende („…, korrekt", „…, gell") lagen knapp unter der
Abkürzungsschwelle und gingen deshalb ans Modell, das sie zu Aussagen erklärte. Sie
werden jetzt ohne Modell entschieden – daher zugleich die halbierte Latenz.

Dass der Recall gleich bleibt, ist der eigentliche Punkt: die Präzision ist nicht
dadurch gestiegen, dass die App vorsichtiger wurde und echte Fragen verpasst.

**Offen:** neun Fehlalarme bleiben, alle aus neu formulierten Fällen derselben vier
Familien. Der Prompt hat die Wortlaute gelernt, nicht die Muster. Sie sind im Test
namentlich geduldet, damit kein *anderer* Fehlalarm unbemerkt dazukommt.

## Neu

- **Lesbares Transskript.** Neben den JSON-Protokollen entsteht `Transskript.md`:
  neuestes Gespräch zuerst, mit Datum, Dauer und Ausgangssprache. Das lokale Modell
  gliedert es nach Themen – es bekommt die Äußerungen nummeriert und gibt ausschließlich
  Überschriften samt Nummern zurück, nie Gesprächstext. Damit kann es nichts erfinden und
  nichts umformulieren. Stimmt eine Nummer nicht, fehlt sie oder kommt sie doppelt, fällt
  die Gliederung weg und die Datei bleibt chronologisch.
- **Nichts geht mehr verloren.** Wer die App mit einem ungesicherten Gespräch beendet,
  wird gefragt. Weil bei einem Absturz niemand mehr fragen kann, schreibt die App
  während der Sitzung alle 15 Sekunden eine Rettungskopie und bietet sie beim nächsten
  Start an.
- **Protokollordner frei wählbar.** Fällt er weg – Platte abgezogen, Ordner verschoben –,
  schreibt die App in die Vorgabe und sagt es, statt das Gespräch zu verlieren.
- **Das Overlay lässt sich überall anfassen.** Griff am oberen Rand, ziehbare Flächen
  hinter den Überschriften, und mit gedrückter Befehlstaste an jeder Stelle. Die Lage
  überlebt den Programmstart.

## Oberfläche

| | 1.0.1 | 1.1.0 |
|---|---|---|
| Elemente in der Kopfzeile | 9 | **2** |
| Felder auf der Antwortkarte | 11 | **5** |
| Orte für „letzte Äußerung beantworten" | 4 | **1** |
| Pegelanzeige sichtbar ab | 820 pt Breite | **jeder Breite** |

Zustände, die man im Gespräch umschaltet, liegen in der Menüleiste; Einstellungen in den
Einstellungen. Millisekunden und Tok/s sind von der Antwortkarte verschwunden – sie
standen neben dem Satz, den man vorlesen soll.

Der Knopf „Zum Live-Gespräch" springt nicht mehr sofort zurück: er bewegte die Liste,
doch die gebundene Rollposition zog sie beim nächsten Layout wieder weg – bei laufendem
Gespräch im Sekundentakt.

## Verlässlichkeit

| | 1.0.1 | 1.1.0 |
|---|---|---|
| Tests | 244 | **358 in 66 Suiten** |
| Mikrofon nach Gerätewechsel | stumm, ohne Hinweis | **baut sich neu auf** |
| Einrichtung auf einem Mac ohne Xcode | brach in Schritt 1 ab | **läuft durch** |
| Fremdes Ollama beim Beenden | konnte gestoppt werden | **bleibt unangetastet** |

Die Notarisierungsprüfung rief `/usr/bin/stapler` – kein Systemwerkzeug, sondern ein
`xcrun`-Platzhalter, der ohne Xcode abbricht. Auf Entwicklerrechnern war das unsichtbar;
auf jedem anderen Mac blieb die Selbstinstallation genau dort stehen. Geprüft wird jetzt
mit `spctl` und `codesign`, ohne jedes Xcode-Werkzeug.

## Datenschutz

Unverändert: Der Ton wird nie als Audiodatei gespeichert. Spracherkennung, Übersetzung,
Frageerkennung und Antworten laufen auf diesem Mac. Protokolle entstehen nur, wenn das
Mitschreiben eingeschaltet ist, und bleiben lokal.

## Installation

Für macOS 26 oder neuer mit Apple-Chip. Die App liegt im Release-Archiv unter
`dist/AlfredHelp.app`.

Konfiguration durch Francesco Vulcano (PalescoDev).
