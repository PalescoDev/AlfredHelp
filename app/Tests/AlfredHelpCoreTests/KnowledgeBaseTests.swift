import Testing
import Foundation
@testable import AlfredHelpCore

@Suite("Eigene Unterlagen")
struct KnowledgeBaseTests {

    private func withFolder(_ files: [String: String], _ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfredhelp-wissen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, text) in files {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try await body(folder)
    }

    private let pumps = """
    # Pumpe P200
    Gewicht: 12,5 kg.

    # Pumpe P300
    Gewicht: 21 kg.
    """

    @Test("Der passende Abschnitt kommt samt Überschrift an erster Stelle")
    func picksMatchingPassage() async throws {
        try await withFolder(["produkte.md": pumps, "buero.txt": "Der Parkplatz wird neu gemacht."]) { folder in
            let text = await KnowledgeBase().relevantPassages(folder: folder, question: "Was wiegt die P300?")
            #expect(text.hasPrefix("[produkte.md › Pumpe P300]\nGewicht: 21 kg."))
            #expect(!text.contains("Parkplatz"))
        }
    }

    @Test("Der Verlauf löst auf, welches Gerät gemeint ist")
    func contextResolvesReference() async throws {
        try await withFolder(["produkte.md": pumps]) { folder in
            let text = await KnowledgeBase().relevantPassages(
                folder: folder, question: "Was ist das Gewicht?", context: "Gegenüber: Es geht um die P300."
            )
            #expect(text.hasPrefix("[produkte.md › Pumpe P300]"))
        }
    }

    @Test("Ohne Treffer, ohne Ordner und ohne lesbare Dateien bleibt es leer")
    func emptyCases() async throws {
        try await withFolder(["bild.png": "Pumpe", ".versteckt.txt": "Pumpe", "a.txt": "Der Parkplatz."]) { folder in
            let base = KnowledgeBase()
            #expect(await base.relevantPassages(folder: folder, question: "Was kostet die Pumpe?").isEmpty)
            let missing = folder.appendingPathComponent("gibtsnicht")
            #expect(await base.relevantPassages(folder: missing, question: "Parkplatz?").isEmpty)
        }
    }

    @Test("Geänderte Dateien werden neu gelesen")
    func rereadsChangedFiles() async throws {
        try await withFolder(["a.txt": "Lieferzeit: 6 Wochen."]) { folder in
            let base = KnowledgeBase()
            #expect(await base.relevantPassages(folder: folder, question: "Lieferzeit?").contains("6 Wochen"))
            try "Lieferzeit: inzwischen 10 Wochen.".write(
                to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            #expect(await base.relevantPassages(folder: folder, question: "Lieferzeit?").contains("10 Wochen"))
        }
    }

    @Test("Lange Texte werden geteilt, das Budget wird eingehalten")
    func respectsBudget() async throws {
        let long = Array(repeating: "Die Pumpe läuft zuverlässig.", count: 400).joined(separator: " ")
        #expect(KnowledgeBase.split(long, file: "a").allSatisfy { $0.text.count <= KnowledgeBase.maximumPassageCharacters })
        try await withFolder(["lang.txt": long]) { folder in
            let text = await KnowledgeBase().relevantPassages(folder: folder, question: "Pumpe?", tokenBudget: 300)
            #expect(!text.isEmpty)
            #expect(TextUtilities.estimatedTokens(text) <= 310)
        }
    }

    @Test("Ohne gewählten Ordner steht nichts davon im Prompt")
    func promptSection() {
        #expect(AppSettings().knowledgeFolderURL == nil)
        #expect(!Prompts.answerUser(memory: "", recent: "", question: "Wann?").contains("Unterlagen"))
        #expect(Prompts.answerUser(memory: "", recent: "", notes: "X", question: "Wann?").contains("Unterlagen"))
    }
}

@Suite("Frageerkennung – Satzbau-Regeln")
struct StructuralRuleTests {

    @Test("Ausruf, Wunsch und Weitergabe sind keine Fragen", arguments: [
        "Wie lange das schon so geht.", "Wie schnell die Woche wieder rum ist.",
        "Was wir da alles versucht haben.", "How much they changed in a week.", "What an odd result.",
        "Wäre prima, wenn der Drucker wieder läuft.", "Would be great if it just worked.",
        "Ich erkläre dir später, wie das gelaufen ist.", "That's exactly what I meant."
    ])
    func statements(_ text: String) {
        #expect(TextUtilities.assessQuestion(text) == .notQuestion)
    }

    @Test("Echte Fragen derselben Bauart bleiben Fragen", arguments: [
        "Wie lange geht das schon so", "Was habt ihr da alles versucht", "How much did they change",
        "Wäre prima, wenn du den Drucker prüfen könntest", "Was für ein Drucker ist das",
        "Was wir noch brauchen, habt ihr das dabei", "Und wann wir das bekommen",
        "Wie wir das schaffen sollen?", "Kannst du mir erklären, wie das gelaufen ist",
        "Wer das bezahlt, weißt du das"
    ])
    func questions(_ text: String) {
        guard case .question = TextUtilities.assessQuestion(text) else {
            Issue.record("„\(text)“ ging verloren: \(TextUtilities.assessQuestion(text))")
            return
        }
    }

    @Test("Abbruch vor dem eigentlichen Verb wartet", arguments: [
        "Könnten wir vielleicht", "Should we perhaps", "Wie viele", "Und how many"
    ])
    func fragments(_ text: String) {
        #expect(TextUtilities.assessQuestion(text) == .incomplete)
    }
}

@Suite("Antworten – unbelegte Namen")
struct NameGroundingTests {

    @Test("Ein erfundener Name wird nicht vorgelesen")
    func dropsInventedName() {
        let result = TextUtilities.groundStructuredAnswer(
            StructuredAnswer(spoken: "Herr Schmidt hat unterschrieben.", confidence: .high),
            evidence: "Gegenüber: Der Vertrag ist unterschrieben."
        )
        #expect(!result.spoken.contains("Schmidt"))
        #expect(result.confidence == .low)
    }

    @Test("Belegte Namen bleiben, auch gebeugt")
    func keepsKnownNames() {
        let answer = StructuredAnswer(spoken: "Das liegt in Frau Kellers Team, bei Herrn Dr. Brandt.", confidence: .high)
        let result = TextUtilities.groundStructuredAnswer(answer, evidence: "Ich: Frau Keller und Dr. Brandt machen das.")
        #expect(result == answer)
    }
}

@Suite("Belegprüfung vor der Antwort")
struct EvidenceCheckTests {

    @Test("Rat, Erklärung und Begriffe brauchen keinen Beleg", arguments: [
        "Was empfiehlst du uns?", "Welche Risiken seht ihr dabei?", "What would be the best next step?",
        "Könnt ihr das nochmal erklären?", "Wozu braucht man einen Kondensator?", "Was ist ein Transformator?"
    ])
    func adviceIsExempt(_ text: String) { #expect(!EvidenceCheck.isNeeded(for: text)) }

    @Test("Fakten und Zusagen werden geprüft", arguments: [
        "Wer hat den Vertrag unterschrieben?", "Stimmst du dem Vorschlag zu?", "What does it cost?",
        "Was ist der aktuelle Stand?"
    ])
    func factsAreChecked(_ text: String) { #expect(EvidenceCheck.isNeeded(for: text)) }

    @Test("Nur ein klares „fehlt“ hält die Antwort an")
    func onlyExplicitVerdictBlocks() {
        #expect(EvidenceCheck.parse("{\"urteil\":\"fehlt\"}"))
        #expect(!EvidenceCheck.parse("{\"urteil\":\"belegt\"}"))
        #expect(!EvidenceCheck.parse("kaputt"))
    }

    @Test("Ohne festen Satz in der Sprache antwortet das Modell")
    func unknownLanguageFallsThrough() {
        #expect(EvidenceCheck.admission(question: "?", language: .conversation, conversationLanguage: "Französisch") == nil)
        #expect(EvidenceCheck.admission(question: "?", language: .conversation, conversationLanguage: "Englisch")?.spoken.hasPrefix("I don") == true)
    }
}
