import Testing
import Foundation
@testable import AlfredHelpCore

@Suite("Utterance-Zusammenbau")
struct AssemblerTests {

    private func event(_ text: String, at time: Double = 0, capturedAt: Double = 0) -> TranscriptEvent {
        TranscriptEvent(
            source: .system,
            text: text,
            isFinal: true,
            startSeconds: time,
            endSeconds: time + 1,
            confidence: 0.9,
            capturedAt: capturedAt
        )
    }

    @Test("Gibt vollständige Sätze sofort heraus")
    func emitsCompleteSentences() {
        let assembler = UtteranceAssembler(source: .system)
        let produced = assembler.append(event("How long does the reindex take? I mean roughly"))
        #expect(produced.count == 1)
        #expect(produced.first?.original == "How long does the reindex take?")
        #expect(assembler.pendingText == "I mean roughly")
    }

    @Test("Setzt Teilergebnisse über mehrere Events zusammen")
    func joinsAcrossEvents() {
        let assembler = UtteranceAssembler(source: .system)
        #expect(assembler.append(event("Der Rollout ist")).isEmpty)
        let produced = assembler.append(event("für März geplant."))
        #expect(produced.count == 1)
        #expect(produced.first?.original == "Der Rollout ist für März geplant.")
    }

    @Test("Zwischenergebnisse werden ignoriert")
    func ignoresVolatile() {
        let assembler = UtteranceAssembler(source: .system)
        let volatileEvent = TranscriptEvent(
            source: .system, text: "halb fertig", isFinal: false,
            startSeconds: 0, endSeconds: 1, confidence: nil
        )
        #expect(assembler.append(volatileEvent).isEmpty)
        #expect(assembler.pendingText.isEmpty)
    }

    @Test("Gibt nach Sprechpause auch ohne Satzzeichen heraus")
    func flushesOnSilence() {
        var options = UtteranceAssembler.Options()
        options.silenceFlushSeconds = 0.5
        let assembler = UtteranceAssembler(source: .system, options: options)
        _ = assembler.append(event("kein Satzzeichen hier", capturedAt: 100))

        #expect(assembler.flushIfIdle(now: 100.2) == nil)
        let flushed = assembler.flushIfIdle(now: 100.8)
        #expect(flushed?.original == "kein Satzzeichen hier")
        #expect(assembler.pendingText.isEmpty)
    }

    @Test("Sehr lange Fragmente werden nicht endlos gepuffert")
    func flushesOnLength() {
        var options = UtteranceAssembler.Options()
        options.maxPendingCharacters = 40
        let assembler = UtteranceAssembler(source: .system, options: options)
        let produced = assembler.append(
            event("das ist ein sehr langer fragmentierter Redefluss ohne jedes Satzzeichen")
        )
        #expect(produced.count == 1)
        #expect(assembler.pendingText.isEmpty)
    }
}

@Suite("JSON-Auswertung")
struct JSONTests {

    @Test("Findet das Objekt in umgebendem Text")
    func extractsEmbedded() {
        let data = ConversationMemory.extractJSON(from: "Hier: {\"frage\": true} – fertig")
        #expect(data != nil)
        let object = (try? JSONSerialization.jsonObject(with: data!)) as? [String: Any]
        #expect((object?["frage"] as? Bool) == true)
    }

    @Test("Verschachtelte Objekte werden vollständig gelesen")
    func extractsNested() {
        let text = "{\"a\": {\"b\": 1}, \"c\": \"}\"}"
        let data = ConversationMemory.extractJSON(from: text)
        #expect(data != nil)
        let object = (try? JSONSerialization.jsonObject(with: data!)) as? [String: Any]
        #expect((object?["c"] as? String) == "}")
    }

    @Test("Zusammenfassung wird korrekt gelesen")
    func parsesSummary() {
        let snapshot = ConversationMemory.parseSummary("""
        {"zusammenfassung":"Es geht um die Migration.",
         "kernpunkte":["Rollout im März","Freigabe fehlt"],
         "offene_punkte":["Wer macht die Abnahme?"]}
        """)
        #expect(snapshot?.summary == "Es geht um die Migration.")
        #expect(snapshot?.keyPoints.count == 2)
        #expect(snapshot?.openPoints == ["Wer macht die Abnahme?"])
        #expect(ConversationMemory.parseSummary(
            #"{"zusammenfassung":"Teilantwort","kernpunkte":[]}"#
        ) == nil)
    }

    @Test("Status wird im Teilstrom am ersten Buchstaben erkannt")
    func readsEarlyStatus() {
        #expect(QuestionClassifier.earlyDecision(in: "{\"status\": \"") == nil)
        #expect(QuestionClassifier.earlyDecision(in: "{\"status\": \"f") == true)
        #expect(QuestionClassifier.earlyDecision(in: "{\"status\":\"frage\",\"eig") == true)
        #expect(QuestionClassifier.earlyDecision(in: "{\"status\": \"k") == false)
        #expect(QuestionClassifier.earlyDecision(in: "{\"status\":\"unvoll") == false)
        #expect(QuestionClassifier.earlyDecision(in: "{\"eigen") == nil)
    }

    @Test("Vollständige Klassifikator-Antwort wird geparst")
    func parsesVerdict() {
        #expect(QuestionClassifier.parse(
            "{\"status\":\"frage\",\"eigenstaendig\":\"Warum wurde das so entschieden?\"}"
        ) == .question(standalone: "Warum wurde das so entschieden?"))
        #expect(QuestionClassifier.parse(
            "{\"status\":\"keine_frage\",\"eigenstaendig\":\"\"}"
        ) == .notQuestion)
        #expect(QuestionClassifier.parse(
            "{\"status\":\"unvollstaendig\",\"eigenstaendig\":\"\"}"
        ) == .incomplete)
    }
}

@Suite("Manuelle Antwort auf angeklickte Äußerung")
struct ManualAnswerTests {

    /// Sammelt Pipeline-Ereignisse threadsicher ein.
    private final class EventBox: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PipelineEvent] = []
        func add(_ event: PipelineEvent) { lock.withLock { events.append(event) } }
        func all() -> [PipelineEvent] { lock.withLock { events } }
    }

    private func makePipeline(qualityModel: String) async -> (AssistantPipeline, EventBox) {
        var settings = AppSettings()
        settings.autoAnswerEnabled = false      // die Erkennung hat nichts bemerkt
        settings.translationEnabled = false
        settings.qualityModel = qualityModel
        settings.fastModel = ""
        let pipeline = AssistantPipeline(client: OllamaClient(), settings: settings)
        let box = EventBox()
        await pipeline.setEmitter { event, _ in box.add(event) }
        return (pipeline, box)
    }

    @Test("Klick startet die Antwort ohne Frageerkennung")
    func clickStartsAnswer() async {
        // Ein erfundener Modellname: entscheidend ist, dass die Antwortkarte
        // sofort erscheint – nicht, ob die Generierung danach gelingt.
        let (pipeline, box) = await makePipeline(qualityModel: "testmodell")
        let utterance = Utterance(
            source: .system,
            original: "Der Rollout ist übrigens erst am Freitag.",
            startSeconds: 0, endSeconds: 1
        )
        await pipeline.ingest(utterance)
        await pipeline.answer(utteranceID: utterance.id)

        let started = box.all().compactMap { event -> AnswerCard? in
            if case .answerStarted(let card) = event { return card }
            return nil
        }
        #expect(started.count == 1)
        #expect(started.first?.id == utterance.id)
        #expect(started.first?.question == utterance.original)
        #expect(started.first?.wasManuallyTriggered == true)
    }

    @Test("Ohne Antwortmodell gibt es eine klare Fehlermeldung")
    func missingModelFailsLoudly() async {
        let (pipeline, box) = await makePipeline(qualityModel: "")
        let utterance = Utterance(
            source: .system, original: "Passt das für euch",
            startSeconds: 0, endSeconds: 1
        )
        await pipeline.ingest(utterance)
        await pipeline.answer(utteranceID: utterance.id)

        let sawFailure = box.all().contains {
            if case .failure = $0 { return true } else { return false }
        }
        #expect(sawFailure)
    }

    @Test("Wiederholen bewahrt die angezeigte kontextuelle Frage")
    func retryKeepsDisplayedQuestion() async {
        let (pipeline, box) = await makePipeline(qualityModel: "testmodell")
        let utterance = Utterance(
            source: .system,
            original: "Und warum?",
            startSeconds: 0, endSeconds: 1
        )
        await pipeline.ingest(utterance)
        await pipeline.answer(
            question: "Warum wurde der Rollout auf Freitag verschoben?",
            utteranceID: utterance.id
        )

        let started = box.all().compactMap { event -> AnswerCard? in
            if case .answerStarted(let card) = event { return card }
            return nil
        }
        #expect(started.first?.question == "Warum wurde der Rollout auf Freitag verschoben?")
        #expect(started.first?.wasManuallyTriggered == true)
    }

    @Test("Unbekannte Äußerung wird benannt statt ignoriert")
    func unknownUtteranceIsReported() async {
        let (pipeline, box) = await makePipeline(qualityModel: "testmodell")
        await pipeline.answer(utteranceID: UUID())

        let sawNotice = box.all().contains {
            if case .notice = $0 { return true } else { return false }
        }
        #expect(sawNotice)
        #expect(!box.all().contains {
            if case .answerStarted = $0 { return true } else { return false }
        })
    }
}

@Suite("Antwort-Pipeline – Fehler und Verfeinerung", .serialized)
struct AnswerPipelineBehaviorTests {

    private final class EventBox: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PipelineEvent] = []
        func add(_ event: PipelineEvent) { lock.withLock { events.append(event) } }
        func startedCount() -> Int {
            lock.withLock { events.filter { if case .answerStarted = $0 { true } else { false } }.count }
        }
        func startedQuestion(for utteranceID: UUID) -> String? {
            lock.withLock {
                for case .answerStarted(let card) in events where card.id == utteranceID {
                    return card.question
                }
                return nil
            }
        }
        func hasClassificationFailure() -> Bool {
            lock.withLock {
                events.contains {
                    if case .failure(let message) = $0 { message.contains("Frageerkennung") } else { false }
                }
            }
        }
        func hasFailedAnswer() -> Bool {
            lock.withLock {
                events.contains {
                    if case .answerFinished(let card) = $0 { card.errorMessage != nil } else { false }
                }
            }
        }
    }

    private func client() -> OllamaClient {
        OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [PipelineBehaviorTransport.self]
        )
    }

    private func settings(autoAnswer: Bool) -> AppSettings {
        var settings = AppSettings()
        settings.autoAnswerEnabled = autoAnswer
        settings.translationEnabled = false
        settings.qualityModel = "quality-test"
        settings.fastModel = ""
        return settings
    }

    private func utterance(_ text: String) -> Utterance {
        Utterance(
            source: .system,
            original: text,
            startSeconds: 0,
            endSeconds: 1,
            capturedAt: Clock.now()
        )
    }

    private func eventually(
        _ predicate: @escaping @Sendable () -> Bool,
        attempts: Int = 100
    ) async -> Bool {
        for _ in 0..<attempts {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    @Test("Fehlgeschlagene Antwort sperrt eine erneut gestellte Frage nicht")
    func failedAnswerDoesNotBecomeDuplicate() async {
        PipelineBehaviorTransport.configure(.failure)
        defer { PipelineBehaviorTransport.reset() }
        let pipeline = AssistantPipeline(client: client(), settings: settings(autoAnswer: true))
        let box = EventBox()
        await pipeline.setEmitter { event, _ in box.add(event) }

        await pipeline.ingest(utterance("Wie lange dauert die Migration?"))
        #expect(await eventually { box.hasFailedAnswer() })
        await pipeline.ingest(utterance("Wie lange dauert die Migration?"))
        #expect(await eventually { box.startedCount() == 2 })
        await pipeline.reset()
    }

    @Test("Das Modell kann eine Frage in Aussageform bestätigen")
    func modelConfirmsDeclarativeQuestion() async {
        PipelineBehaviorTransport.configure(.reply(
            #"{"message":{"content":"{\"status\":\"frage\",\"eigenstaendig\":\"Hast du getestet?\"}"},"done":true}"#
        ))
        defer { PipelineBehaviorTransport.reset() }
        var configuration = settings(autoAnswer: true)
        configuration.fastModel = "classifier-test"
        let pipeline = AssistantPipeline(client: client(), settings: configuration)
        let box = EventBox()
        await pipeline.setEmitter { event, _ in box.add(event) }
        let candidate = utterance("Du hast getestet.")

        await pipeline.ingest(candidate)

        #expect(await eventually { box.startedQuestion(for: candidate.id) != nil })
        #expect(box.startedQuestion(for: candidate.id) == "Hast du getestet?")
        await pipeline.reset()
    }

    @Test("Eine unsichere Frage braucht eine Modellbestätigung")
    func declarativeQuestionDoesNotFallBackAfterModelFailure() async {
        PipelineBehaviorTransport.configure(.failure)
        defer { PipelineBehaviorTransport.reset() }
        var configuration = settings(autoAnswer: true)
        configuration.fastModel = "classifier-test"
        let pipeline = AssistantPipeline(client: client(), settings: configuration)
        let box = EventBox()
        await pipeline.setEmitter { event, _ in box.add(event) }

        await pipeline.ingest(utterance("Du hast das schon getestet."))

        #expect(await eventually { box.hasClassificationFailure() })
        #expect(box.startedCount() == 0)
        await pipeline.reset()
    }

    @Test("Kontextualisierte Frage ersetzt den laufenden Ollama-Prompt")
    func refinedQuestionReachesAnswerPrompt() async {
        // Ein Token, dann hält die Verbindung. Das Token ist die Bedingung
        // für den Austausch: solange der laufende Aufruf stumm ist, wartet
        // er darauf, dass Ollama das Modell lädt, und ein Abbruch würde
        // diesen Ladevorgang wegwerfen. Dass bis dahin NICHT abgerissen
        // wird, hält „Umformulierung reißt einen noch stummen Antwortaufruf
        // nicht ab" in AutoAnswerRegressionTests fest – hier geht es um die
        // andere Hälfte des Vertrags: dass die umformulierte Frage
        // anschließend wirklich bei Ollama landet und nicht bloß auf der
        // Karte steht.
        PipelineBehaviorTransport.configure(.trickleThenHold(
            #"{"message":{"content":"Etwa"},"done":false}"#
        ))
        defer { PipelineBehaviorTransport.reset() }
        let pipeline = AssistantPipeline(client: client(), settings: settings(autoAnswer: false))
        let original = utterance("Und wie lange dauert das?")
        await pipeline.ingest(original)
        await pipeline.answer(utteranceID: original.id)
        #expect(await eventually { !PipelineBehaviorTransport.requestBodies().isEmpty })

        let standalone = "Wie lange dauert die Migration des Kundenportals?"
        await pipeline.refineQuestionText(for: original.id, to: standalone)
        #expect(await eventually {
            PipelineBehaviorTransport.requestBodies().contains { body in
                guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let messages = object["messages"] as? [[String: Any]] else { return false }
                return messages.contains { ($0["content"] as? String)?.contains(standalone) == true }
            }
        })
        await pipeline.reset()
    }

    @Test("Antwortanfrage erzwingt das strukturierte Schema")
    func answerRequestUsesSchema() async {
        PipelineBehaviorTransport.configure(.hold)
        defer { PipelineBehaviorTransport.reset() }
        let pipeline = AssistantPipeline(client: client(), settings: settings(autoAnswer: false))
        let original = utterance("Was ist der aktuelle Stand?")
        await pipeline.ingest(original)
        await pipeline.answer(utteranceID: original.id)
        #expect(await eventually {
            PipelineBehaviorTransport.requestBodies().contains { body in
                guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let format = object["format"] as? [String: Any],
                      let properties = format["properties"] as? [String: Any] else { return false }
                return properties["spoken"] != nil
                    && properties["details"] != nil
                    && properties["confidence"] != nil
                    && properties["missingContext"] != nil
            }
        })
        await pipeline.reset()
    }
}

@Suite("Übersetzung – leeres Modellergebnis", .serialized)
struct EmptyTranslationTests {

    private final class TranslationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [(german: String, isFinal: Bool)] = []
        func add(_ german: String, _ isFinal: Bool) {
            lock.withLock { events.append((german, isFinal)) }
        }
        func finals() -> [String] {
            lock.withLock { events.filter(\.isFinal).map(\.german) }
        }
    }

    /// Liefert das Modell nur „Übersetzung:", bleibt nach `cleanModelText` der
    /// leere String. Vorher endete der Lauf dann ohne jedes Ereignis: kein
    /// Abschluss, kein Fehler, kein Protokoll – und auf dem Schirm stand der
    /// letzte Zwischenstand für immer als halber Satz.
    @Test("Eine leer zurückkommende Übersetzung fällt auf das Original zurück")
    func emptyTranslationFallsBackToOriginal() async {
        var settings = AppSettings()
        settings.translationEnabled = true
        settings.autoAnswerEnabled = false
        settings.fastModel = "fast-test"
        settings.qualityModel = "quality-test"
        let pipeline = AssistantPipeline(
            client: OllamaClient(
                baseURL: URL(string: "http://127.0.0.1:11434")!,
                transport: [EmptyTranslationTransport.self]
            ),
            settings: settings
        )
        let box = TranslationBox()
        await pipeline.setEmitter { event, _ in
            if case .translation(_, let german, let isFinal) = event { box.add(german, isFinal) }
        }

        await pipeline.ingest(Utterance(
            source: .system, original: "How long does it take", startSeconds: 0, endSeconds: 1
        ))
        for _ in 0..<200 where box.finals().isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(box.finals() == ["How long does it take"])
        await pipeline.reset()
    }
}

@Suite("Gegenprüfung im Sofort-Pfad", .serialized)
struct ImmediatePathVetoTests {

    /// Im Sofort-Pfad läuft die Antwort schon; die Gegenprüfung darf deshalb
    /// nicht den vollen Klassifikatorprompt auf denselben Platz schicken.
    /// Gemessen 782 Prompt-Token und 2221 ms Aufrufdauer gegen 389 Token
    /// und 798 ms.
    @Test("Die Gegenprüfung schickt den schlanken Veto-Prompt, nicht den vollen")
    func verificationUsesTheVetoPrompt() async {
        VetoPromptTransport.reset()
        defer { VetoPromptTransport.reset() }
        var settings = AppSettings()
        settings.translationEnabled = false
        settings.autoAnswerEnabled = true
        settings.fastModel = "fast-test"
        settings.qualityModel = "quality-test"
        let pipeline = AssistantPipeline(
            client: OllamaClient(
                baseURL: URL(string: "http://127.0.0.1:11434")!,
                transport: [VetoPromptTransport.self]
            ),
            settings: settings
        )

        // Konfidenz über `questionCertaintyShortcut`: die Antwort startet
        // sofort, der Klassifikator ist nur noch Veto.
        await pipeline.ingest(Utterance(
            source: .system,
            original: "Wie lange dauert die Migration des Kundenportals?",
            startSeconds: 0, endSeconds: 1,
            capturedAt: Clock.now(),
            confidence: 0.9
        ))

        for _ in 0..<300 where VetoPromptTransport.classifyPrompts().isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let prompts = VetoPromptTransport.classifyPrompts()
        #expect(prompts.count == 1)
        #expect(prompts.first == Prompts.vetoClassifySystem,
                "Der Sofort-Pfad schickt noch den vollen Klassifikatorprompt")
        #expect(VetoPromptTransport.classifyFormats().allSatisfy { !$0.contains("eigenstaendig") },
                "Das Veto fordert noch die unverwertbare Umformulierung an")

        await pipeline.reset()
    }

    /// Der schlanke Prompt darf allein kein Veto auslösen: gemessen verwirft
    /// er vier von 94 echten Fragen der Sofort-Stufe, der volle keine. Ein
    /// Veto braucht deshalb die Gegenzeichnung des vollen Prompts – sonst
    /// wird dem Nutzer eine Karte weggenommen, die er schon liest.
    @Test("Ein Veto des schlanken Prompts wird vom vollen gegengezeichnet")
    func leanVetoNeedsConfirmation() async {
        VetoConfirmationTransport.reset()
        defer { VetoConfirmationTransport.reset() }
        var settings = AppSettings()
        settings.translationEnabled = false
        settings.autoAnswerEnabled = true
        settings.fastModel = "fast-test"
        settings.qualityModel = "quality-test"
        let pipeline = AssistantPipeline(
            client: OllamaClient(
                baseURL: URL(string: "http://127.0.0.1:11434")!,
                transport: [VetoConfirmationTransport.self]
            ),
            settings: settings
        )
        let discarded = DiscardBox()
        await pipeline.setEmitter { event, _ in
            if case .answerDiscarded = event { discarded.record() }
        }

        await pipeline.ingest(Utterance(
            source: .system,
            original: "Wie lange dauert die Migration des Kundenportals?",
            startSeconds: 0, endSeconds: 1,
            capturedAt: Clock.now(),
            confidence: 0.9
        ))

        // Der schlanke Prompt sagt „keine_frage", der volle widerspricht.
        for _ in 0..<300 where VetoConfirmationTransport.stages().count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(VetoConfirmationTransport.stages() == ["veto", "voll"],
                "Erst schlank, dann die Gegenprobe – in dieser Reihenfolge")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(discarded.count() == 0,
                "Die Antwort wurde allein auf das Urteil des schlanken Prompts verworfen")

        await pipeline.reset()
    }
}

private final class DiscardBox: @unchecked Sendable {
    private let lock = NSLock()
    private var discards = 0
    func record() { lock.withLock { discards += 1 } }
    func count() -> Int { lock.withLock { discards } }
}

/// Lässt den schlanken Prompt vetoieren und den vollen widersprechen.
/// Unterschieden werden beide am Schema: nur der volle verlangt
/// `eigenstaendig`.
private final class VetoConfirmationTransport: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String] = []

    static func reset() { lock.withLock { seen = [] } }
    static func stages() -> [String] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        let object = body.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        } ?? [:]
        let properties = ((object["format"] as? [String: Any])?["properties"]) as? [String: Any]
        let isClassify = properties?["status"] != nil
        let isFull = properties?["eigenstaendig"] != nil
        if isClassify {
            Self.lock.withLock { Self.seen.append(isFull ? "voll" : "veto") }
        }

        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let payload: String
        if isClassify, isFull {
            payload = #"{"message":{"content":"{\"status\":\"frage\",\"eigenstaendig\":\"\"}"},"done":true}"#
        } else if isClassify {
            payload = #"{"message":{"content":"{\"status\":\"keine_frage\"}"},"done":true}"#
        } else {
            payload = #"{"message":{"content":"{\"spoken\":\"Etwa zwei Tage.\",\"details\":\"\",\"confidence\":\"medium\",\"missingContext\":[]}"},"done":true}"#
        }
        client?.urlProtocol(self, didLoad: Data((payload + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result.isEmpty ? nil : result
    }
}

/// Schreibt die Systemprompts der Frageerkennungsanfragen mit. Erkannt werden
/// sie am Schema: nur die Frageerkennung verlangt das Feld `status`.
private final class VetoPromptTransport: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var prompts: [String] = []
    nonisolated(unsafe) private static var formats: [String] = []

    static func reset() { lock.withLock { prompts = []; formats = [] } }
    static func classifyPrompts() -> [String] { lock.withLock { prompts } }
    static func classifyFormats() -> [String] { lock.withLock { formats } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        let object = body.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        } ?? [:]
        let format = (object["format"] as? [String: Any]) ?? [:]
        let properties = format["properties"] as? [String: Any]
        let isClassify = properties?["status"] != nil
        if isClassify,
           let messages = object["messages"] as? [[String: Any]],
           let system = messages.first(where: { $0["role"] as? String == "system" })?["content"] as? String {
            let rendered = (try? JSONSerialization.data(withJSONObject: format))
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
            Self.lock.withLock {
                Self.prompts.append(system)
                Self.formats.append(rendered)
            }
        }

        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let payload = isClassify
            ? #"{"message":{"content":"{\"status\":\"frage\"}"},"done":true}"#
            : #"{"message":{"content":"{\"spoken\":\"Etwa zwei Tage.\",\"details\":\"\",\"confidence\":\"medium\",\"missingContext\":[]}"},"done":true}"#
        client?.urlProtocol(self, didLoad: Data((payload + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result.isEmpty ? nil : result
    }
}

@Suite("Vorrang auf dem einen Ollama-Platz", .serialized)
struct SlotPrecedenceTests {

    private func settings() -> AppSettings {
        var settings = AppSettings()
        settings.translationEnabled = true
        settings.autoAnswerEnabled = true
        settings.systemAudioLocale = "en-US"
        settings.fastModel = "fast-test"
        settings.qualityModel = "quality-test"
        settings.summarizeEveryUtterances = 1
        settings.verbatimTurns = 0
        return settings
    }

    private func pipeline(_ settings: AppSettings) -> AssistantPipeline {
        AssistantPipeline(
            client: OllamaClient(
                baseURL: URL(string: "http://127.0.0.1:11434")!,
                transport: [SlotPrecedenceTransport.self]
            ),
            settings: settings
        )
    }

    /// Ollama läuft mit einem Platz. Wer zuerst abschickt, gewinnt – und das
    /// war bisher die Übersetzung, weil `ingest` sie vor der Frageerkennung
    /// einstellte. Gemessen hat das jede automatisch beantwortete Frage
    /// 375–435 ms gekostet (erstes Token 679 ms allein, 1053–1115 ms mit
    /// 20 ms zuvor gestarteter Übersetzung).
    @Test("Die Übersetzung wartet, bis die Antwort ihr erstes Token hat")
    func translationYieldsToAnswer() async {
        SlotPrecedenceTransport.configure(holdAnswer: true)
        defer { SlotPrecedenceTransport.reset() }
        let pipeline = pipeline(settings())

        await pipeline.ingest(Utterance(
            source: .system,
            original: "How long does the migration take?",
            startSeconds: 0, endSeconds: 1,
            capturedAt: Clock.now(),
            confidence: 0.9
        ))

        // Der Antwortaufruf hängt ohne ein einziges Token – genau der Zustand
        // „Modell lädt noch".
        for _ in 0..<200 where SlotPrecedenceTransport.count(of: .answer) == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(SlotPrecedenceTransport.count(of: .answer) == 1)

        try? await Task.sleep(for: .milliseconds(400))
        #expect(SlotPrecedenceTransport.count(of: .translation) == 0,
                "Die Übersetzung hat dem noch stummen Antwortaufruf den Platz weggenommen")
        #expect(SlotPrecedenceTransport.count(of: .classify) == 0,
                "Die Gegenprüfung hat dem noch stummen Antwortaufruf den Platz weggenommen")

        await pipeline.reset()
    }

    /// Die Zusammenfassung belegt den Platz gemessene 7,8 s und ist nicht
    /// unterbrechbar. Sie lief bisher am Ende JEDER Äußerung los – also genau
    /// dann, wenn eine Antwort entstehen kann.
    @Test("Die Zusammenfassung startet nicht aus ingest, sondern erst in Ruhe")
    func summaryWaitsForAQuietSlot() async {
        SlotPrecedenceTransport.configure(holdAnswer: false)
        defer { SlotPrecedenceTransport.reset() }
        var configuration = settings()
        configuration.autoAnswerEnabled = false
        configuration.translationEnabled = false
        let pipeline = pipeline(configuration)

        await pipeline.ingest(Utterance(
            source: .system, original: "Der Rollout ist für März geplant.",
            startSeconds: 0, endSeconds: 1
        ))
        try? await Task.sleep(for: .milliseconds(500))
        #expect(SlotPrecedenceTransport.count(of: .summary) == 0,
                "Die Zusammenfassung startet noch aus ingest heraus")

        for _ in 0..<400 where SlotPrecedenceTransport.count(of: .summary) == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(SlotPrecedenceTransport.count(of: .summary) == 1,
                "Nach der Ruhephase muss sie laufen – sonst verdichtet sich das Gedächtnis nie")

        await pipeline.reset()
    }
}

/// Zählt die Anfragen nach Art. Die Art steht im angeforderten Schema:
/// `status` ist die Frageerkennung, `spoken` die Antwort, `zusammenfassung`
/// die Verdichtung; die Übersetzung schickt gar kein Schema.
private final class SlotPrecedenceTransport: URLProtocol, @unchecked Sendable {

    enum Kind: Sendable { case classify, answer, summary, translation }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var holdAnswer = false

    static func configure(holdAnswer hold: Bool) {
        lock.withLock {
            counts = [:]
            holdAnswer = hold
        }
    }

    static func reset() { configure(holdAnswer: false) }

    static func count(of kind: Kind) -> Int {
        lock.withLock { counts[key(kind), default: 0] }
    }

    private static func key(_ kind: Kind) -> String {
        switch kind {
        case .classify: return "classify"
        case .answer: return "answer"
        case .summary: return "summary"
        case .translation: return "translation"
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        let object = body.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        } ?? [:]
        let properties = ((object["format"] as? [String: Any])?["properties"]) as? [String: Any]
        let kind: Kind
        if properties?["status"] != nil { kind = .classify }
        else if properties?["spoken"] != nil { kind = .answer }
        else if properties?["zusammenfassung"] != nil { kind = .summary }
        else { kind = .translation }

        let hold = Self.lock.withLock { () -> Bool in
            Self.counts[Self.key(kind), default: 0] += 1
            return Self.holdAnswer
        }

        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if kind == .answer, hold { return }   // kein Token: das Modell lädt

        let payload: String
        switch kind {
        case .classify:
            payload = #"{"message":{"content":"{\"status\":\"frage\",\"eigenstaendig\":\"\"}"},"done":true}"#
        case .answer:
            payload = #"{"message":{"content":"{\"spoken\":\"Etwa zwei Tage.\",\"details\":\"\",\"confidence\":\"medium\",\"missingContext\":[]}"},"done":true}"#
        case .summary:
            payload = #"{"message":{"content":"{\"zusammenfassung\":\"ok\",\"kernpunkte\":[],\"offene_punkte\":[]}"},"done":true}"#
        case .translation:
            payload = #"{"message":{"content":"Wie lange dauert die Migration?"},"done":true}"#
        }
        client?.urlProtocol(self, didLoad: Data((payload + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result.isEmpty ? nil : result
    }
}

@Suite("Festgehaltenes Bruchstück ohne Fortsetzung", .serialized)
struct HeldFragmentTests {

    private final class QuestionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var questions: [String] = []
        func add(_ question: String) { lock.withLock { questions.append(question) } }
        func all() -> [String] { lock.withLock { questions } }
    }

    /// Vorher blieb ein zurückgehaltenes Bruchstück für immer liegen, wenn
    /// keine weitere Äußerung nachkam: `case .waiting` setzte keinen
    /// Zeitgeber. Die Frage verschwand lautlos.
    @Test("Ohne Fortsetzung wird das Bruchstück nach Ablauf noch einmal bewertet")
    func heldFragmentIsReassessedAfterDeadline() async {
        var settings = AppSettings()
        settings.translationEnabled = false
        settings.autoAnswerEnabled = true
        settings.fastModel = "classifier-test"
        settings.qualityModel = "quality-test"
        let pipeline = AssistantPipeline(
            client: OllamaClient(
                baseURL: URL(string: "http://127.0.0.1:11434")!,
                transport: [HeldFragmentTransport.self]
            ),
            settings: settings
        )
        await pipeline.setFragmentReassessDelayForTesting(0.05)
        let box = QuestionBox()
        await pipeline.setEmitter { event, _ in
            if case .answerStarted(let card) = event { box.add(card.question) }
        }

        // Dieser Text ist sichtbar abgerissen – die Heuristik hält ihn fest
        // und gibt ihn für sich genommen nicht zur Antwort frei.
        await pipeline.ingest(Utterance(
            source: .system,
            original: "Die Frage ist ob wir mit dem",
            startSeconds: 0, endSeconds: 1
        ))
        #expect(box.all().isEmpty, "Sofort darf daraus keine Antwort entstehen")

        for _ in 0..<200 where box.all().isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(box.all() == ["Bleiben wir bei dem alten Zeitplan?"])
        await pipeline.reset()
    }
}

/// Beurteilt jedes Bruchstück als Frage und liefert eine ausgeschriebene
/// Fassung – so wird sichtbar, dass die Wiederaufnahme das Modell erreicht.
private final class HeldFragmentTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        let line = #"{"message":{"content":"{\"status\":\"frage\",\"eigenstaendig\":\"Bleiben wir bei dem alten Zeitplan?\"}"},"done":true}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((line + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Zusammenfassung – unlesbares Ergebnis", .serialized)
struct UnreadableSummaryTests {

    private func utterance(_ text: String) -> Utterance {
        Utterance(source: .system, original: text, startSeconds: 0, endSeconds: 1)
    }

    /// Vorher wuchs daraus eine Dauerlast: jede weitere Äußerung löste einen
    /// neuen Volllauf über dieselbe, immer größere Scheibe aus – ohne Zähler,
    /// ohne Wartezeit, ohne Protokollzeile.
    @Test("Eine unlesbare Zusammenfassung wird nicht endlos wiederholt")
    func unreadableSummaryIsGivenUpAfterTwoAttempts() async {
        UnreadableSummaryTransport.reset()
        defer { UnreadableSummaryTransport.reset() }
        let memory = ConversationMemory(client: OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [UnreadableSummaryTransport.self]
        ))

        for index in 0..<2 {
            await memory.add(utterance("Wortmeldung \(index)"))
        }

        // Zwei Versuche: der erste zählt nur, der zweite gibt die Scheibe auf.
        for _ in 0..<2 {
            await memory.summarizeIfNeeded(model: "testmodell", every: 1, keepVerbatim: 0) { _ in }
            var waited = 0
            while await memory.isSummarizing, waited < 200 {
                try? await Task.sleep(for: .milliseconds(10))
                waited += 1
            }
        }
        #expect(UnreadableSummaryTransport.requestCount == 2)
        #expect(await memory.current().summarizedUtterances == 2)
        #expect(await memory.current().summary.isEmpty)

        // Dritter Anlauf ohne neues Material: der Index ist vorgerückt, also
        // geht keine Anfrage mehr hinaus.
        await memory.summarizeIfNeeded(model: "testmodell", every: 1, keepVerbatim: 0) { _ in }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(UnreadableSummaryTransport.requestCount == 2)
    }
}

/// Liefert eine abgeschnittene, nicht lesbare Zusammenfassung – genau das, was
/// ein in den Token-Deckel gelaufener Aufruf zurückgibt.
private final class UnreadableSummaryTransport: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var started = 0

    static var requestCount: Int { lock.withLock { started } }
    static func reset() { lock.withLock { started = 0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.started += 1 }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        let line = #"{"message":{"content":"{\"zusammenfassung\":\"Es geht um die Migration"},"done":true}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((line + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Antwortet mit einem Text, von dem `cleanModelText` nichts übrig lässt.
/// Eigener Transport statt `PipelineBehaviorTransport`: dessen Zustand ist
/// global, und zwei Suiten laufen nebeneinander.
private final class EmptyTranslationTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        let line = #"{"message":{"content":"Übersetzung:"},"done":true}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((line + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Captures requests for the actor-level behavior tests. In hold mode the HTTP
/// stream deliberately remains open until cancellation, making the refinement
/// race deterministic without sleeping inside production code.
final class PipelineBehaviorTransport: URLProtocol, @unchecked Sendable {
    enum Mode {
        case failure
        case hold
        case reply(String)
        /// Liefert ein Stück und hält die Verbindung danach offen.
        ///
        /// Dafür gibt es diesen Modus: Ein Antwortaufruf, der noch kein Token
        /// geliefert hat, wartet in der Regel darauf, dass Ollama das Modell
        /// lädt – ihn abzureißen verwirft den Ladevorgang. Die Pipeline hält
        /// eine Umformulierung deshalb zurück, bis das erste Token da ist.
        /// Wer den Austausch prüfen will, muss dieses Token also liefern.
        case trickleThenHold(String)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var mode: Mode = .failure
    nonisolated(unsafe) private static var bodies: [Data] = []

    static func configure(_ mode: Mode) {
        lock.withLock {
            self.mode = mode
            bodies = []
        }
    }

    static func reset() {
        lock.withLock {
            mode = .failure
            bodies = []
        }
    }

    static func requestBodies() -> [Data] { lock.withLock { bodies } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        let current = Self.lock.withLock { () -> Mode in
            if let body { Self.bodies.append(body) }
            return Self.mode
        }
        let status: Int
        switch current {
        case .failure: status = 500
        case .hold, .reply, .trickleThenHold: status = 200
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        switch current {
        case .failure:
            client?.urlProtocol(self, didLoad: Data("generation failed".utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .reply(let body):
            client?.urlProtocol(self, didLoad: Data((body + "\n").utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .hold:
            break
        case .trickleThenHold(let chunk):
            client?.urlProtocol(self, didLoad: Data((chunk + "\n").utf8))
        }
    }

    override func stopLoading() {}

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result.isEmpty ? nil : result
    }
}

@Suite("Gesprächsgedächtnis")
struct MemoryTests {

    private func utterance(_ text: String, source: AudioSourceKind = .system) -> Utterance {
        Utterance(source: source, original: text, startSeconds: 0, endSeconds: 1)
    }

    @Test("Kürzt den Verlauf auf das Token-Budget")
    func respectsBudget() async {
        let memory = ConversationMemory(client: OllamaClient())
        for index in 0..<20 {
            await memory.add(utterance("Wortmeldung Nummer \(index) mit etwas Text dahinter"))
        }
        let short = await memory.recentTranscript(turns: 20, tokenBudget: 40)
        let long = await memory.recentTranscript(turns: 20, tokenBudget: 4000)
        #expect(short.count < long.count)
        #expect(short.contains("Nummer 19"))
    }

    @Test("Übersetzungskontext bleibt kurz")
    func translationContextIsBounded() async {
        let memory = ConversationMemory(client: OllamaClient())
        for index in 0..<10 {
            await memory.add(utterance(String(repeating: "x", count: 120) + "\(index)"))
        }
        let context = await memory.translationContext(maxCharacters: 300)
        #expect(context.count <= 300)
    }

    @Test("Promptdarstellung enthält alle Abschnitte")
    func rendersPrompt() {
        var snapshot = MemorySnapshot()
        snapshot.summary = "Migration des Kundenportals."
        snapshot.keyPoints = ["Rollout im März"]
        snapshot.openPoints = ["Freigabe der Rechtsabteilung"]
        let text = snapshot.promptText
        #expect(text.contains("Migration"))
        #expect(text.contains("Kernpunkte:"))
        #expect(text.contains("Offen:"))
    }
}
