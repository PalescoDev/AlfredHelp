import Foundation

/// Fragt das lokale Modell nach einer Themengliederung – und nach nichts sonst.
///
/// Der Aufruf läuft genau einmal je Gespräch, nach dem Speichern. Er darf
/// scheitern: ohne Gliederung bleibt die Darstellung chronologisch, und das
/// Protokoll selbst ist davon in keinem Fall betroffen.
public struct TranscriptOutliner: Sendable {

    /// Wie lange auf das Modell gewartet wird.
    ///
    /// Großzügig, weil hier niemand wartet: die Sitzung ist zu Ende, das JSON
    /// ist geschrieben, und die Datei bekommt ihre Gliederung, wenn sie fertig
    /// ist. Eine Obergrenze braucht es trotzdem – ein Aufruf, der nie
    /// zurückkommt, hielte sonst eine Aufgabe für immer.
    public static let timeout = Duration.seconds(90)

    /// Unter so wenigen Äußerungen wird nicht gegliedert.
    ///
    /// Drei Sätze in zwei Themen zu teilen ordnet nichts, es zerlegt nur. Und
    /// es kostet einen Modellaufruf für eine Datei, die chronologisch schon
    /// vollkommen lesbar ist.
    public static let minimumEntries = 8

    private let client: OllamaClient

    public init(client: OllamaClient) {
        self.client = client
    }

    /// Gibt eine geprüfte Gliederung zurück oder `nil`.
    ///
    /// `nil` heißt immer dasselbe: chronologisch darstellen. Ob Ollama nicht
    /// erreichbar war, der Aufruf scheiterte, zu lange brauchte, das Gespräch
    /// zu lang fürs Fenster ist oder die Antwort die Prüfung nicht überstand –
    /// der Aufrufer muss diese Fälle nicht unterscheiden, denn er tut in allen
    /// dasselbe.
    public func outline(
        for record: SessionArchive.Record,
        model: String,
        numCtx: Int
    ) async -> TranscriptOutline? {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }
        guard record.entries.count >= Self.minimumEntries else {
            Log.ollama.info("Gliederung übersprungen: zu kurzes Gespräch")
            return nil
        }

        let numbered = Self.numberedTranscript(record.entries)
        // Sehr lange Gespräche passen in kein Fenster. Bewusst **kein**
        // Stückeln: zwei Hälften ergäben zwei Themenlisten, die einander nicht
        // kennen – derselbe Punkt zweimal, Abschnitte, die quer liegen. Lieber
        // eine ehrlich chronologische Datei als eine falsch gegliederte.
        let reserve = Self.reservedOutputTokens(for: record.entries.count)
        let budget = numCtx - reserve - 256
        let needed = TextUtilities.estimatedTokens(numbered)
        guard budget > 0, needed <= budget else {
            Log.ollama.info(
                """
                Gliederung übersprungen: Gespräch zu lang \
                (\(needed, privacy: .public) von \(max(0, budget), privacy: .public) Token)
                """
            )
            return nil
        }

        // Gerast gegen eine Frist, statt sie dem Aufrufer zu überlassen: ein
        // Aufruf, der nie zurückkommt, hielte sonst eine Aufgabe für immer –
        // und niemand wartet hier auf ein Ergebnis, auf das man warten müsste.
        let box = ResultBox()
        let work = Task { [self] in
            let result = await request(
                numbered: numbered, model: model, numCtx: numCtx,
                reserve: reserve, entryCount: record.entries.count
            )
            box.set(result)
        }
        guard await TaskTimeout.wait(for: work, timeout: Self.timeout) else {
            work.cancel()
            Log.ollama.error("Gliederung zu langsam – bleibt chronologisch")
            return nil
        }
        return box.take()
    }

    private func request(
        numbered: String,
        model: String,
        numCtx: Int,
        reserve: Int,
        entryCount: Int
    ) async -> TranscriptOutline? {
        do {
            let (text, _) = try await client.chat(
                model: model,
                messages: [
                    .system(Prompts.outlineSystem),
                    .user(Prompts.outlineUser(numberedTranscript: numbered))
                ],
                options: GenerationOptions(
                    temperature: 0.1,
                    numPredict: reserve,
                    // Ausschließlich über `contextTokens(forModel:)` bestimmt und
                    // hier nur durchgereicht. Ein zweiter Wert für dasselbe
                    // Modell lässt Ollama den geladenen Prozess wegwerfen – in
                    // diesem Projekt gemessen: 13 Neustarts bei 19 Anfragen.
                    numCtx: numCtx
                ),
                format: Prompts.outlineSchema,
                think: modelSupportsThinking(model) ? false : nil
            )
            guard let sections = Self.parseSections(text) else {
                Log.ollama.error("Gliederung unlesbar – bleibt chronologisch")
                return nil
            }
            guard let outline = TranscriptOutline.validated(
                sections: sections,
                entryCount: entryCount,
                model: model
            ) else {
                // Der wichtigste Zweig dieser Datei: erfundene, fehlende oder
                // doppelte Nummern führen nie zu einer halben Gliederung.
                Log.ollama.error(
                    "Gliederung nicht stimmig (Nummern) – bleibt chronologisch"
                )
                return nil
            }
            Log.ollama.info(
                "Gliederung erzeugt: \(outline.sections.count, privacy: .public) Abschnitte"
            )
            return outline
        } catch {
            Log.ollama.error(
                "Gliederung fehlgeschlagen: \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    /// Trägt das Ergebnis über die Frist-Grenze. Ein `Task<Void, Never>` gibt
    /// nichts zurück, und `TaskTimeout` braucht genau diese Form.
    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TranscriptOutline?
        func set(_ outline: TranscriptOutline?) { lock.withLock { value = outline } }
        func take() -> TranscriptOutline? { lock.withLock { value } }
    }

    /// Platz für die Antwort: je Äußerung eine Nummer, dazu die Überschriften.
    static func reservedOutputTokens(for entryCount: Int) -> Int {
        min(1500, max(300, entryCount * 5 + 200))
    }

    /// Die Äußerungen, durchnummeriert – die einzige Form, in der das Modell
    /// das Gespräch sieht.
    static func numberedTranscript(_ entries: [SessionArchive.Entry]) -> String {
        entries.enumerated().map { index, entry in
            let text = (entry.german ?? entry.original)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(index + 1). \(entry.speaker): \(text)"
        }.joined(separator: "\n")
    }

    /// Liest die Abschnitte aus der Modellantwort. Keine Reparatur: was nicht
    /// als Liste von Titel und Nummern dasteht, gilt als nicht gelesen.
    static func parseSections(_ text: String) -> [TranscriptOutline.Section]? {
        let cleaned = TextUtilities.stripThinking(text)
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}"), start <= end,
              let data = String(cleaned[start...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["abschnitte"] as? [Any] else {
            return nil
        }
        var sections: [TranscriptOutline.Section] = []
        for element in raw {
            guard let entry = element as? [String: Any],
                  let title = entry["titel"] as? String,
                  let numbers = entry["nummern"] as? [Any] else { return nil }
            // Kein `compactMap`: eine Nummer, die keine Zahl ist, darf nicht
            // stillschweigend wegfallen – dann fehlte eine Äußerung in der
            // Datei, und die Prüfung hätte nichts mehr zu bemerken.
            var parsed: [Int] = []
            for number in numbers {
                if let value = number as? Int {
                    parsed.append(value)
                } else if let value = number as? Double, value == value.rounded() {
                    parsed.append(Int(value))
                } else {
                    return nil
                }
            }
            sections.append(TranscriptOutline.Section(title: title, entries: parsed))
        }
        return sections.isEmpty ? nil : sections
    }
}
