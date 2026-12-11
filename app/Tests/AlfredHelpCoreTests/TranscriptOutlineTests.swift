import Testing
import Foundation
@testable import AlfredHelpCore

/// Die Prüfung der Modellantwort.
///
/// Der wichtigste Test dieser Datei ist der mit den falschen Nummernlisten: ein
/// Modell, dem man zutraut, ein Protokoll zu gliedern, darf nicht die
/// Möglichkeit haben, dabei eine Äußerung zu verschlucken, zu verdoppeln oder
/// eine zu erfinden. Jede dieser Antworten muss die ganze Gliederung kosten.
@Suite("Themengliederung – Prüfung")
struct TranscriptOutlineValidationTests {

    private func section(_ title: String, _ numbers: [Int]) -> TranscriptOutline.Section {
        TranscriptOutline.Section(title: title, entries: numbers)
    }

    @Test("Eine vollständige, eindeutige Zuordnung wird angenommen")
    func acceptsCompleteAssignment() throws {
        let outline = try #require(TranscriptOutline.validated(
            sections: [section("Begrüßung", [1, 2]), section("Liefertermin", [3, 4, 5])],
            entryCount: 5,
            model: "gemma3:12b"
        ))
        #expect(outline.sections.count == 2)
        #expect(outline.sections.map(\.entries) == [[1, 2], [3, 4, 5]])
        #expect(outline.model == "gemma3:12b")
    }

    @Test("Eine erfundene Nummer verwirft die ganze Gliederung")
    func rejectsInventedNumber() {
        // 9 gibt es nicht – und 1…5 wären sonst sogar vollständig zugeordnet.
        #expect(TranscriptOutline.validated(
            sections: [section("Begrüßung", [1, 2]), section("Rest", [3, 4, 5, 9])],
            entryCount: 5, model: "m"
        ) == nil)
        #expect(TranscriptOutline.validated(
            sections: [section("Null", [0, 1, 2, 3, 4, 5])],
            entryCount: 5, model: "m"
        ) == nil)
        #expect(TranscriptOutline.validated(
            sections: [section("Negativ", [-1, 1, 2, 3, 4, 5])],
            entryCount: 5, model: "m"
        ) == nil)
    }

    @Test("Eine fehlende Nummer verwirft die ganze Gliederung")
    func rejectsMissingNumber() {
        // Ohne diese Prüfung verschwände Äußerung 4 aus der Datei.
        #expect(TranscriptOutline.validated(
            sections: [section("Begrüßung", [1, 2]), section("Rest", [3, 5])],
            entryCount: 5, model: "m"
        ) == nil)
    }

    @Test("Eine doppelte Nummer verwirft die ganze Gliederung")
    func rejectsDuplicateNumber() {
        // Innerhalb eines Abschnitts …
        #expect(TranscriptOutline.validated(
            sections: [section("Alles", [1, 2, 2, 3, 4, 5])],
            entryCount: 5, model: "m"
        ) == nil)
        // … und über Abschnitte hinweg.
        #expect(TranscriptOutline.validated(
            sections: [section("Eins", [1, 2, 3]), section("Zwei", [3, 4, 5])],
            entryCount: 5, model: "m"
        ) == nil)
    }

    @Test("Leere Abschnitte, leere Titel und Titel in Absatzlänge werden verworfen")
    func rejectsUnusableSections() {
        #expect(TranscriptOutline.validated(
            sections: [], entryCount: 3, model: "m"
        ) == nil)
        #expect(TranscriptOutline.validated(
            sections: [section("Alles", [1, 2, 3]), section("Leer", [])],
            entryCount: 3, model: "m"
        ) == nil)
        #expect(TranscriptOutline.validated(
            sections: [section("   ", [1, 2, 3])],
            entryCount: 3, model: "m"
        ) == nil)
        // Eine „Überschrift“ von Absatzlänge ist freier Text, und freien Text
        // schreibt das Modell hier nicht in die Datei.
        #expect(TranscriptOutline.validated(
            sections: [section(String(repeating: "a", count: 121), [1, 2, 3])],
            entryCount: 3, model: "m"
        ) == nil)
    }

    @Test("Die Reihenfolge wird vereinheitlicht, nicht der Inhalt")
    func canonicalisesOrder() throws {
        let outline = try #require(TranscriptOutline.validated(
            sections: [section("Später", [5, 3]), section("Früher", [2, 1, 4])],
            entryCount: 5, model: "m"
        ))
        // Abschnitte nach ihrer kleinsten Nummer, Nummern aufsteigend: aus
        // derselben Zuordnung entsteht immer dieselbe Datei.
        #expect(outline.sections.map(\.title) == ["Früher", "Später"])
        #expect(outline.sections.map(\.entries) == [[1, 2, 4], [3, 5]])
    }

    @Test("Eine Gliederung passt nur zu der Anzahl, für die sie gemacht wurde")
    func matchesOnlyItsOwnConversation() throws {
        let outline = try #require(TranscriptOutline.validated(
            sections: [section("Alles", [1, 2, 3])], entryCount: 3, model: "m"
        ))
        #expect(outline.matches(entryCount: 3))
        // Eine Äußerung mehr: die letzte wäre keinem Abschnitt zugeordnet.
        #expect(!outline.matches(entryCount: 4))
        #expect(!outline.matches(entryCount: 2))
    }
}

@Suite("Themengliederung – Modellantwort lesen")
struct TranscriptOutlineParsingTests {

    @Test("Das erzwungene Schema ist gültiges JSON")
    func schemaIsValidJSON() throws {
        // Sonst fällt `ResponseFormat` still auf „json" zurück, und das Modell
        // antwortet in irgendeiner Form statt in dieser.
        guard case .schema(let text) = Prompts.outlineSchema else {
            Issue.record("Kein Schema")
            return
        }
        let object = try JSONSerialization.jsonObject(
            with: Data(text.utf8)
        ) as? [String: Any]
        #expect(object?["type"] as? String == "object")
        let properties = object?["properties"] as? [String: Any]
        #expect(properties?["abschnitte"] != nil)
    }

    @Test("Eine saubere Antwort wird gelesen")
    func parsesCleanAnswer() throws {
        let sections = try #require(TranscriptOutliner.parseSections(#"""
        {"abschnitte":[
          {"titel":"Begrüßung","nummern":[1,2]},
          {"titel":"Liefertermin","nummern":[3]}
        ]}
        """#))
        #expect(sections.map(\.title) == ["Begrüßung", "Liefertermin"])
        #expect(sections.map(\.entries) == [[1, 2], [3]])
    }

    @Test("Prosa, leere Listen und fehlende Felder gelten als nicht gelesen")
    func rejectsUnreadableAnswers() {
        #expect(TranscriptOutliner.parseSections("Gerne! Hier ist die Gliederung:") == nil)
        #expect(TranscriptOutliner.parseSections(#"{"abschnitte":[]}"#) == nil)
        #expect(TranscriptOutliner.parseSections(#"{"etwas":"anderes"}"#) == nil)
        #expect(TranscriptOutliner.parseSections(
            #"{"abschnitte":[{"titel":"Ohne Nummern"}]}"#
        ) == nil)
    }

    /// Fiele eine solche Nummer still weg, wäre die Liste hinterher
    /// „vollständig" und die Äußerung trotzdem verschwunden.
    @Test("Eine Nummer, die keine Zahl ist, verwirft die Antwort")
    func rejectsNonNumericEntry() {
        #expect(TranscriptOutliner.parseSections(
            #"{"abschnitte":[{"titel":"Alles","nummern":[1,"zwei",3]}]}"#
        ) == nil)
        #expect(TranscriptOutliner.parseSections(
            #"{"abschnitte":[{"titel":"Alles","nummern":[1,2.5,3]}]}"#
        ) == nil)
    }

    @Test("Die Äußerungen gehen nummeriert und ohne Zeilenumbrüche hinaus")
    func numbersTheTranscript() {
        let stamp = ArchiveSandbox.date(2026, 8, 8, 16, 14)
        let text = TranscriptOutliner.numberedTranscript([
            ArchiveSandbox.entry(original: "hello", german: "hallo", at: stamp),
            ArchiveSandbox.entry(
                speaker: "Ich", original: "zwei\nZeilen", at: stamp
            )
        ])
        #expect(text == "1. Gegenüber: hallo\n2. Ich: zwei Zeilen")
    }
}

@Suite("Themengliederung – Darstellung", .serialized)
struct TranscriptOutlineRenderingTests {

    private func record(
        entries count: Int, outline: TranscriptOutline?
    ) -> SessionArchive.Record {
        let start = ArchiveSandbox.date(2026, 8, 8, 16, 0)
        let built = ArchiveSandbox.record(
            start: start,
            end: start.addingTimeInterval(Double(count) * 60),
            entries: (0..<count).map { index in
                ArchiveSandbox.entry(
                    original: "Satz \(index + 1)",
                    at: start.addingTimeInterval(Double(index) * 60)
                )
            }
        )
        return built.withOutline(outline)
    }

    private func outline(_ sections: [(String, [Int])], entryCount: Int) -> TranscriptOutline {
        TranscriptOutline.validated(
            sections: sections.map {
                TranscriptOutline.Section(title: $0.0, entries: $0.1)
            },
            entryCount: entryCount,
            model: "gemma3:12b"
        )!
    }

    @Test("Mit Gliederung stehen die Äußerungen unter ihren Themen")
    func rendersSections() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let grouped = record(
                entries: 4,
                outline: outline([("Begrüßung", [1, 2]), ("Liefertermin", [3, 4])], entryCount: 4)
            )
            try ArchiveSandbox.write(grouped, named: "a.json", into: directory)

            let text = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory)),
                encoding: .utf8
            )
            #expect(text.contains("### 1. Begrüßung"))
            #expect(text.contains("### 2. Liefertermin"))
            #expect(!text.contains("### Gespräch"))
            // Der Kopf sagt einmal, woher die Einteilung kommt.
            #expect(text.contains("Zur Einteilung in Themen"))
            #expect(text.contains("gemma3:12b"))
            // Und jede Äußerung steht genau einmal da.
            for number in 1...4 {
                #expect(text.components(separatedBy: "Satz \(number)\n").count == 2)
            }
        }
    }

    @Test("Ohne Gliederung bleibt es chronologisch und der Kopf schweigt")
    func fallsBackToChronological() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            try ArchiveSandbox.write(record(entries: 3, outline: nil), named: "a.json", into: directory)

            let text = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory)),
                encoding: .utf8
            )
            #expect(text.contains("### Gespräch"))
            #expect(!text.contains("Zur Einteilung in Themen"))
        }
    }

    /// Dieselbe Prüfung auch beim Darstellen: die JSON-Datei liegt auf der
    /// Platte und kann von Hand geändert worden sein.
    @Test("Eine Gliederung, die nicht mehr passt, wird beim Darstellen verworfen")
    func rejectsStaleOutlineWhileRendering() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            // Gliederung für drei Äußerungen, Protokoll hat fünf.
            let stale = TranscriptOutline(
                sections: [TranscriptOutline.Section(title: "Alles", entries: [1, 2, 3])],
                model: "gemma3:12b"
            )
            try ArchiveSandbox.write(record(entries: 5, outline: stale), named: "a.json", into: directory)

            let text = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory)),
                encoding: .utf8
            )
            #expect(text.contains("### Gespräch"))
            #expect(!text.contains("### 1. Alles"))
            #expect(text.contains("Satz 5"))
        }
    }

    @Test("Markdown-Zeichen in einer Modellüberschrift zerlegen die Datei nicht")
    func escapesModelTitles() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let grouped = record(
                entries: 2,
                outline: outline([("# *Thema*", [1, 2])], entryCount: 2)
            )
            try ArchiveSandbox.write(grouped, named: "a.json", into: directory)

            let text = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory)),
                encoding: .utf8
            )
            #expect(text.contains("### 1. \\# \\*Thema\\*"))
        }
    }

    @Test("Ein Protokoll ohne das Feld bleibt einlesbar")
    func oldProtocolsStillDecode() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let json = """
            {
              "startedAt": "2026-08-08T14:00:00Z",
              "endedAt": "2026-08-08T14:10:00Z",
              "sourceLanguage": "en-US",
              "entries": [
                {"speaker": "Ich", "original": "ohne Gliederung", "time": "2026-08-08T14:00:00Z"}
              ]
            }
            """
            let url = directory.appendingPathComponent("alt.json")
            try Data(json.utf8).write(to: url)

            let loaded = try #require(SessionArchive.read(url))
            #expect(loaded.outline == nil)
            let text = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory)),
                encoding: .utf8
            )
            #expect(text.contains("ohne Gliederung"))
        }
    }

    // MARK: - Beständigkeit

    @Test("Zweimal erzeugen ergibt dieselbe Datei – und fragt das Modell nicht")
    func rebuildIsStable() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let grouped = record(
                entries: 4,
                outline: outline([("Begrüßung", [1, 2]), ("Liefertermin", [3, 4])], entryCount: 4)
            )
            try ArchiveSandbox.write(grouped, named: "a.json", into: directory)

            // Festes „jetzt“, damit nur der Inhalt verglichen wird und nicht
            // die Zeile „Zuletzt ergänzt“.
            let now = ArchiveSandbox.date(2026, 12, 11, 9, 0)
            let first = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory, now: now)),
                encoding: .utf8
            )
            let second = try String(
                contentsOf: #require(TranscriptMarkdown.rebuild(in: directory, now: now)),
                encoding: .utf8
            )
            #expect(first == second)

            // Die Gliederung steht im JSON, nicht in der Darstellung: `rebuild`
            // hat keinen Ollama-Client und kann gar nicht fragen.
            let stored = try #require(SessionArchive.read(
                directory.appendingPathComponent("a.json")
            ))
            #expect(stored.outline?.sections.count == 2)
        }
    }

    /// Nicht geprüft, sondern gezeigt: so sieht eine gegliederte Datei aus.
    @Test("Beispielausschnitt der gegliederten Datei")
    func sampleOutput() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let start = ArchiveSandbox.date(2026, 8, 8, 16, 14)
            func said(_ speaker: String, _ german: String, _ original: String?, _ minute: Int)
                -> SessionArchive.Entry {
                ArchiveSandbox.entry(
                    speaker: speaker, original: original ?? german,
                    german: original == nil ? nil : german,
                    at: start.addingTimeInterval(Double(minute) * 60)
                )
            }
            let entries = [
                said("Gegenüber", "Guten Tag, danke, dass Sie sich die Zeit nehmen.",
                     "Good afternoon, thanks for making the time.", 0),
                said("Ich", "Sehr gerne.", nil, 1),
                said("Gegenüber", "Lassen Sie uns mit dem Liefertermin anfangen.",
                     "Let us start with the delivery date.", 2),
                said("Ich", "Der zweite Mai steht.", nil, 3),
                said("Gegenüber", "Und der Preis?", "And the price?", 4),
                said("Ich", "Darüber müssen wir noch sprechen.", nil, 5),
                said("Gegenüber", "Gut, dann telefonieren wir am Montag.",
                     "Fine, let us talk on Monday then.", 6),
                said("Ich", "Montag passt.", nil, 7)
            ]
            let built = ArchiveSandbox.record(
                start: start, end: start.addingTimeInterval(7 * 60), entries: entries
            )
            // Genau die Form, die das Modell liefert: Titel plus Nummern.
            let sections = try #require(TranscriptOutline.validated(
                sections: [
                    TranscriptOutline.Section(title: "Begrüßung", entries: [1, 2]),
                    TranscriptOutline.Section(title: "Liefertermin", entries: [3, 4]),
                    TranscriptOutline.Section(title: "Offener Preis", entries: [5, 6]),
                    TranscriptOutline.Section(title: "Nächstes Telefonat", entries: [7, 8])
                ],
                entryCount: entries.count,
                model: "gemma3:12b"
            ))
            try ArchiveSandbox.write(
                built.withOutline(sections), named: "a.json", into: directory
            )
            let url = try #require(TranscriptMarkdown.rebuild(
                in: directory, now: ArchiveSandbox.date(2026, 12, 11, 9, 0)
            ))
            print("---- gegliedert ----")
            print(try String(contentsOf: url, encoding: .utf8))
            print("---- Ende ----")
        }
    }

    @Test("Eine Gliederung wird nachträglich ins vorhandene Protokoll eingetragen")
    func attachesOutlineToSavedProtocol() throws {
        try ArchiveSandbox.withTemporaryDirectory { directory in
            let url = try ArchiveSandbox.write(
                record(entries: 4, outline: nil), named: "a.json", into: directory
            )
            #expect(SessionArchive.read(url)?.outline == nil)

            let added = outline([("Erst", [1, 2]), ("Dann", [3, 4])], entryCount: 4)
            #expect(SessionArchive.attachOutline(added, to: url))

            // `createdAt` geht durch ISO-8601 und verliert dabei die
            // Sekundenbruchteile – verglichen wird, was die Datei aussagt.
            #expect(SessionArchive.read(url)?.outline?.sections == added.sections)
            #expect(SessionArchive.read(url)?.outline?.model == "gemma3:12b")
            // Die Übersicht wurde dabei erneuert.
            let text = try String(
                contentsOf: directory.appendingPathComponent(TranscriptMarkdown.fileName),
                encoding: .utf8
            )
            #expect(text.contains("### 1. Erst"))

            // Und eine Gliederung, die nicht passt, wird nicht eingetragen.
            let wrong = TranscriptOutline(
                sections: [TranscriptOutline.Section(title: "Falsch", entries: [1])],
                model: "m"
            )
            #expect(SessionArchive.attachOutline(wrong, to: url) == false)
            #expect(SessionArchive.read(url)?.outline?.sections == added.sections)
        }
    }

    /// Im echten Betrieb gemessen: acht Äußerungen, sechs Abschnitte. Eine
    /// Überschrift über fast jedem Satz gliedert nichts, sie zählt auf.
    @Test("Fast ein Abschnitt je Äußerung wird verworfen")
    func rejectsOneSectionPerEntry() {
        let sections = (1...6).map {
            TranscriptOutline.Section(
                title: "Abschnitt \($0)",
                entries: $0 < 6 ? [$0] : [6, 7, 8]
            )
        }
        #expect(
            TranscriptOutline.validated(
                sections: sections, entryCount: 8, model: "gemma3:4b"
            ) == nil
        )
    }

    @Test("Große Abschnitte bleiben gültig")
    func acceptsFewLargeSections() {
        let sections = [
            TranscriptOutline.Section(title: "Erstes Thema", entries: [1, 2, 3, 4]),
            TranscriptOutline.Section(title: "Zweites Thema", entries: [5, 6, 7, 8]),
        ]
        #expect(
            TranscriptOutline.validated(
                sections: sections, entryCount: 8, model: "gemma3:4b"
            ) != nil
        )
    }
}
