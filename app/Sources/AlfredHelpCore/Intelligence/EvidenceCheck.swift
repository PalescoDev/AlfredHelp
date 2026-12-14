import Foundation

/// Fragt vor der Antwort, ob die verlangte Angabe überhaupt vorliegt.
///
/// Das Antwortmodell füllt Lücken lieber, als sie zuzugeben: gemessen nannte es
/// erfundene Namen und sagte Garantien zu, obwohl der Prompt beides verbietet
/// (`Benchmarks/antwortguete.json`, Kategorien „unbekannt“ und „zusage“). Als
/// eigene, enge Ja/Nein-Aufgabe trifft dasselbe Modell die Entscheidung
/// deutlich besser. Fehlt die Angabe, entsteht gar keine Modellantwort mehr.
enum EvidenceCheck {

    /// Rat, Meinung und Erklärung brauchen keinen Beleg. Das entscheidet eine
    /// Wortliste und nicht das Modell: als vierte Antwortmöglichkeit im Prompt
    /// verschlechterte „Rat“ die übrigen Urteile von 42 auf 37 von 46.
    static func isNeeded(for question: String) -> Bool {
        let text = question.lowercased()
        let advice = [
            "empfehl", "empfiehl", "würdest", "würdet", "würden sie", "sollen wir", "sollten wir", "vorschlag",
            "vorschlägst", "schlagt ihr vor", "schlägst du vor", "risik", "vorteil", "nachteil", "hältst du",
            "haltet ihr", "halten sie", "meinung", "meinst du", "meint ihr", "nächste schritt", "nächster schritt",
            "am besten", "wie können wir", "wie könnten wir", "erklär", "nochmal", "noch mal", "wie bitte",
            "heißt das", "recommend", "suggest", "would you", "should we", "risk", "advantage", "downside",
            "do you think", "opinion", "next step", "how can we", "how could we", "explain", "again", "what do you mean"
        ]
        // Begriffsfragen stehen im Lexikon; die Prüfung kostete nur Zeit.
        let definitions = ["was bedeutet ", "was ist ein ", "was ist eine ", "was ist der unterschied", "was versteht man",
                           "wofür braucht man", "wozu braucht man", "warum braucht man", "warum ist ein ", "warum ist eine ",
                           "why do people ", "why is a ", "why is an ",
                           "what is a ", "what is an ", "what is the difference"]
        if definitions.contains(where: { text.hasPrefix($0) }) { return false }
        // „Stimmst du dem Vorschlag zu?“ fragt nach einer Zusage, nicht nach Rat.
        let commitment = ["stimmst du", "stimmt ihr", "stimmen sie", "do you agree", "do you accept", "garantier", "guarantee"]
        return commitment.contains { text.contains($0) } || !advice.contains { text.contains($0) }
    }

    /// `true` nur, wenn das Modell ausdrücklich „fehlt“ sagt. Jeder Fehler und
    /// jede unlesbare Ausgabe führt zur normalen Antwort.
    static func isMissing(
        client: OllamaClient,
        model: String,
        question: String,
        memory: String,
        recent: String,
        notes: String,
        profile: String,
        numCtx: Int,
        keepAlive: String
    ) async -> Bool {
        let parts = [
            ("Verlauf", recent), ("Zusammenfassung", memory),
            ("Hintergrund", profile), ("Unterlagen", notes)
        ].filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\($0.0):\n\($0.1)" }
        let reply = try? await client.chat(
            model: model,
            messages: [
                .system(Prompts.evidenceSystem),
                .user((parts + ["Frage der Gegenseite: \(question)"]).joined(separator: "\n\n"))
            ],
            options: GenerationOptions(temperature: 0, numPredict: 24, numCtx: numCtx),
            format: Prompts.evidenceSchema,
            think: modelSupportsThinking(model) ? false : nil,
            keepAlive: keepAlive
        )
        return reply.map { parse($0.text) } ?? false
    }

    static func parse(_ text: String) -> Bool {
        struct Reply: Decodable { let urteil: String }
        guard let data = ConversationMemory.extractJSON(from: text),
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return false }
        return reply.urteil == "fehlt"
    }

    /// Sagt weder zu noch ab und nennt keinen Ersatzwert. `nil` für Sprachen,
    /// in denen hier kein fester Satz steht – dann antwortet das Modell selbst.
    static func admission(
        question: String,
        language: Prompts.AnswerLanguage,
        conversationLanguage: String
    ) -> StructuredAnswer? {
        let german = "Dazu liegt mir gerade nichts Verlässliches vor. Ich kläre das und melde mich."
        let spoken: String
        if language == .german || conversationLanguage.hasPrefix("Deutsch") {
            spoken = german
        } else if conversationLanguage.hasPrefix("Englisch") {
            let english = "I don't have reliable information on that right now. I'll check and get back to you."
            spoken = language == .both ? german + "\n\n—\n" + english : english
        } else {
            return nil
        }
        return StructuredAnswer(
            spoken: spoken,
            details: "Im Gespräch, im Profil und in den Unterlagen steht dazu nichts.",
            confidence: .low,
            missingContext: [question]
        )
    }
}
