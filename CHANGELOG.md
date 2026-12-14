# Änderungsprotokoll

Dieses Protokoll folgt [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versionsnummern richten sich nach [Semantic Versioning](https://semver.org/).

## [Noch nicht veröffentlicht]

## [1.2.0] – 2026-12-14

### Hinzugefügt

- **Eigene Unterlagen als Wissensquelle.** In den Einstellungen lässt sich ein Ordner mit `.md`-, `.txt`- und PDF-Dateien wählen. Passende Stellen gehen mit in die Antwort; alles bleibt auf dem Mac. Ohne Ordner ändert sich nichts.
- **Belegprüfung vor der Antwort.** Das Modell erfand Namen und gab Zusagen, die niemand gemacht hatte. Jetzt entscheidet es zuerst nur, ob die gefragte Angabe vorliegt. Fehlt sie, steht auf der Karte, dass der Nutzer sie klärt. Das kostet Zeit: Das erste Wort kommt im Median nach etwa 1,2 bis 1,4 statt 0,6 bis 0,7 Sekunden. Rat, Erklärungen und Begriffsfragen sind ausgenommen. In den Einstellungen lässt sich die Prüfung abschalten.
- **Unbelegte Personennamen nach „Herr“ oder „Frau“ werden verworfen**, wie schon bisher unbelegte Zahlen.
- **Gütetest für Antworten** (`app/Benchmarks/antwortguete*.json`, 69 Fälle) und zwei frische Testsätze für die Frageerkennung (151 Sätze). `app/Benchmarks/eigene_gespraeche.py` macht aus eigenen Protokollen einen privaten Testsatz außerhalb des Repos.

### Geändert

- **Satzbau-Regeln entscheiden Ausrufe, Wünsche und abgebrochene Sätze**, statt sie dem Modell zu überlassen. Fragen mit Verb vorn („Passen die in den Raum“) und solche, die auf „an“, „ein“ oder „das“ enden, gehen nicht mehr verloren.
- **Die Gegenprüfung eindeutiger Fragen entfällt.** In 136 gemessenen Fällen verwarf sie nichts, belegte aber jedes Mal rund 0,6 Sekunden den einen Ollama-Platz.
- **Die fertige App enthält keine Dateipfade des Baurechners mehr.** `build.sh` entfernt die Debug-Einträge vor dem Signieren.

### Gemessen

Alter und neuer Stand mit `gemma3:4b` auf demselben Mac. An den frischen Sätzen wurde nichts abgestimmt.

| | vorher | nachher |
|---|---|---|
| Antworten bestanden, frischer Satz (69) | 47,8 % | 87,0 % |
| … ohne Fragen zu Unterlagen (54) | 55,6 % | 83,3 % |
| Antworten bestanden, Abstimmsatz (138) | 71,7 % | 96,4 % |
| Fehlalarme, frischer Satz (56) | 7 | 1 |
| Übersehene Fragen, frischer Satz (56) | 13 | 4 |
| Fehlalarme, Haltedatensatz (217) | 9 | 1 |
| Erstes Wort der Antwort, Median | 601–675 ms | 1216–1410 ms |

### Berichtigt

- Die Angabe „Entscheidung bis Median 544 → 187 ms“ zu 1.1.0 führte in die Irre: Der Median sank vor allem, weil mehr Sätze ohne Modell entschieden wurden. Auch wurden die 103 ms bis zum ersten Wort nie unter Speicherdruck gemessen. Verglichen wurde mit einem Zwischenstand der Entwicklung, nicht mit 1.0.1.

## [1.1.0] – 2026-12-12

### Behoben

- **Antworten kommen jetzt sofort statt nach fünf Sekunden.** Dient ein Modell mehreren Rollen – der Normalfall, sobald nur ein Modell installiert ist –, forderten Frageerkennung, Übersetzung, Zusammenfassung und Antwort dasselbe Modell mit vier verschiedenen Kontextgrößen an. Ollama hält je Modellprozess genau eine und verwarf den geladenen Prozess bei jedem Wechsel; `keep_alive` hilft dagegen nicht. Gemessen am echten Dienst: **13 Modell-Neustarts bei 19 Anfragen, Antwort bis erstes Wort 1188 ms – danach 0 Neustarts und 103 ms.** Im Betrieb unter Speicherdruck waren es vorher 4791 bis 5604 ms, und die Antwort fiel dort auch ganz aus. Die Kontextgröße kommt jetzt aus einer Stelle, `AppSettings.contextTokens(forModel:)`. Bei zwei verschiedenen Modellen ändert sich nichts: das Hilfsmodell behält sein knapperes Fenster, weil es seinen Prozess mit niemandem teilt.
- **Die Selbstinstallation konnte auf einem fremden Mac nie gelingen.** Die Notarisierungsprüfung rief `/usr/bin/stapler`, und der Kommentar daneben behauptete, das sei ein Systemwerkzeug. Es ist ein `xcrun`-Platzhalter: er hängt an `libxcselect` und teilt seinen Inode mit `xcodebuild` und der übrigen Xcode-Familie. Ohne Xcode bricht er mit „requires Xcode" ab, womit die Einrichtung in Schritt 1 stehenblieb – auf Entwicklerrechnern unsichtbar. Geprüft wird jetzt mit `spctl` und `codesign -R "=anchor apple generic and notarized"`, also ohne jedes Xcode-Werkzeug.
- **Das Mikrofon verstummte bei jedem Gerätewechsel endgültig und ohne Hinweis.** Das Eingabeformat wurde einmal gelesen und der Tap damit installiert; danach reagierte nichts auf eine Konfigurationsänderung. AirPods ein- oder ausstecken, das Eingabegerät wechseln oder den Deckel schließen ließ den Tap verstummen, während die Oberfläche weiter „Aktiv" zeigte. Einen Wächter gab es nur für den Systemton. Der Tap wird jetzt neu aufgebaut, mit 250 ms Entprellung gegen die Benachrichtigungsschauer.
- **Ein fremdes Ollama konnte adoptiert und beim Beenden gestoppt werden.** „Eigen" hieß nur „neue PID" – ein Zeitfenster von Sekunden ohne Beweis, dass der eigene Aufruf den Start verursacht hat. Aktualisiert Ollama sich gerade selbst, traf es die falsche Instanz. Jetzt zählt zusätzlich der Startzeitpunkt des Prozesses, und adoptiert wird nur, wenn vorher keine Instanz lief. Dazu: ein verdrängtes, schon vorhandenes Ollama wird nicht mehr gelöscht, `forceTerminate` nach zwei Sekunden ist gestrichen, und ein eigener Dienst wird nach einem Absturz wiedererkannt statt verwaist weiterzulaufen.
- **Die Antwort hat Vorrang auf dem einen Ollama-Platz.** Der Runner bedient einen Platz; vier Rollen drängelten sich darauf, geordnet war nur die Übersetzung – und die war strukturell zuerst dran. Gemessen: Antwort allein erstes Token nach 679 ms, mit kurz vorher gestarteter Übersetzung 1053–1115 ms, jetzt 678–746 ms. **350 bis 410 ms gespart bei jeder automatisch beantworteten Frage.** Die Zusammenfassung startet nicht mehr mitten in einer Äußerung, sondern erst nach zwei Sekunden Ruhe; ihre Kollisionskosten von 7,8 s bleiben, aber sie trifft weit seltener.
- **Eine unlesbare Zusammenfassung wurde ab dann bei jeder Äußerung wiederholt** – ein 7,6-Sekunden-Aufruf, dauerhaft, auf dem Platz, auf dem die Antworten entstehen, und ohne eine einzige Protokollzeile. Weil die Scheibe mitwuchs, lief sie eher in den Token-Deckel, womit die schließende Klammer fehlte und der Fehler sich selbst fütterte. Jetzt mit Protokoll, Zähler und Abbruch nach zwei Fehlschlägen.
- **Eine leer zurückkommende Übersetzung endete ohne Abschluss**, ohne Protokoll und mit einem nie fertigen Teiltext auf dem Schirm. Sie fällt jetzt auf das Original zurück.
- **`build.sh` fiel bei jedem Signierfehler still auf eine Signatur ohne Hardened Runtime zurück** und meldete trotzdem „Fertig". Da die Signatur die TCC-Identität bestimmt, war das eine Fehlersuche, die sich als Audioproblem tarnt. Der Ausweichaufruf ist weg und das Flags-Feld wird nachgelesen.

### Geändert

- **Die Oberfläche hat jetzt einen Ort je Sache.** „Letzte Äußerung beantworten" gab es an vier Stellen, die Antwortlatenz an drei; zwei Schalter standen doppelt unter verschiedenen Namen für denselben Wert. Zustände, die man im Gespräch umschaltet, liegen in der Menüleiste, Einstellungen in den Einstellungen – das Überlaufmenü im Overlay entfällt. Die Kopfzeile trägt statt neun Elementen zwei: Start/Stopp und ein Statusfeld mit dem Pegel, der vorher erst ab 820 pt Breite sichtbar war, also gerade im schmalen Seitenstreifen nicht. Die Antwortkarte trägt statt elf fünf; Millisekunden und Tok/s sind weg, der Originalwortlaut liegt im Aufklapper, und „unsichere Grundlage" ist ein Zeichen am Rand statt einer Zeile. Modellinterna liegen hinter „Für Fortgeschrittene", das Kontextfenster mit einem Hinweis, was eine Änderung auslöst.
- **Der Core-Audio-Tap bricht nach drei Fehlversuchen ab** statt alle drei Sekunden unbegrenzt weiterzuversuchen und denselben Hinweis zwanzigmal pro Minute zu senden. Sein Echtzeit-Rückruf nimmt keine Sperre mehr. Die Kanalzusammenführung rechnet die Kanalzahl heraus und steht nur noch einmal im Code – vorher hätte ein verschachtelter Stereopuffer die Erkennung still getötet, ohne dass ein Wächter angeschlagen hätte.
- **Der CI-Riegel prüft die SDK-Fassung statt der Systemfassung des Läufers**, denn die Anforderung des Pakets ist eine SDK-Anforderung; der Lauf hängt am festen Abbild `macos-26` statt am wandernden `latest`.
- **Der Kommentar zur „Rechenklippe bei 1024 Token" war falsch.** Nachgemessen steigt die Promptverarbeitung linear mit 0,87 ms je Token; die Grenze bei 1024 ist eine KV-Cache-Grenze. Der Benchmark der Frageerkennung gab dem Modell außerdem eine einzige Kontextzeile, während die App bis zu acht schickt – das bewachte Plateau beschrieb einen Prompt, den die App nie verschickt hat.

### Behoben

- **Eine einzige Ziffer fror die Antwortanzeige bis zum Ende ein.** Konkrete Zahlen bleiben verborgen, bis die vollständige Antwort gegen ihre Belege geprüft ist – diese Sperre prüfte aber den gesamten bisherigen Text samt des Teils hinter dem Aufklapppfeil. Sobald dort irgendwo eine Ziffer stand, wurde kein Zwischenstand mehr veröffentlicht. Gemessen: erstes Token nach 679 ms, sichtbarer Text erst nach 2563 bis 3751 ms. Da Antworten auf Status- und Terminfragen fast immer eine Zahl enthalten, war das der Normalfall. Die Sperre gilt jetzt feldweise: ein ziffernfreier Vorlesesatz läuft weiter, nur die Details warten. Zugleich fehlte `timeToFirstWordMilliseconds` bei genau diesen Antworten, weil der Zeitpunkt nur innerhalb der Sperre gesetzt wurde – er hängt jetzt am ersten erzeugten Wort statt an der Erlaubnis, es zu zeigen.
- **Das Aufwärmen wärmte nichts auf.** `OllamaClient.warmUp` sendete keine `options` und lud das Modell mit Ollamas Standardfenster – die erste echte Anfrage verwarf es sofort wieder. Es sendet jetzt dieselbe Kontextgröße mit, die danach verlangt wird.
- **Eine umformulierte Frage reißt keinen Ladevorgang mehr ab.** Löste die Frageerkennung eine Rückfrage auf, wurde der laufende Antwortaufruf abgebrochen und neu gestellt. Bei kaltem Modell verwirft das den gesamten Ladevorgang – im Protokoll `client connection closed before llama-server finished loading`, HTTP 499 – und der Neustart bezahlt ihn ein zweites Mal. Der Austausch wartet jetzt auf das erste Token, denn ein Token beweist, dass das Modell geladen ist. Der alte Aufruf läuft dabei absichtlich nicht weiter: Ollama bedient pro Modell nur einen Platz, die neue Anfrage würde sich dahinter einreihen.
- **Das Overlay ließ sich nur an einer einzigen Stelle anfassen.** `isMovableByWindowBackground` greift nur, wenn ein Klick bis zum Fensterhintergrund durchkommt; Knöpfe, Statuspillen, Rollbereiche und Textzeilen fingen ihn fast überall ab. Übrig blieb die Lücke neben dem `Spacer` in der Kopfzeile. Neu sind ein sichtbarer Griff am oberen Rand, ziehbare Flächen hinter der Kopfzeile und den Spaltenüberschriften sowie Ziehen an **jeder** Stelle, solange die Befehlstaste gedrückt ist. Knöpfe behalten ihren Klick: die Ziehflächen liegen hinter den Bedienelementen, und die Befehlstasten-Fläche existiert für die Maus nur bei gedrückter Taste.
- **Eine verschobene Fensterlage überlebt den Programmstart.** `saveFrame()` stand allein in `hide()`. Wer das Fenster zog und die App beendete, fand es beim nächsten Start wieder unten rechts. Verschieben und Größenänderung werden jetzt sofort gemerkt.

### Geändert

- Der Vertrag „Kontextualisierte Frage ersetzt den laufenden Ollama-Prompt" verlangt den Austausch nicht mehr sofort, sondern sobald der laufende Aufruf sein erstes Token geliefert hat. Dass er bis dahin nicht abgerissen wird, hält ein eigener Test fest. Beide Hälften liegen in `AutoAnswerRegressionTests.swift` und `PipelineTests.swift`.

### Hinzugefügt

- **Ein lesbares Transskript neben den Protokollen.** Neben den JSON-Dateien entsteht `Transskript.md`: neuestes Gespräch zuerst, mit Datum, Dauer, Zahl der Äußerungen und Ausgangssprache. Die Datei wird bei jedem Speichern vollständig neu erzeugt statt fortgeschrieben – so kann sie nicht doppelt schreiben oder aus der Sortierung laufen, und das JSON bleibt die Quelle. Scheitert sie, geht kein Gespräch verloren. Der Originalwortlaut steht nur da, wo er von der Übersetzung abweicht.
- **Das lokale Modell gliedert das Transskript nach Themen.** Es bekommt die Äußerungen nummeriert und gibt ausschließlich Überschriften samt Nummern zurück, nie Gesprächstext; gerendert wird aus den echten Äußerungen. Damit kann es nichts erfinden und nichts umformulieren. Stimmt eine Nummer nicht, fehlt sie oder kommt sie doppelt, fällt die ganze Gliederung weg und die Datei bleibt chronologisch. Ein Abschnitt fasst mindestens zwei Äußerungen – Überschriften über einzelnen Sätzen sagen weniger als der Satz. Vier Läufe gegen `gemma3:4b` ergaben dieselbe Einteilung, 6,9 s kalt und 4,2 s warm.
- **Rückfrage beim Beenden und Rettung nach einem Absturz.** Wer die App mit einem noch ungesicherten Gespräch beendet, wird gefragt: speichern und beenden, ohne Speichern beenden, oder abbrechen. Weil bei einem Absturz niemand mehr fragen kann, schreibt die App während der Sitzung alle 15 Sekunden eine Rettungskopie und bietet sie beim nächsten Start an. Beim ordentlichen Beenden wird die Kopie entfernt. Wer das Mitschreiben abgeschaltet hat, bekommt weder Rettungskopie noch Rückfrage.
- **Der Protokollordner ist frei wählbar.** In den Einstellungen unter „Protokolle" stehen Pfad, Zahl der gesicherten Gespräche und die Knöpfe „Ordner wählen …", „Vorgabe" und „Im Finder zeigen". Fällt der Ordner weg – Platte abgezogen, Projekt verschoben –, schreibt die App in die Vorgabe und sagt es; die Einstellung bleibt stehen. Bereits gesicherte Gespräche werden nicht verschoben.

### Behoben

- **Der Knopf „Zum Live-Gespräch" sprang sofort wieder zurück.** `scrollTo` bewegte die Liste, doch `.scrollPosition(id:)` hielt weiter die alte Zeile und zog sie beim nächsten Layout zurück – bei laufendem Gespräch im Sekundentakt. Der Knopf setzt jetzt die gebundene Position selbst. Zusätzlich beendete das Zurückspringen durch seine eigene Bewegung das Folgen wieder: während des Sprungs ignoriert die App die Rollphase.
- **Die Frageerkennung hielt jede dritte Aussage für eine Frage.** Vier Satzfamilien fehlten im Prompt vollständig: Wünsche im Konjunktiv („Wäre schön, wenn wir das bis Freitag hätten"), Bedingungssätze mit Verb vorn („Sollte das schiefgehen, rollen wir zurück"), Ausrufe mit Fragewort („Was für ein Aufwand") und Zusagen („Mach ich, bis morgen hast du das"). Außerdem entscheidet bei einem abgebrochenen Satz jetzt das letzte Wort statt einer Pauschalregel: „Und danach" schließt ab und ist eine Frage, „Wie viele" wartet auf ein Substantiv und ist ein Abbruch. Gemessen auf 217 bis dahin nie gemessenen Beispielen: **Precision 0,614 → 0,857, Fehlalarme 34 → 9**, Trefferquote unverändert 0,964.
- **Rückversicherungen am Satzende blieben stumm und kosteten Zeit.** „…, korrekt" und „…, gell" lagen knapp unter der Abkürzungsschwelle, gingen deshalb ans Modell – und wurden dort zu Aussagen erklärt. Sie werden jetzt ohne Modell entschieden. Auf dem Abstimmsatz steigt die Trefferquote auf **1,000**, und der Modellaufruf entfällt.
- **Die schlanken Prompts der Sofort- und Bestätigungsstufe kannten die vier Familien nicht** und waren damit im Livebetrieb schlechter als die Stufe dahinter. Jetzt nachgezogen, im Stil der jeweiligen Stufe statt als Kopie: die Bestätigungsstufe kommt mit einem Satz plus einem durchgerechneten Beispiel aus (289 Token gegen 1151 der vollen Stufe).
- **Tests schrieben in den echten Protokollordner des Nutzers.** `ArchiveTests` legte seine Dateien unter `~/Library/Application Support/AlfredHelp/Protokolle` ab. Jeder Testlauf bekommt jetzt ein eigenes temporäres Verzeichnis.
- **Halb so viele Protokolle ließen sich nicht mehr lesen.** Der erzeugte Decoder verlangte `erstelltMit`, obwohl das Feld einen Vorgabewert hat – ältere Dateien ohne dieses Feld fielen stillschweigend aus der Übersicht. Fehlende Felder werden jetzt übersprungen.

### Gemessen

- **Verglichen wurde mit einem eingespielten Zwischenstand der Entwicklung**, nicht mit 1.0.1: dieselbe Maschine, dasselbe Modell, dieselben Datensätze.

| | vorher | nachher |
|---|---|---|
| Fehlalarme (217 Fälle) | 34 | 9 |
| Precision Haltedatensatz | 0,614 | 0,857 |
| Übersehene Fragen (241 Fälle) | 2 | 0 |
| Recall Abstimmsatz | 0,986 | 1,000 |
| Recall Haltedatensatz | 0,964 | 0,964 |

- Der Haltedatensatz wuchs von 182 auf 217 Beispiele und wurde zuvor nie gemessen. Neun Fehlalarme bleiben, alle aus neu formulierten Fällen derselben vier Familien: der Prompt hat die Wortlaute gelernt, nicht die Muster. Sie sind namentlich geduldet, damit kein *anderer* Fehlalarm unbemerkt dazukommt.
- **358 Tests in 66 Suiten**, Release-Bau mit `-warnings-as-errors`.

## [1.0.1] – 2026-11-05

### Behoben

- **Bestätigungsfragen ohne Fragezeichen werden besser erkannt.** Bei Aussagen, die als Rückfrage gemeint sein könnten, prüft das lokale Modell den Gesprächsverlauf vor einer automatischen Antwort.

- **Der Release-Build funktioniert wieder mit Swift 6.3.** Wartende ScreenCaptureKit-Aufrufe werden korrekt gesammelt und fortgesetzt.
- **Der Start fragt keine Freigabe mehrfach ab.** Die ScreenCaptureKit-Anfrage läuft höchstens einmal; spätere Änderungen öffnest du in den Systemeinstellungen. Core Audio wird nicht still beim Programmstart geprüft. Ein stiller Ausgang gilt nicht mehr als bewiesene Ablehnung.
- **Automatisches Zuhören ist jetzt freiwillig.** Es ist standardmäßig ausgeschaltet. Ein einmaliger Umzug übernimmt bestehende Einstellungen und schaltet den alten Standard ab. Die Bundle-ID bleibt stabil; macOS-Freigaben können bei gleicher Signatur weitergelten.
- **Ein fehlgeschlagener Audiostream bleibt nicht als aktive Sitzung stehen.** Erschöpfte Wiederherstellungsversuche stoppen die Sitzung mit einem sichtbaren Fehler. Wiederholungen sind begrenzt und werden erst nach stabiler Ausgabe zurückgesetzt.
- **Abbrüche und Fristen beenden auch wartende Abläufe.** Ollama-Warteaufrufe und Sprachasset-Installationen geben den Aufrufer zeitnah frei; ungültige Ollama-Zeitlimits starten keine Netzwerkanfrage. Ein Modell-Pull gilt erst nach bestätigtem Erfolg als fertig.
- **Gleichzeitige Einrichtung startet keine doppelten Installationen.** Bootstrap-Aufrufe werden zusammengeführt und Stoppen während eines Downloads hält keine Sitzung offen.
- **Ollama folgt jetzt dem Lebenszyklus der App.** Beim regulären Beenden wird erst die aktive Sitzung abgeschlossen. Danach stoppt AlfredHelp nur den eigenen Ollama-Prozess. Bereits laufende fremde Instanzen bleiben unangetastet. Eine Sperre verhindert, dass ein später Start- oder Wiederherstellungsversuch Ollama während des Beendens neu startet.
- **Stoppen und Zurücksetzen verlieren keine Äußerungen mehr.** Letzte Spracherkennungsergebnisse, Satzverknüpfung und Zustellung werden vor dem Archivieren oder Leeren in Reihenfolge abgeschlossen.
- **Beim Beenden der Tonaufnahme bleibt das letzte Erkennungsergebnis erhalten.** Der Ergebnisempfänger wird nach Abschluss der Analyse abgewartet und nicht abgebrochen.
- **Abgebrochene Fragenerkennung behält ihren erkannten Status.** Die eindeutigen Kennungen für Frage, keine Frage und unvollständigen Satz bleiben auch in einer gekürzten JSON-Antwort erhalten. Nicht erkennbare Ausgaben nutzen einen abgesicherten Ersatzweg.
- **Fragen werden geordnet, ohne ältere brauchbare Treffer zu verlieren.** Eine spätere Aussage verwirft eine frühere Frage erst, wenn sie selbst als Frage bestätigt ist. Unsichere Erkennung kann das Modell nicht über Sofort- oder Zeitüberschreitungspfade umgehen.
- **Verknüpfte Fragen werden dem Modell nicht doppelt übergeben.** Die aktuelle Äußerung und die darin enthaltenen vorherigen Satzteile werden anhand ihrer Identität ausgeschlossen. Frühere gleichlautende Äußerungen bleiben verfügbar.
- **Strukturierte Antworten schlagen sichtbar und vorsichtig fehl.** JSON und Codeblöcke erscheinen nicht während der Ausgabe. Lesbare Teilergebnisse bleiben bei einem Übertragungsfehler erhalten. Fehlender Kontext senkt die Sicherheit; unbelegte Zahlen werden zur Prüfung gegen den Wortlaut markiert.
- **Antworten finden relevante ältere Fakten wieder.** Namen, auffällige Begriffe und Zahlen können frühere Aussagen innerhalb des Tokenlimits erneut einbringen. Zusammenfassungen holen keine später korrigierten Fakten zurück.
- **Alte Übersetzungs- und Zusammenfassungsaufträge überleben keinen Gesprächsneustart.** Beide Abläufe nutzen jetzt Sitzungs- oder Auftragskennungen. Regressionstests prüfen die zuvor möglichen Überschneidungen.
- **Umformulierte Fragen erreichen das Antwortmodell.** Erweitert die Fragenerkennung eine Rückfrage wie „Und warum?“, wird die vorläufige Modellanfrage durch eine mit der vollständigen Frage ersetzt.
- **Fehlgeschlagene Antworten blockieren keine Wiederholung mehr.** Eine Frage gilt erst nach erfolgreicher Antwort als beantwortet.
- **Mikrofonbetrieb und schnelle Einstellungsänderungen bleiben konsistent.** Ist Systemton ausgeschaltet, wird dessen Freigabe nicht mehr verlangt. Starts lassen sich abbrechen; Änderungen und Neustarts werden geordnet.
- **Release-Kennung und Installationsprüfung sind vollständig.** Release-Builds übernehmen Tag und Buildnummer. Entwickler-ID-Signaturen erhalten einen sicheren Zeitstempel; heruntergeladene Ollama-Pakete müssen zusätzlich Gatekeepers Notarisierungsprüfung bestehen.
- **Beim Beenden wird die Sitzung jetzt tatsächlich gestoppt.** `applicationWillTerminate` startete eine Aufgabe und wartete auf eine Sperre. Da `AppModel` auf dem Hauptakteur läuft, blockierte die Wartezeit genau den Akteur, den die Aufgabe brauchte. Die Aufnahme lief weiter und das Protokoll wurde nicht gespeichert. Das Beenden nutzt jetzt `applicationShouldTerminate` mit `.terminateLater`.
- **Datenrennen bei den Transkribierern sind behoben.** `systemTranscriber` und `microphoneTranscriber` wurden ohne Sperre beschrieben, aber vom Audiothread gelesen. Beide Zugriffe sind jetzt geschützt. Der Audiocallback liest die Transkribierer nicht mehr; die Aufnahmefunktion hält ihre Referenz.
- **Überlappende Starts bauen keine doppelten Aufnahmeketten mehr.** `isRunning` wurde erst am Ende von `bringUp()` gesetzt. Der frühe Schutz in `start()` griff deshalb während des mehrsekündigen Starts nicht. Die erste Kette blieb unerreichbar und hielt ihre Reservierung für das Sprachmodell bis zum Prozessende.
- **Stoppen während des Starts wird nicht mehr ignoriert.** Der Wunsch zu stoppen wird gespeichert und nach Abschluss des Starts ausgeführt. `restart()` berücksichtigt einen laufenden Start, damit Sprach- oder Quellenwechsel nicht verloren gehen.
- **Kein Audiostream läuft nach `stop()` weiter.** Die Einrichtung von `SCStream` ist asynchron. Ein Stop während des Starts konnte vom abgeschlossenen Start überschrieben werden; der Stream lief weiter und die macOS-Aufnahmeanzeige blieb an. Ein Generationszähler macht überholte Starts ungültig.
- **Die Berechtigungsprüfung folgt der gewählten Audioquelle.** Zuvor wurde immer die Bildschirmaufnahme geprüft, obwohl der Core-Audio-Prozess-Tap eine Audioaufnahmefreigabe benötigt. Prüfung, Sitzung und Sprung zu den Systemeinstellungen richten sich nun nach der Einstellung.
- **Der Installierer löscht eine vorhandene Ollama-Installation nicht mehr bei einem fehlgeschlagenen Umzug.** Die bestehende Installation wird zuerst beiseitegelegt und erst verworfen, wenn die neue am Ziel liegt.
- **Die Signaturprüfung nutzt jetzt einen einzelnen `codesign -R`-Ausdruck** statt eines Textvergleichs mit der Ausgabe von `codesign -dv`.
- **Fehler beim Aufwärmen werden nicht mehr verschluckt.** Ein fehlendes Modell zeigte sich zuvor erst mitten im Gespräch bei der ersten echten Frage.

### Geändert

- **Das Gesprächsfenster passt sich jetzt als schmale Seitenleiste an.** Gespräch und Antworten haben eigene Überschriften, Zähler und Statusanzeigen. Im schmalen Layout wechselt eine Auswahl zwischen den Bereichen und markiert ungesehene Antworten.
- **Das Mitlesen lässt sich steuern.** Manuelles Scrollen pausiert das automatische Nachführen. Schaltflächen springen zum neuesten Inhalt; gleichzeitige Teilresultate von Mikrofon und Systemton werden beide angezeigt. Die Einstellung bleibt auch bei Größenänderungen erhalten.
- **Die Oberfläche erklärt den nächsten Schritt.** Start, Aufnahme, Warten auf eine Frage, fehlende Modelle, Überarbeitung und Fehler haben eigene Hinweise. Fehlerkarten können die genaue Kontextfrage erneut senden; doppelte Antwortaufträge werden sofort blockiert.
- **Die Barrierefreiheit berücksichtigt macOS-Anzeigeeinstellungen.** Das Fenster beachtet „Bewegung reduzieren“, „Transparenz reduzieren“ und erhöhten Kontrast, erhält VoiceOver-Fokus beim Scrollen, meldet fertige Antworten und Probleme und beschriftet Ton, Modelle und Live-Text.
- **Das schwebende Fenster bleibt nach Monitorwechseln erreichbar.** Gespeicherte und sichtbare Positionen werden auf einen verfügbaren Bildschirm begrenzt.
- **Die gestreamte Antwortausgabe ist nicht mehr quadratisch langsam.** Bisher wurde bei jedem Token der gesamte Text erneut verarbeitet. Das blockierte Aufnahme und Übersetzung bei kritischer Latenz. Eine inkrementelle Formatierung erkennt den Trennpunkt einmalig; Änderungen werden höchstens alle 50 ms gesendet. Tests sichern das bisherige, bytegleiche Ergebnis.
- Spitzenerkennung und Kanalzusammenführung nutzen `Accelerate` (`vDSP`) statt Schleifen pro Tonprobe.
- `WindowPrivacy` folgt dem Ereignislauf nur, wenn die Einstellung aktiv ist, und beobachtet nur noch `beforeWaiting`.
- `.unsafeFlags(["-Onone"])` wurde aus `Package.swift` entfernt. Die Einstellung war im Debug-Build wirkungslos, verhinderte aber, `AlfredHelpCore` als Paketabhängigkeit zu verwenden.
- Eine verworfene Antwort ist jetzt ein eigenes `answerDiscarded`-Ereignis statt einer `answerFinished`-Karte mit dem Text „verworfen“ über die Modulgrenze hinweg.
- Die Stilleprüfung liegt jetzt als testbares `SilenceGate` außerhalb von `SourceTranscriber`.

### Hinzugefügt

- **Zerlegte Sätze werden wieder zusammengesetzt.** Eine gesprochene Frage kommt häufig in zwei oder drei abgeschlossenen Teilen an. Bisher wurde nur der letzte Teil beurteilt. `UtteranceStitcher` kann bis zu vier Teile verbinden. Sichtbar abgeschnittene Teile warten höchstens `continuationFlushSeconds` (2,6 s); ein fehlender Punkt wird nur ergänzt, wenn die Erkennung zwischen den Teilen weniger als 0,6 s Stille meldet. Beide Zeitfenster werden bei `swift test` gegen neue Daten geprüft. Antworten, die schon möglich sind, werden nicht verzögert.
- **`app/Benchmarks/satzzusammenfuehrung.json`** enthält 45 markierte Folgen von Erkennungsteilen samt Zeitpositionen: abgebrochene Teile, Satzmitten, Wiederholungen, Dreierketten, mehrere Sätze pro Block und Teile, die getrennt bleiben müssen.
- **Beim Verbinden werden Wiederholungen entfernt.** Die Erkennung wiederholt mitunter bereits gelieferte Wörter. Der überlappende Teil wird aus dem zweiten Fragment entfernt; Satzzeichen des ersten Fragments bleiben erhalten. Ein einzelnes gemeinsames Funktionswort wird nicht entfernt. Dieselbe Funktion läuft bereits in `UtteranceAssembler`, damit Wiederholungen nicht im Protokoll landen.
- **Mehrere Sätze zählen nicht mehr als eine einzige Frage.** `TextUtilities.questionFocus` beschränkt die Frage auf Sätze, die tatsächlich etwas fragen. Der Rest bleibt als Kontext verfügbar.
- **Überholte Antwortkarten werden ausdrücklich verworfen.** Ein abgebrochener Antwortstrom blieb zuvor bis zum Ende der Sitzung unvollständig stehen. Bei einer vollständigeren Folgefrage wird jetzt die alte Karte entfernt.
- **Die Regelerkennung erfasst bisher übersehene Frageformen.** Dazu gehören indirekte Fragen, Aufforderungen als Aussage, mehrteilige Anhängsel ohne Fragezeichen, elliptische Rückfragen mit Präposition, trennbare deutsche Verben und Nebensätze. Auf den früheren 162 Beispielen bleibt die Trefferquote bei 1,000 ohne sofortige Fehlalarme; die Präzision der Regeln steigt von 0,961 auf 0,971. Der vollständige Ablauf mit `gemma3:4b` steigt von 0,961/0,990 auf 0,970/0,990. Die Latenz bleibt unverändert.
- **79 markierte Beispiele** ergänzen `app/Benchmarks/frageerkennung.json` (162 → 241): 50 Fragen, 25 Aussagen und 4 Satzfragmente. Die Aussagen prüfen gezielt die neuen Regeln. Im gesamten Datensatz liegt die Trefferquote bei 1,000 und die Präzision bei 0,968; die fünf übrigen Fehlalarme liegen im einstellbaren 0,40-Bereich.
- **Neue Antwortkarten machen sich bemerkbar.** Sie gleiten ein und erhalten zwei Sekunden lang einen Akzentrand. Ohne Ton und Blinken.
- **Probleme bleiben in der Hinweisleiste sichtbar**, bis sie ablaufen, und werden nicht von einer harmlosen Meldung verdrängt.
- **`⌥⌘A` erklärt, wenn die Aktion nicht möglich ist.** Schaltfläche und Menüpunkt verwenden denselben Aktivierungsstatus; ohne aktive Sitzung erscheint ein Hinweis.
- **AlfredHelp startet Ollama bei Bedarf neu**, statt Nutzende zum manuellen Start aufzufordern.
- Die inaktive Schaltfläche „Fertig“ bei der Ersteinrichtung zeigt jetzt den noch fehlenden Schritt.
- **30 Tests** prüfen Antwortstrom, `cleanModelText`, Neuabtastung, Stilleprüfung und den Ollama-NDJSON-Parser mit einem simulierten Transport. Der Testumfang stieg von 97 auf 127, mit 11 weiteren Tests zur Fragenerkennung auf 138. Die Satzverknüpfung ergänzte 24 Tests auf 162.
- **CI prüft jetzt die macOS-Version,** erklärt SDK-Fehler verständlich, berücksichtigt Swift im Cache-Schlüssel und behandelt Compilerwarnungen im Release-Build als Fehler.

## [1.0.0] – 2026-08-11

Erste Veröffentlichung.

### Hinzugefügt

- **Ersteinrichtung ohne manuelle Schritte.** Fehlen Ollama, ein Sprachmodell oder Spracherkennungsdaten, lädt AlfredHelp sie beim Start. Ollama wird vor der Installation anhand der Entwickler-ID-Signatur und Team-ID geprüft. Ohne Administratorrechte wird `~/Applications` verwendet. Abschaltbar unter *Einstellungen › Modelle › Dienst*.
- **Systemtonaufnahme** über ScreenCaptureKit, unabhängig von der abspielenden App. Alternativ steht ein Core-Audio-Prozess-Tap bereit.
- **Live-Übersetzung ins Deutsche**, Satz für Satz und fortlaufend.
- **Zweistufige Fragenerkennung:** zuerst feste Regeln, bei unklaren Fällen das Sprachmodell. Präzision und Trefferquote liegen bei 1,000 auf 162 markierten deutschen und englischen Beispielen.
- **Antwortkarten** mit einem vorlesbaren Satz und ausklappbarer Begründung.
- **Manuelle Antwort als Rückfallebene:** Jede Äußerung der Gegenseite lässt sich anklicken, unabhängig von der automatischen Erkennung.
- **Gesprächskontext** aus fortlaufender Zusammenfassung und den letzten Äußerungen im Wortlaut.
- **Bei Bildschirmfreigaben unsichtbar**, prüfbar mit `--privacy-check`.
- **Modellauswahl mit Messwerten** statt Werbeversprechen, gespeist aus `app/Benchmarks/benchmark.py`.
- Kommandozeilenprüfungen: `--selftest`, `--audio-diagnose`, `--audio-watch`, `--audio-devices`, `--capture-probe`, `--transcribe-test`, `--recognition-latency` und `--privacy-check`.

### Gemessen

- Die Erkennungszeit nach dem Sprechen sank von 4.451 ms auf **782 ms**, indem der Abschluss am Tonpegel statt an der Textvermutung ausgerichtet wurde.
- Mit `gemma3:4b` als Hilfsmodell dauerte die Fragenerkennung 375 ms statt 881 ms mit `gemma3:12b`; zugleich sank die Zahl der Erkennungsfehler um einen.

[Noch nicht veröffentlicht]: https://github.com/PalescoDev/AlfredHelp/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/PalescoDev/AlfredHelp/releases/tag/v1.2.0
[1.1.0]: https://github.com/PalescoDev/AlfredHelp/commit/6da578c3383f7f18c47cb692c9ce1f908aa4f938
[1.0.1]: https://github.com/PalescoDev/AlfredHelp/releases/tag/v1.0.1
[1.0.0]: https://github.com/PalescoDev/AlfredHelp/releases/tag/v1.0.0
