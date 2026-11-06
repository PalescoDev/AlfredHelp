# AlfredHelp 1.0.1

## Was neu ist

- AlfredHelp prüft jetzt auch mögliche Bestätigungsfragen ohne Fragezeichen, etwa „Du hast das schon getestet“. Das lokale Modell entscheidet anhand des Gesprächsverlaufs, ob eine Bestätigung erwartet wird.
- Bei diesen unsicheren Fällen startet eine automatische Antwort erst, wenn das Modell eine vollständige Frage liefert. Zwei neue Tests decken die Erkennung und den Umgang mit Modellfehlern ab.
- Die Audioaufnahme und das Beenden einer Sitzung wurden stabilisiert. Die App fragt die Freigabe für Systemton höchstens einmal ab. Automatisches Zuhören ist standardmäßig ausgeschaltet.
- Die Antwortvorschläge nutzen den Gesprächskontext besser. Kurze Nachfragen werden bei Bedarf zu einer eigenständigen Frage ergänzt.

## Installation

Für macOS 26 oder neuer mit Apple-Chip. Die App liegt im Release-Archiv unter `dist/AlfredHelp.app`.

Konfiguration durch Francesco Vulcano (PalescoDev).
