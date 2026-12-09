import Testing
import Foundation
@testable import AlfredHelpCore

/// Attrappe für Ollama, die jede Anfrage mitschreibt: Modellname, angeforderte
/// Kontextgröße (`num_ctx`) und ob der Aufruf abgerissen wurde.
///
/// Genau diese drei Angaben braucht die Diagnose zu „erkennt die Frage,
/// beantwortet sie nicht": am laufenden System startet llama-server zehnmal in
/// sieben Minuten, abwechselnd mit `-c 4096` und `-c 8192`, obwohl `keep_alive`
/// auf 30 Minuten steht. Ollama kann denselben Prozess nicht für zwei
/// Kontextgrößen halten; solange `fastModel == qualityModel` ist, lädt jede
/// einzelne Frage das Modell zweimal neu.
final class AutoAnswerRequestLog: URLProtocol, @unchecked Sendable {

    enum Kind: String, Sendable {
        case classify, answer, summary, other
    }

    struct Call: Sendable, CustomStringConvertible {
        let kind: Kind
        let model: String
        let numCtx: Int?

        var description: String { "\(kind.rawValue) \(model) num_ctx=\(numCtx.map(String.init) ?? "-")" }
    }

    /// Wie die Antwortanfrage behandelt wird.
    enum AnswerMode: Sendable {
        /// Antwortet sofort mit einer vollständigen strukturierten Antwort.
        case reply
        /// Lässt die Verbindung offen, ohne ein einziges Token zu senden –
        /// das ist der Zustand „Modell lädt noch".
        case hold
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var calls: [Call] = []
    nonisolated(unsafe) private static var verdict = ""
    nonisolated(unsafe) private static var answerMode: AnswerMode = .reply
    nonisolated(unsafe) private static var abortedSilentAnswers = 0
    /// Antwortaufrufe, die noch kein Token geliefert haben.
    nonisolated(unsafe) private static var silentAnswers = Set<ObjectIdentifier>()

    static func configure(verdict: String, answerMode: AnswerMode) {
        lock.withLock {
            self.verdict = verdict
            self.answerMode = answerMode
            calls = []
            abortedSilentAnswers = 0
            silentAnswers = []
        }
    }

    static func allCalls() -> [Call] { lock.withLock { calls } }

    static func answerCallCount() -> Int {
        lock.withLock { calls.filter { $0.kind == .answer }.count }
    }

    /// Angeforderte Kontextgrößen für ein Modell – über alle Aufgaben hinweg.
    static func requestedContexts(for model: String) -> Set<Int> {
        lock.withLock {
            Set(calls.filter { $0.model == model }.compactMap(\.numCtx))
        }
    }

    /// Wie oft ein noch stummer Antwortaufruf abgebrochen wurde.
    static func abortedAnswersWithoutToken() -> Int {
        lock.withLock { abortedSilentAnswers }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        let object = body.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        } ?? [:]
        let model = object["model"] as? String ?? ""
        let options = object["options"] as? [String: Any]
        let numCtx = (options?["num_ctx"] as? NSNumber)?.intValue
        let properties = ((object["format"] as? [String: Any])?["properties"]) as? [String: Any]

        let kind: Kind
        if properties?["status"] != nil {
            kind = .classify
        } else if properties?["spoken"] != nil {
            kind = .answer
        } else if properties?["zusammenfassung"] != nil {
            kind = .summary
        } else {
            kind = .other
        }

        let mode = Self.lock.withLock { () -> AnswerMode in
            Self.calls.append(Call(kind: kind, model: model, numCtx: numCtx))
            return Self.answerMode
        }

        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        if kind == .answer, mode == .hold {
            // Hält die Verbindung offen und gilt damit als „noch kein Token".
            Self.lock.withLock { _ = Self.silentAnswers.insert(ObjectIdentifier(self)) }
            return
        }

        let payload: String
        switch kind {
        case .classify:
            let verdict = Self.lock.withLock { Self.verdict }
            payload = #"{"message":{"content":""# + verdict + #""},"done":true}"#
        case .answer:
            let answer = #"{\"spoken\":\"Etwa so lange wie der letzte Durchlauf.\","#
                + #"\"details\":\"\",\"confidence\":\"medium\",\"missingContext\":[]}"#
            payload = #"{"message":{"content":""# + answer + #""},"done":true}"#
        case .summary, .other:
            payload = #"{"message":{"content":"{}"},"done":true}"#
        }
        client?.urlProtocol(self, didLoad: Data((payload + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.lock.withLock {
            if Self.silentAnswers.remove(ObjectIdentifier(self)) != nil {
                Self.abortedSilentAnswers += 1
            }
        }
    }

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

/// Hält das vom Nutzer gemeldete Verhalten fest: „Er erkennt die Frage, aber
/// beantwortet sie nicht automatisch."
///
/// Beide Prüfungen unten laufen ausdrücklich mit `fastModel == qualityModel`
/// – der einzigen Konfiguration, die auf dem betroffenen Rechner möglich ist,
/// weil dort nur `gemma3:4b` installiert ist.
@Suite("Automatische Antwort – Regression", .serialized)
struct AutoAnswerRegressionTests {

    private final class EventBox: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PipelineEvent] = []
        func add(_ event: PipelineEvent) { lock.withLock { events.append(event) } }
        func startedCount() -> Int {
            lock.withLock { events.filter { if case .answerStarted = $0 { true } else { false } }.count }
        }
        func finishedCount() -> Int {
            lock.withLock { events.filter { if case .answerFinished = $0 { true } else { false } }.count }
        }
    }

    /// Die Einstellungen des betroffenen Rechners, einschließlich des einen
    /// installierten Modells in beiden Rollen.
    private func settings() -> AppSettings {
        var settings = AppSettings()
        settings.autoAnswerEnabled = true
        settings.answerOnlySystemAudio = true
        settings.translationEnabled = false
        settings.systemAudioLocale = "de-DE"
        settings.qualityModel = "gemma3:4b"
        settings.fastModel = "gemma3:4b"
        settings.questionHeuristicThreshold = 0.15
        settings.questionCertaintyShortcut = 0.95
        settings.maxAnswerTokens = 420
        settings.contextTokens = 8192
        settings.keepAlive = "30m"
        return settings
    }

    private func client() -> OllamaClient {
        OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [AutoAnswerRequestLog.self]
        )
    }

    private func utterance(_ text: String) -> Utterance {
        Utterance(
            source: .system,
            original: text,
            startSeconds: 0,
            endSeconds: 2,
            capturedAt: Clock.now(),
            confidence: 0.9
        )
    }

    private func eventually(
        _ predicate: @escaping @Sendable () -> Bool,
        attempts: Int = 300
    ) async -> Bool {
        for _ in 0..<attempts {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    /// Die eigentliche Ursache. Eine erkannte Frage löst zwei Anfragen an
    /// dasselbe Modell aus – Klassifikator und Antwort –, und beide verlangen
    /// eine andere Kontextgröße:
    ///
    ///   * `QuestionClassifier.swift:103` → `numCtx: 4096` (fest verdrahtet)
    ///   * `AssistantPipeline.swift:839`  → `numCtx: settings.contextTokens` (8192)
    ///
    /// Solange Schnell- und Antwortmodell verschieden sind, hält Ollama zwei
    /// Prozesse und das fällt nicht auf. Sind sie dasselbe Modell, verwirft
    /// Ollama den geladenen Prozess bei jedem Wechsel und lädt neu – gemessen
    /// 4,8 bis 5,6 s bis zum ersten Wort, obwohl dasselbe Modell von Hand in
    /// 1,2 s klassifiziert und in 4,1 s eine ganze Antwort schreibt. Unter
    /// Speicherdruck bleibt die Antwort ganz aus.
    @Test("Ein Modell wird nicht mit zwei Kontextgrößen angefordert")
    func oneModelKeepsOneContextSize() async {
        AutoAnswerRequestLog.configure(
            verdict: #"{\"status\":\"frage\",\"eigenstaendig\":\"\"}"#,
            answerMode: .reply
        )
        let pipeline = AssistantPipeline(client: client(), settings: settings())
        let box = EventBox()
        await pipeline.setEmitter { event, _ in box.add(event) }

        // Konfidenz 0,75 – unter der Sofort-Schwelle von 0,95, also entscheidet
        // der Klassifikator. Das ist der Weg, den der Nutzer tatsächlich geht.
        await pipeline.ingest(utterance("Könnt ihr uns den Stand zur Migration nennen"))
        #expect(await eventually { box.finishedCount() == 1 })

        let contexts = AutoAnswerRequestLog.requestedContexts(for: "gemma3:4b")
        let protocolOfCalls = AutoAnswerRequestLog.allCalls()
            .map(\.description)
            .joined(separator: " | ")

        // Beweis, dass das Szenario wirklich durchgelaufen ist.
        #expect(
            box.startedCount() == 1,
            Comment(rawValue: "Antwort wurde gar nicht gestartet: \(protocolOfCalls)")
        )

        // Der eigentliche Fehler: {4096, 8192} statt einer einzigen Größe.
        #expect(
            contexts.count == 1,
            Comment(rawValue: "Dasselbe Modell wird mit mehreren Kontextgrößen angefordert "
                + "(\(contexts.sorted())) – Ollama lädt es deshalb bei jeder Frage neu. \(protocolOfCalls)")
        )

        await pipeline.reset()
    }

    /// Der zweite gemessene Mechanismus. Unmittelbar nach „Answer started"
    /// meldet Ollama zweimal „client connection closed before llama-server
    /// finished loading, aborting load" mit HTTP 499, danach läuft ein zweiter
    /// Versuch durch.
    ///
    /// Die Stelle ist `AssistantPipeline.refineQuestionText`
    /// (`AssistantPipeline.swift:628-629`): `answerTask?.cancel()` und direkt
    /// danach `launchAnswer(activeAnswer)`. Der Kommentar dort begründet das
    /// damit, dass „die erste Generation schon läuft" – bei kaltem Modell läuft
    /// sie aber noch nicht, sondern lädt, und der Abbruch wirft den gesamten
    /// Ladevorgang weg. Der Neustart zahlt ihn ein zweites Mal.
    ///
    /// Geprüft wird deshalb nicht, ob ein zweiter Aufruf stattfindet – das darf
    /// er, und `PipelineTests.refinedQuestionReachesAnswerPrompt` verlangt es –,
    /// sondern ob der erste Aufruf abgerissen wird, obwohl er noch kein
    /// einziges Token geliefert hat.
    @Test("Umformulierung reißt einen noch stummen Antwortaufruf nicht ab")
    func refinementDoesNotAbortALoadingRequest() async {
        AutoAnswerRequestLog.configure(
            verdict: #"{\"status\":\"frage\",\"eigenstaendig\":\"\"}"#,
            answerMode: .hold
        )
        var configuration = settings()
        configuration.autoAnswerEnabled = false     // der Klick ist hier der Auslöser
        let pipeline = AssistantPipeline(client: client(), settings: configuration)
        let box = EventBox()
        await pipeline.setEmitter { event, _ in box.add(event) }

        let question = utterance("Und wie lange dauert das?")
        await pipeline.ingest(question)
        await pipeline.answer(utteranceID: question.id)
        #expect(await eventually { AutoAnswerRequestLog.answerCallCount() == 1 })

        // Das Modell lädt noch: kein Token ist angekommen. Jetzt kommt die
        // kontextauflösende Umformulierung des Klassifikators.
        await pipeline.refineQuestionText(
            for: question.id,
            to: "Wie lange dauert die Migration des Kundenportals?"
        )
        _ = await eventually { AutoAnswerRequestLog.abortedAnswersWithoutToken() > 0 }
        let aborted = AutoAnswerRequestLog.abortedAnswersWithoutToken()

        #expect(
            aborted == 0,
            Comment(rawValue: "Der laufende Antwortaufruf wurde \(aborted)× abgebrochen, ohne ein "
                + "Token geliefert zu haben – bei kaltem Modell verwirft das den Ladevorgang.")
        )

        await pipeline.reset()
    }
}
