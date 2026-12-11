import Testing
import Foundation
@testable import AlfredHelpCore

/// Alle Tests laufen in einem eigenen Ordner unter `temporaryDirectory`.
///
/// Vorher schrieben sie in `SessionArchive.directory` – also mitten in die
/// echten Protokolle des Nutzers. Dafür gibt es jetzt die Überschreibung, und
/// aufräumen muss hier niemand mehr: der Ordner verschwindet mit dem Test.
@Suite("Gesprächsprotokolle", .serialized)
struct SessionArchiveTests {

    private func utterance(_ text: String, at date: Date) -> Utterance {
        Utterance(
            source: .system, original: text,
            startSeconds: 0, endSeconds: 1, createdAt: date
        )
    }

    /// Zwei Sitzungen in derselben Minute dürfen einander nicht überschreiben.
    ///
    /// Der Dateiname trug nur Datum, Stunde und Minute, und geschrieben wurde
    /// atomar – zwei kurze Gespräche hintereinander bedeuteten damit, dass das
    /// erste Protokoll stillschweigend verschwand.
    @Test("Zwei Protokolle derselben Minute bleiben beide erhalten")
    func doesNotOverwriteWithinSameMinute() throws {
        try ArchiveSandbox.withTemporaryDirectory { _ in
            let stamp = Date(timeIntervalSince1970: 1_754_900_000)

            guard let first = SessionArchive.save(
                utterances: [utterance("erstes Gespräch", at: stamp)],
                memory: MemorySnapshot(), sourceLanguage: "en-US"
            ) else {
                Issue.record("Erstes Protokoll wurde nicht geschrieben")
                return
            }
            guard let second = SessionArchive.save(
                utterances: [utterance("zweites Gespräch", at: stamp)],
                memory: MemorySnapshot(), sourceLanguage: "en-US"
            ) else {
                Issue.record("Zweites Protokoll wurde nicht geschrieben")
                return
            }

            #expect(first != second, "Beide Sitzungen bekamen denselben Dateinamen")

            // Und das Entscheidende: der Inhalt der ersten steht noch da.
            let decoder = SessionArchive.makeDecoder()
            let firstRecord = try decoder.decode(
                SessionArchive.Record.self, from: Data(contentsOf: first)
            )
            let secondRecord = try decoder.decode(
                SessionArchive.Record.self, from: Data(contentsOf: second)
            )
            #expect(firstRecord.entries.first?.original == "erstes Gespräch")
            #expect(secondRecord.entries.first?.original == "zweites Gespräch")
        }
    }

    /// Der Dateiname muss maschinenlesbar bleiben, egal welchen Kalender der
    /// Nutzer eingestellt hat. Ohne festes Locale liefert `yyyy` unter einem
    /// japanischen oder buddhistischen Kalender ein völlig anderes Jahr.
    @Test("Der Zeitstempel im Dateinamen ist gregorianisch")
    func fileNameUsesGregorianCalendar() {
        ArchiveSandbox.withTemporaryDirectory { _ in
            let stamp = ArchiveSandbox.date(2025, 8, 11, 12, 0)

            guard let url = SessionArchive.save(
                utterances: [utterance("Test", at: stamp)],
                memory: MemorySnapshot(), sourceLanguage: "en-US"
            ) else {
                Issue.record("Protokoll wurde nicht geschrieben")
                return
            }

            let name = url.lastPathComponent
            #expect(name.contains("2025-08-11"), "Unerwarteter Zeitstempel: \(name)")
        }
    }

    @Test("Ohne Äußerungen wird nichts geschrieben")
    func writesNothingWhenEmpty() {
        ArchiveSandbox.withTemporaryDirectory { _ in
            #expect(SessionArchive.save(
                utterances: [], memory: MemorySnapshot(), sourceLanguage: "en-US"
            ) == nil)
        }
    }

    @Test("Jedes gesicherte Gespräch landet auch in Transskript.md")
    func saveRefreshesTranscript() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let stamp = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            #expect(SessionArchive.save(
                utterances: [utterance("ein Satz", at: stamp)],
                memory: MemorySnapshot(), sourceLanguage: "en-US"
            ) != nil)

            let overview = directory.appendingPathComponent(TranscriptMarkdown.fileName)
            let text = try String(contentsOf: overview, encoding: .utf8)
            #expect(text.contains("# Transskript"))
            #expect(text.contains("ein Satz"))
        }
    }
}

/// Der Ordner, den der Nutzer selbst bestimmt.
///
/// Geprüft wird nicht nur, dass der eingestellte Ordner benutzt wird, sondern
/// vor allem der Ausfall: jeder unbrauchbare Pfad muss auf die Vorgabe
/// zurückfallen und das Gespräch trotzdem sichern. Ein Protokoll am
/// Vorgabeort ist ein Ärgernis, ein verlorenes Gespräch ein Schaden.
@Suite("Protokollordner", .serialized)
struct TranscriptFolderTests {

    private func utterance(_ text: String) -> Utterance {
        Utterance(
            source: .system, original: text,
            startSeconds: 0, endSeconds: 1,
            createdAt: ArchiveSandbox.date(2026, 12, 9, 14, 12)
        )
    }

    @discardableResult
    private func save(_ text: String = "ein Satz") -> URL? {
        SessionArchive.save(
            utterances: [utterance(text)],
            memory: MemorySnapshot(), sourceLanguage: "en-US"
        )
    }

    @Test("Der eingestellte Ordner wird benutzt")
    func writesIntoTheConfiguredFolder() throws {
        try ArchiveSandbox.withConfiguredFolder({
            $0.appendingPathComponent("Eigene Protokolle", isDirectory: true).path
        }) { configured, fallback in
            try FileManager.default.createDirectory(
                at: configured, withIntermediateDirectories: true
            )

            let location = SessionArchive.resolvedLocation()
            #expect(location.url.path == configured.path)
            #expect(location.fallbackReason == nil)
            #expect(location.isDefault == false)

            let url = try #require(save())
            #expect(url.deletingLastPathComponent().path == configured.path)
            #expect(SessionArchive.listSessions().count == 1)

            // Und in der Vorgabe liegt kein Protokoll.
            let inFallback = try FileManager.default.contentsOfDirectory(atPath: fallback.path)
            #expect(inFallback.filter { $0.hasSuffix(".json") }.isEmpty)
        }
    }

    @Test("Transskript.md entsteht im eingestellten Ordner")
    func transcriptMarkdownFollowsTheFolder() throws {
        try ArchiveSandbox.withConfiguredFolder({
            $0.appendingPathComponent("Eigene Protokolle", isDirectory: true).path
        }) { configured, fallback in
            try FileManager.default.createDirectory(
                at: configured, withIntermediateDirectories: true
            )
            #expect(save("ein Satz") != nil)

            let overview = configured.appendingPathComponent(TranscriptMarkdown.fileName)
            let text = try String(contentsOf: overview, encoding: .utf8)
            #expect(text.contains("# Transskript"))
            #expect(text.contains("ein Satz"))
            #expect(!FileManager.default.fileExists(
                atPath: fallback.appendingPathComponent(TranscriptMarkdown.fileName).path
            ))
        }
    }

    /// Eine frische Installation muss sich verhalten wie jede Fassung davor.
    @Test("Ein leerer Wert bedeutet die Vorgabe")
    func emptyMeansDefault() throws {
        try ArchiveSandbox.withConfiguredFolder({ _ in "" }) { _, fallback in
            let location = SessionArchive.resolvedLocation()
            #expect(location.url.path == fallback.path)
            #expect(location.isDefault)
            #expect(location.fallbackReason == nil)

            let url = try #require(save())
            #expect(url.deletingLastPathComponent().path == fallback.path)
        }
    }

    /// Leerraum ist kein Pfad, und ein relativer Pfad ist kein gewählter Ort –
    /// das Arbeitsverzeichnis einer App aus dem Finder ist „/“.
    @Test("Leerzeichen und relative Pfade gelten als leer")
    func blankAndRelativeMeanDefault() throws {
        for value in ["   ", "\n", "Protokolle", "./Protokolle"] {
            try ArchiveSandbox.withConfiguredFolder({ _ in value }) { _, fallback in
                #expect(SessionArchive.resolvedLocation().url.path == fallback.path,
                        "„\(value)“ hätte nicht als Ordner gelten dürfen")
                let url = try #require(save())
                #expect(url.deletingLastPathComponent().path == fallback.path)
            }
        }
    }

    /// Externe Platte abgezogen, Ordner gelöscht, Projekt verschoben.
    @Test("Ein nicht vorhandener Ordner fällt auf die Vorgabe zurück")
    func missingFolderFallsBack() throws {
        try ArchiveSandbox.withConfiguredFolder({
            $0.appendingPathComponent("abgezogene-Platte", isDirectory: true).path
        }) { configured, fallback in
            #expect(!FileManager.default.fileExists(atPath: configured.path))

            let location = SessionArchive.resolvedLocation()
            #expect(location.fallbackReason == .missing)
            #expect(location.url.path == fallback.path)

            // Das Entscheidende: das Gespräch ist gesichert und lesbar.
            let url = try #require(save("nicht verlieren"))
            #expect(url.deletingLastPathComponent().path == fallback.path)
            let record = try #require(SessionArchive.read(url))
            #expect(record.entries.first?.original == "nicht verlieren")

            // Und der nicht erreichbare Ordner wurde nicht einfach angelegt.
            #expect(!FileManager.default.fileExists(atPath: configured.path))
        }
    }

    @Test("Ein nicht beschreibbarer Ordner fällt auf die Vorgabe zurück")
    func unwritableFolderFallsBack() throws {
        try ArchiveSandbox.withConfiguredFolder({
            $0.appendingPathComponent("nur-lesen", isDirectory: true).path
        }) { configured, fallback in
            try FileManager.default.createDirectory(
                at: configured, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o500]
            )

            let location = SessionArchive.resolvedLocation()
            #expect(location.fallbackReason == .notWritable)
            #expect(location.url.path == fallback.path)

            let url = try #require(save("nicht verlieren"))
            #expect(url.deletingLastPathComponent().path == fallback.path)
            #expect(SessionArchive.read(url)?.entries.first?.original == "nicht verlieren")
        }
    }

    @Test("Zeigt der Pfad auf eine Datei, gilt die Vorgabe")
    func fileInsteadOfFolderFallsBack() throws {
        try ArchiveSandbox.withConfiguredFolder({
            $0.appendingPathComponent("keine-Mappe.txt").path
        }) { configured, fallback in
            try Data("nur eine Datei".utf8).write(to: configured)

            let location = SessionArchive.resolvedLocation()
            #expect(location.fallbackReason == .notADirectory)
            #expect(location.url.path == fallback.path)

            let url = try #require(save("nicht verlieren"))
            #expect(url.deletingLastPathComponent().path == fallback.path)
            #expect(SessionArchive.read(url)?.entries.first?.original == "nicht verlieren")

            // Die Datei wurde nicht angetastet.
            #expect(try String(contentsOf: configured, encoding: .utf8) == "nur eine Datei")
        }
    }

    /// Sonst wäre jeder bestehende Test davon abhängig, was der Entwickler
    /// eingestellt hat – und schriebe womöglich in echte Protokolle.
    @Test("Die Überschreibung für Tests hat Vorrang vor der Einstellung")
    func overrideWinsOverTheSetting() {
        ArchiveSandbox.withTemporaryDirectory { directory in
            #expect(SessionArchive.resolvedLocation().url.path == directory.path)
            #expect(SessionArchive.directory.path == SessionArchive.defaultDirectory.path)
        }
    }

    /// Ein Update, das ein Feld ergänzt, darf keine Einstellung umwerfen – und
    /// alte gespeicherte Einstellungen kennen das Feld nicht.
    @Test("Eine gespeicherte Einstellung ohne das Feld ergibt die Vorgabe")
    func oldSettingsDecodeToDefault() throws {
        let old = Data(#"{"storeTranscripts":true}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: old)
        #expect(decoded.transcriptFolderPath.isEmpty)
        #expect(decoded.transcriptFolderURL == nil)
    }

    @Test("Ein Wert mit Tilde wird aufgelöst")
    func tildeIsExpanded() {
        var settings = AppSettings()
        settings.transcriptFolderPath = "~/Protokolle"
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        #expect(settings.transcriptFolderURL?.path == home + "/Protokolle")
    }
}

/// Die Entscheidungen hinter der Absturzsicherung.
///
/// Ein echter Absturz lässt sich nicht nachstellen, und ein Dialog auch nicht.
/// Prüfbar ist, was darüber entscheidet: liegt eine Rettungskopie vor, von
/// wann ist sie, was wird aus ihr, und verschwindet sie, wenn sie soll.
@Suite("Rettungskopie", .serialized)
struct SessionRescueTests {

    private func record(
        entries count: Int = 2,
        start: Date = ArchiveSandbox.date(2026, 12, 9, 14, 12)
    ) -> SessionArchive.Record {
        let stamps = (0..<count).map { start.addingTimeInterval(Double($0) * 60) }
        return ArchiveSandbox.record(
            start: start,
            end: stamps.last ?? start,
            entries: stamps.enumerated().map { index, time in
                ArchiveSandbox.entry(original: "Satz \(index + 1)", at: time)
            }
        )
    }

    @Test("Ohne Rettungskopie gibt es keine Rückfrage")
    func noneWhenNothingWritten() {
        ArchiveSandbox.withTemporaryDirectory { _ in
            #expect(SessionArchive.Rescue.pending() == nil)
        }
    }

    @Test("Die Rettungskopie liegt außerhalb der Protokolle und nicht in der Übersicht")
    func livesOutsideTheProtocols() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            #expect(SessionArchive.Rescue.write(record()))

            // Nicht im Protokollordner, also auch nicht in der Liste …
            #expect(SessionArchive.Rescue.fileURL.deletingLastPathComponent() != directory)
            #expect(SessionArchive.listSessions().isEmpty)

            // … und nicht in der lesbaren Übersicht.
            _ = TranscriptMarkdown.rebuild(in: directory)
            let overview = try String(
                contentsOf: directory.appendingPathComponent(TranscriptMarkdown.fileName),
                encoding: .utf8
            )
            #expect(overview.contains("0 Gespräche"))
            #expect(!overview.contains("Satz 1"))
        }
    }

    @Test("Eine vorliegende Rettungskopie nennt Zeitraum und Umfang")
    func pendingDescribesTheConversation() throws {
        try ArchiveSandbox.withTemporaryDirectory { _ in
            #expect(SessionArchive.Rescue.write(record(entries: 3)))

            let found = try #require(SessionArchive.Rescue.pending())
            #expect(found.entries.count == 3)
            // Genau dieser Text steht in der Rückfrage.
            #expect(TranscriptMarkdown.heading(for: found)
                == "9. Dezember 2026, 14:12 bis 14:14 Uhr")
        }
    }

    @Test("Speichern macht aus der Rettungskopie ein gewöhnliches Protokoll")
    func adoptingWritesARealProtocol() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            #expect(SessionArchive.Rescue.write(record()))
            let found = try #require(SessionArchive.Rescue.pending())

            let url = try #require(SessionArchive.Rescue.adopt(found))
            #expect(url.lastPathComponent.contains("2026-12-09"))
            #expect(SessionArchive.listSessions().count == 1)
            // Danach ist nichts mehr offen – die Frage darf nicht wiederkommen.
            #expect(SessionArchive.Rescue.pending() == nil)
            #expect(!FileManager.default.fileExists(atPath: SessionArchive.Rescue.fileURL.path))

            // Und das gerettete Gespräch steht in der Übersicht.
            let overview = try String(
                contentsOf: directory.appendingPathComponent(TranscriptMarkdown.fileName),
                encoding: .utf8
            )
            #expect(overview.contains("Satz 1"))
        }
    }

    @Test("Verwerfen und geordnetes Beenden räumen die Rettungskopie weg")
    func clearingRemovesIt() {
        ArchiveSandbox.withTemporaryDirectory { _ in
            #expect(SessionArchive.Rescue.write(record()))
            SessionArchive.Rescue.clear()
            #expect(SessionArchive.Rescue.pending() == nil)
            // Zweimal räumen ist kein Fehler – der geordnete Abbau räumt auch,
            // wenn es nichts zu räumen gibt.
            SessionArchive.Rescue.clear()
        }
    }

    @Test("Eine erneuerte Rettungskopie ersetzt die alte, sie häuft sich nicht")
    func rewritingReplaces() throws {
        try ArchiveSandbox.withTemporaryDirectory { _ in
            #expect(SessionArchive.Rescue.write(record(entries: 1)))
            #expect(SessionArchive.Rescue.write(record(entries: 4)))

            let found = try #require(SessionArchive.Rescue.pending())
            #expect(found.entries.count == 4)
            let files = try FileManager.default.contentsOfDirectory(
                atPath: SessionArchive.rescueDirectory.path
            )
            #expect(files == [SessionArchive.Rescue.fileName])
        }
    }

    @Test("Ein leeres Gespräch wird nicht gerettet")
    func emptyIsNotWorthRescuing() {
        ArchiveSandbox.withTemporaryDirectory { _ in
            let empty = ArchiveSandbox.record(
                start: ArchiveSandbox.date(2026, 12, 9, 14, 12),
                end: ArchiveSandbox.date(2026, 12, 9, 14, 12),
                entries: []
            )
            #expect(SessionArchive.Rescue.write(empty) == false)
            #expect(SessionArchive.Rescue.pending() == nil)
        }
    }

    /// Sonst käme die Rückfrage bei jedem Start wieder – und wäre jedes Mal
    /// unbeantwortbar.
    @Test("Eine unlesbare Rettungskopie wird verworfen, nicht erfragt")
    func brokenCopyIsDiscarded() throws {
        try ArchiveSandbox.withTemporaryDirectory { _ in
            try FileManager.default.createDirectory(
                at: SessionArchive.rescueDirectory, withIntermediateDirectories: true
            )
            try Data("{ abgeschnitten".utf8).write(to: SessionArchive.Rescue.fileURL)

            #expect(SessionArchive.Rescue.pending() == nil)
            #expect(!FileManager.default.fileExists(atPath: SessionArchive.Rescue.fileURL.path))
        }
    }

    @Test("Die Rettungskopie trägt dieselbe Form wie ein Protokoll")
    func sameShapeAsAProtocol() throws {
        try ArchiveSandbox.withTemporaryDirectory { _ in
            let built = SessionArchive.record(
                from: [Utterance(
                    source: .microphone, original: "hello", german: "hallo",
                    startSeconds: 0, endSeconds: 1,
                    createdAt: ArchiveSandbox.date(2026, 12, 9, 14, 12)
                )],
                memory: MemorySnapshot(),
                sourceLanguage: "en-US"
            )
            #expect(SessionArchive.Rescue.write(built))

            let found = try #require(SessionArchive.Rescue.pending())
            #expect(found.entries.first?.speaker == "Ich")
            #expect(found.entries.first?.german == "hallo")
            #expect(found.sourceLanguage == "en-US")
        }
    }
}
