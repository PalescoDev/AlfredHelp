import Testing
import Foundation
@testable import AlfredHelpCore

/// Ein eigener Ordner je Test – die echten Protokolle des Nutzers bleiben
/// unberührt.
///
/// `SessionArchive.directory` ist prozessweit, und Testsuiten laufen
/// nebenläufig. Die Sperre stellt sicher, dass immer nur ein Test die
/// Überschreibung hält; danach wird der Ausgangszustand wiederhergestellt.
enum ArchiveSandbox {

    private static let lock = NSLock()

    /// Gibt den Protokollordner innerhalb des Sandkastens weiter.
    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        lock.lock()
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTests-\(UUID().uuidString)", isDirectory: true)
        SessionArchive.overrideSupportDirectory(support)
        let directory = SessionArchive.directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            SessionArchive.overrideSupportDirectory(nil)
            try? FileManager.default.removeItem(at: support)
            lock.unlock()
        }
        return try body(directory)
    }

    /// Sandkasten **mit** eingestelltem Protokollordner.
    ///
    /// `withTemporaryDirectory` prüft den Normalfall ohne Einstellung – dort
    /// hat die Überschreibung Vorrang und die Einstellung wird gar nicht
    /// gelesen. Für die Einstellung selbst braucht es beides: einen
    /// ausgetauschten Application-Support-Stamm, damit die *Vorgabe* im
    /// Sandkasten liegt und nicht in den echten Protokollen, und eine
    /// vorgegebene Einstellung, damit der Test nicht von `UserDefaults` des
    /// Entwicklers abhängt.
    ///
    /// `pathForSupport` bekommt den Sandkastenstamm und liefert den Wert, der
    /// in der Einstellung stehen soll – leer für „Vorgabe“.
    static func withConfiguredFolder<T>(
        _ pathForSupport: (URL) -> String,
        _ body: (_ configured: URL, _ fallback: URL) throws -> T
    ) rethrows -> T {
        lock.lock()
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTests-\(UUID().uuidString)", isDirectory: true)
        SessionArchive.overrideSupportDirectory(support)
        var settings = AppSettings()
        settings.transcriptFolderPath = pathForSupport(support)
        SessionArchive.overrideSettings(settings)
        let fallback = SessionArchive.defaultDirectory
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        defer {
            SessionArchive.overrideSettings(nil)
            SessionArchive.overrideSupportDirectory(nil)
            // Schreibschutz, den ein Test gesetzt hat, würde das Aufräumen
            // verhindern – deshalb erst zurücknehmen, dann löschen.
            if let all = try? FileManager.default.subpathsOfDirectory(atPath: support.path) {
                for part in all {
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o700],
                        ofItemAtPath: support.appendingPathComponent(part).path
                    )
                }
            }
            try? FileManager.default.removeItem(at: support)
            lock.unlock()
        }
        return try body(settings.transcriptFolderURL ?? fallback, fallback)
    }

    /// Ein Datum, das unabhängig von der Zeitzone des Rechners dieselbe Uhrzeit
    /// anzeigt – sonst hinge die erwartete Überschrift am Standort.
    static func date(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        )) ?? Date(timeIntervalSince1970: 0)
    }

    static func entry(
        speaker: String = "Gegenüber",
        original: String,
        german: String? = nil,
        at time: Date
    ) -> SessionArchive.Entry {
        SessionArchive.Entry(speaker: speaker, original: original, german: german, time: time)
    }

    static func record(
        start: Date,
        end: Date,
        language: String = "en-US",
        entries: [SessionArchive.Entry],
        summary: String = "",
        keyPoints: [String] = [],
        openPoints: [String] = []
    ) -> SessionArchive.Record {
        SessionArchive.Record(
            erstelltMit: "AlfredHelp 1.0 · PalescoDev",
            startedAt: start, endedAt: end, sourceLanguage: language,
            entries: entries, summary: summary,
            keyPoints: keyPoints, openPoints: openPoints
        )
    }

    /// Schreibt ein Protokoll so, wie `save` es täte.
    @discardableResult
    static func write(
        _ record: SessionArchive.Record, named name: String, into directory: URL
    ) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let url = directory.appendingPathComponent(name)
        try encoder.encode(record).write(to: url, options: .atomic)
        return url
    }
}

@Suite("Transskript.md", .serialized)
struct TranscriptMarkdownTests {

    private func markdown(_ directory: URL, now: Date? = nil) throws -> String {
        let generated = now ?? ArchiveSandbox.date(2026, 12, 9, 20, 30)
        guard let url = TranscriptMarkdown.rebuild(in: directory, now: generated) else {
            throw TestFailure.notWritten
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private enum TestFailure: Error { case notWritten }

    // MARK: - Kopf und Reihenfolge

    @Test("Kopf nennt Zeitpunkt und Anzahl, das neueste Gespräch steht oben")
    func headerAndOrder() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let older = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 8, 8, 16, 14),
                end: ArchiveSandbox.date(2026, 8, 8, 16, 53),
                entries: [ArchiveSandbox.entry(
                    original: "the older one", german: "das ältere",
                    at: ArchiveSandbox.date(2026, 8, 8, 16, 14)
                )]
            )
            let newer = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 11, 2, 9, 5),
                end: ArchiveSandbox.date(2026, 11, 2, 9, 7),
                entries: [ArchiveSandbox.entry(
                    original: "the newer one", german: "das neuere",
                    at: ArchiveSandbox.date(2026, 11, 2, 9, 5)
                )]
            )
            try ArchiveSandbox.write(older, named: "Gespräch_2026-08-08_16-14.json", into: directory)
            try ArchiveSandbox.write(newer, named: "Gespräch_2026-11-02_09-05.json", into: directory)

            let text = try markdown(directory)
            #expect(text.hasPrefix("# Transskript"))
            #expect(text.contains("Zuletzt ergänzt: 9. Dezember 2026, 20:30 Uhr"))
            #expect(text.contains("2 Gespräche"))

            let newerIndex = try #require(text.range(of: "das neuere"))
            let olderIndex = try #require(text.range(of: "das ältere"))
            #expect(newerIndex.lowerBound < olderIndex.lowerBound, "Das neueste muss oben stehen")
        }
    }

    @Test("Die Überschrift nennt Datum und Uhrzeitspanne auf Deutsch")
    func germanHeading() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let record = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 8, 8, 16, 14),
                end: ArchiveSandbox.date(2026, 8, 8, 16, 53),
                entries: [ArchiveSandbox.entry(
                    original: "hello", german: "hallo",
                    at: ArchiveSandbox.date(2026, 8, 8, 16, 14)
                )]
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)

            let text = try markdown(directory)
            #expect(text.contains("## 8. August 2026, 16:14 bis 16:53 Uhr"))
            #expect(text.contains("Dauer 39 Minuten · 1 Äußerung · Ausgangssprache Englisch"))
        }
    }

    @Test("Über Mitternacht hinweg nennt die Überschrift beide Daten")
    func headingAcrossMidnight() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let record = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 8, 8, 23, 50),
                end: ArchiveSandbox.date(2026, 8, 9, 0, 20),
                entries: [ArchiveSandbox.entry(
                    original: "late", at: ArchiveSandbox.date(2026, 8, 8, 23, 50)
                )]
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)

            let text = try markdown(directory)
            #expect(text.contains("## 8. August 2026, 23:50 bis 9. August 2026, 00:20 Uhr"))
        }
    }

    // MARK: - Nur gefüllte Blöcke

    @Test("Leere Zusammenfassung, Kernpunkte und offene Punkte erscheinen nicht")
    func omitsEmptyBlocks() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let record = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 8, 8, 16, 14),
                end: ArchiveSandbox.date(2026, 8, 8, 16, 20),
                entries: [ArchiveSandbox.entry(
                    original: "nothing special", at: ArchiveSandbox.date(2026, 8, 8, 16, 14)
                )],
                // Leerzeichen zählen nicht als Inhalt.
                summary: "   ", keyPoints: ["", "  "], openPoints: []
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)

            let text = try markdown(directory)
            #expect(!text.contains("### Zusammenfassung"))
            #expect(!text.contains("### Kernpunkte"))
            #expect(!text.contains("### Offene Punkte"))
            #expect(text.contains("### Gespräch"))
        }
    }

    @Test("Gefüllte Blöcke erscheinen mit Überschrift und Aufzählung")
    func keepsFilledBlocks() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let record = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 8, 8, 16, 14),
                end: ArchiveSandbox.date(2026, 8, 8, 16, 20),
                entries: [ArchiveSandbox.entry(
                    original: "x", at: ArchiveSandbox.date(2026, 8, 8, 16, 14)
                )],
                summary: "Es ging um den Liefertermin.",
                keyPoints: ["Termin steht", "Preis offen"],
                openPoints: ["Rückruf am Montag"]
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)

            let text = try markdown(directory)
            #expect(text.contains("### Zusammenfassung\n\nEs ging um den Liefertermin."))
            #expect(text.contains("### Kernpunkte\n\n- Termin steht\n- Preis offen"))
            #expect(text.contains("### Offene Punkte\n\n- Rückruf am Montag"))
        }
    }

    // MARK: - Äußerungen

    @Test("Der Originalwortlaut steht nur da, wenn er sich unterscheidet")
    func originalOnlyWhenDifferent() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let stamp = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            let record = ArchiveSandbox.record(
                start: stamp, end: ArchiveSandbox.date(2026, 8, 8, 16, 16),
                entries: [
                    ArchiveSandbox.entry(original: "good morning", german: "guten Morgen", at: stamp),
                    // Gleicher Text: der Originalwortlaut würde sich wiederholen.
                    ArchiveSandbox.entry(
                        speaker: "Ich", original: "Moin", german: "Moin", at: stamp
                    ),
                    // Kein deutscher Text: dann ist das Original der Text.
                    ArchiveSandbox.entry(speaker: "Ich", original: "Tschüss", at: stamp)
                ]
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)

            let text = try markdown(directory)
            #expect(text.contains("**16:14 · Gegenüber**"))
            #expect(text.contains("guten Morgen"))
            #expect(text.contains("<sub>good morning</sub>"))
            #expect(!text.contains("<sub>Moin</sub>"))
            #expect(!text.contains("<sub>Tschüss</sub>"))
            #expect(text.contains("Tschüss"))
        }
    }

    // MARK: - Maskierung

    @Test("Markdown-Zeichen im gesprochenen Text zerlegen die Darstellung nicht")
    func escapesMarkdown() {
        // Am Zeilenanfang würde daraus eine Überschrift bzw. eine Aufzählung.
        #expect(TranscriptMarkdown.escaped("# keine Überschrift") == "\\# keine Überschrift")
        #expect(TranscriptMarkdown.escaped("- kein Punkt") == "\\- kein Punkt")
        #expect(TranscriptMarkdown.escaped("1. kein Punkt") == "1\\. kein Punkt")
        #expect(TranscriptMarkdown.escaped("| keine Tabelle") == "\\| keine Tabelle")
        // Mitten in der Zeile wirken nur die Auszeichnungszeichen.
        #expect(TranscriptMarkdown.escaped("ganz *wichtig*") == "ganz \\*wichtig\\*")
        #expect(TranscriptMarkdown.escaped("<sub>fremd</sub>") == "\\<sub\\>fremd\\</sub\\>")
        #expect(TranscriptMarkdown.escaped("ein `Befehl`") == "ein \\`Befehl\\`")
        // Ein Bindestrich mitten im Wort bleibt ein Bindestrich – sonst stünde
        // in der Datei mehr Rückstrich als Text.
        #expect(TranscriptMarkdown.escaped("Corona-Virus und 3. Mai") == "Corona-Virus und 3. Mai")
        // Zeilenumbrüche werden zu Leerzeichen: keine Folgezeile kann einen
        // eigenen Block beginnen.
        #expect(TranscriptMarkdown.escaped("erste\n# zweite") == "erste # zweite")
    }

    @Test("Eine Äußerung mit Rautenzeichen bleibt im Gesprächsabschnitt")
    func escapedTextStaysInSection() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let stamp = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            let record = ArchiveSandbox.record(
                start: stamp, end: stamp,
                entries: [ArchiveSandbox.entry(
                    original: "# one * two", german: "# eins * zwei", at: stamp
                )]
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)

            let text = try markdown(directory)
            #expect(text.contains("\\# eins \\* zwei"))
            // Es darf genau eine Überschriftenebene 2 geben: die des Gesprächs.
            #expect(text.components(separatedBy: "\n## ").count == 2)
        }
    }

    // MARK: - Robustheit

    @Test("Kaputte und fremde JSON-Dateien werden übersprungen")
    func skipsBrokenFiles() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let stamp = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            try ArchiveSandbox.write(
                ArchiveSandbox.record(
                    start: stamp, end: stamp,
                    entries: [ArchiveSandbox.entry(original: "intakt", at: stamp)]
                ),
                named: "gut.json", into: directory
            )
            try Data("{ kein JSON".utf8)
                .write(to: directory.appendingPathComponent("kaputt.json"))
            try Data(#"{"etwas":"anderes"}"#.utf8)
                .write(to: directory.appendingPathComponent("fremd.json"))
            try Data("Notiz".utf8)
                .write(to: directory.appendingPathComponent("notiz.txt"))

            let text = try markdown(directory)
            #expect(text.contains("intakt"))
            #expect(text.contains("1 Gespräch\n"))
        }
    }

    @Test("Transskript.md wird nicht als Protokoll eingelesen")
    func doesNotReadItsOwnOutput() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let stamp = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            try ArchiveSandbox.write(
                ArchiveSandbox.record(
                    start: stamp, end: stamp,
                    entries: [ArchiveSandbox.entry(original: "einmal", at: stamp)]
                ),
                named: "gut.json", into: directory
            )

            _ = try markdown(directory)
            let second = try markdown(directory)
            #expect(second.contains("1 Gespräch\n"), "Die eigene Ausgabe wurde mitgezählt")
            #expect(second.components(separatedBy: "# Transskript").count == 2)
            #expect(!SessionArchive.listSessions().contains {
                $0.lastPathComponent == TranscriptMarkdown.fileName
            })
        }
    }

    @Test("Ohne Protokolle entsteht eine leere, aber gültige Datei")
    func emptyDirectory() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let text = try markdown(directory)
            #expect(text.contains("0 Gespräche"))
            #expect(text.contains("Noch kein Gespräch aufgenommen."))
        }
    }

    @Test("Ein Protokoll ohne erstelltMit fällt nicht aus der Übersicht")
    func toleratesMissingSignature() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            // So sahen die Protokolle aus, bevor das Wasserzeichen dazukam.
            let json = """
            {
              "startedAt": "2026-08-08T14:14:00Z",
              "endedAt": "2026-08-08T14:53:00Z",
              "sourceLanguage": "en-US",
              "entries": [
                {
                  "speaker": "Gegenüber",
                  "original": "old format",
                  "time": "2026-08-08T14:14:00Z"
                }
              ]
            }
            """
            try Data(json.utf8).write(to: directory.appendingPathComponent("alt.json"))

            let record = try SessionArchive.makeDecoder().decode(
                SessionArchive.Record.self,
                from: Data(contentsOf: directory.appendingPathComponent("alt.json"))
            )
            #expect(record.erstelltMit.isEmpty)
            #expect(record.summary.isEmpty)

            let text = try markdown(directory)
            #expect(text.contains("old format"))
            #expect(text.contains("1 Gespräch\n"))
        }
    }

    // MARK: - Neu erzeugen, nicht anhängen

    @Test("Zweimal speichern ergibt zwei Abschnitte, nicht zwei Dateiköpfe")
    func rebuildInsteadOfAppend() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let first = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            let second = ArchiveSandbox.date(2026, 8, 9, 10, 0)

            func save(_ text: String, at date: Date) {
                _ = SessionArchive.save(
                    utterances: [Utterance(
                        source: .system, original: text,
                        startSeconds: 0, endSeconds: 1, createdAt: date
                    )],
                    memory: MemorySnapshot(), sourceLanguage: "en-US"
                )
            }
            save("erstes Gespräch", at: first)
            save("zweites Gespräch", at: second)

            let url = directory.appendingPathComponent(TranscriptMarkdown.fileName)
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.components(separatedBy: "# Transskript").count == 2)
            #expect(text.contains("2 Gespräche"))
            #expect(text.contains("erstes Gespräch"))
            #expect(text.contains("zweites Gespräch"))
            // Und das Verschwinden eines Protokolls heilt die Übersicht selbst.
            for json in SessionArchive.listSessions() where
                json.lastPathComponent.contains("2026-08-08") {
                try FileManager.default.removeItem(at: json)
            }
            _ = TranscriptMarkdown.rebuild(in: directory)
            let healed = try String(contentsOf: url, encoding: .utf8)
            #expect(healed.contains("1 Gespräch\n"))
            #expect(!healed.contains("erstes Gespräch"))
        }
    }

    @Test("Speichern gelingt auch, wenn die Übersicht nicht geschrieben werden kann")
    func markdownFailureDoesNotBreakSaving() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            // Ein Ordner statt einer Datei: das Schreiben von Transskript.md
            // muss scheitern. Das JSON-Protokoll ist die Quelle und muss
            // trotzdem entstehen.
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(TranscriptMarkdown.fileName),
                withIntermediateDirectories: true
            )
            let url = SessionArchive.save(
                utterances: [Utterance(
                    source: .system, original: "trotzdem gesichert",
                    startSeconds: 0, endSeconds: 1,
                    createdAt: ArchiveSandbox.date(2026, 8, 8, 16, 14)
                )],
                memory: MemorySnapshot(), sourceLanguage: "en-US"
            )
            #expect(url != nil, "Das Protokoll muss auch ohne Übersicht entstehen")
        }
    }

    /// Nicht geprüft, sondern gezeigt: so sieht die Datei aus.
    @Test("Beispielausschnitt zur Begutachtung")
    func sampleOutput() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let start = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            let record = ArchiveSandbox.record(
                start: start, end: ArchiveSandbox.date(2026, 8, 8, 16, 53),
                entries: [
                    ArchiveSandbox.entry(
                        original: "Good afternoon, thanks for making the time.",
                        german: "Guten Tag, danke, dass Sie sich die Zeit nehmen.",
                        at: start
                    ),
                    ArchiveSandbox.entry(
                        speaker: "Ich", original: "Sehr gerne.",
                        at: ArchiveSandbox.date(2026, 8, 8, 16, 15)
                    )
                ],
                summary: "Kurzes Gespräch über den Liefertermin.",
                keyPoints: ["Termin steht"],
                openPoints: ["Preis klären"]
            )
            try ArchiveSandbox.write(record, named: "a.json", into: directory)
            print("---- Transskript.md ----")
            print(try markdown(directory))
            print("---- Ende ----")
        }
    }
}
