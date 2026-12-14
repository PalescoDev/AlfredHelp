import Foundation

/// Everything the user can configure. Persisted as JSON in `UserDefaults`.
public struct AppSettings: Codable, Sendable, Equatable {

    /// Wie der Systemton erfasst wird.
    public enum SystemAudioBackend: String, Codable, Sendable, CaseIterable, Identifiable {
        /// Apples dokumentierter Weg. Unabhängig vom Ausgabegerät, eine klar
        /// benannte Berechtigung, die macOS zuverlässig abfragt.
        case screenCapture
        /// Core-Audio-Prozess-Tap. Sparsamer, aber abhängig davon, dass sich das
        /// aktuelle Ausgabegerät in ein privates Aggregat einbinden lässt.
        case processTap

        public var id: String { rawValue }

        public var germanName: String {
            switch self {
            case .screenCapture: return "ScreenCaptureKit (empfohlen)"
            case .processTap: return "Core-Audio-Tap (sparsamer)"
            }
        }
    }

    // MARK: Audio
    public var systemAudioBackend: SystemAudioBackend = .screenCapture
    public var captureSystemAudio: Bool = true
    public var captureMicrophone: Bool = true
    /// Silence gate – keeps the recognizer idle while nobody is speaking.
    public var powerSaving: Bool = true

    // MARK: Languages
    /// Language spoken by the other side (system audio).
    public var systemAudioLocale: String = "en-US"
    /// Language the user speaks into the microphone.
    public var microphoneLocale: String = "de-DE"

    // MARK: Models
    /// Small model: live translation and question detection. Derived from the
    /// chosen answer model – the user never picks this one.
    public var fastModel: String = ""
    /// The one model the user chooses. Writes the answers.
    public var qualityModel: String = ""
    /// Start listening on launch only when the user opted in.
    public var autoStartSession: Bool = false
    /// Fehlende Voraussetzungen beim Start selbst nachinstallieren: Ollama, ein
    /// Sprachmodell, die Erkennungsdaten. Standardmäßig an – wer die App
    /// weitergibt, kann nicht voraussetzen, dass der Empfänger irgendetwas
    /// davon schon hat.
    public var installMissingDependencies: Bool = true
    /// How long Ollama keeps models resident between utterances.
    public var keepAlive: String = "30m"
    public var contextTokens: Int = 8192
    public var maxAnswerTokens: Int = 320

    /// Die Kontextgröße, mit der ein Modell angefordert werden muss – für
    /// einen Modellnamen genau eine.
    ///
    /// Ollama hält je geladenem Modellprozess genau eine Kontextgröße. Wird
    /// dieselbe Modellbezeichnung einmal mit 4096 und einmal mit 8192
    /// angefordert, verwirft Ollama den geladenen Prozess bei jedem Wechsel
    /// und lädt neu – `keep_alive` hilft dagegen nicht. Gemessen wurden so
    /// zehn Ladevorgänge in sieben Minuten, und die Zeit bis zum ersten Wort
    /// stieg auf 4,8–5,6 s, während dasselbe Modell von Hand in 1,2 s
    /// klassifiziert.
    ///
    /// Das fällt nur auf, wenn ein Modell mehrere Rollen übernimmt – also
    /// sobald bloß ein Modell installiert ist. Genau diese Aufstellung
    /// erzeugt `ModelCatalog.helperModel`, wenn kein kleineres Modell
    /// daneben liegt.
    ///
    /// Dient das Modell der Antwort, gilt die große Größe für alle seine
    /// Rollen. Das Fenster kleiner zu machen, um Arbeitsspeicher zu sparen,
    /// wurde in diesem Projekt schon gemessen und verworfen: die Abdeckung
    /// blieb gleich, das erste Token kam später und der Durchsatz fiel.
    public func contextTokens(forModel model: String) -> Int {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return contextTokens }
        if name == qualityModel.trimmingCharacters(in: .whitespacesAndNewlines) {
            return contextTokens
        }
        // Ein eigenes, kleineres Hilfsmodell behält sein knapperes Fenster:
        // es teilt den Prozess mit niemandem.
        return min(contextTokens, Self.helperContextTokens)
    }

    /// Fenster für ein eigenständiges Hilfsmodell. Übersetzung und
    /// Frageerkennung brauchen nicht mehr.
    public static let helperContextTokens = 4096

    // MARK: Behaviour
    public var translationEnabled: Bool = true
    public var autoAnswerEnabled: Bool = true
    public var answerLanguage: Prompts.AnswerLanguage = .german
    /// Only questions coming from the other side trigger an answer.
    public var answerOnlySystemAudio: Bool = true
    /// Heuristic score an utterance needs before the classifier is asked at all.
    public var questionHeuristicThreshold: Double = 0.3
    /// Above this the utterance is treated as a question without asking the
    /// classifier – saves a round trip on the obvious cases.
    ///
    /// 0,78 statt der früheren 0,95, gemessen mit dem Schwellen-Sweep in
    /// `QuestionBenchmarkTests` über beide Datensätze (423 Beispiele).
    ///
    /// Warum die 0,95 nicht zu halten waren: sie waren nie ein Messwert,
    /// sondern ein Sicherheitsabstand gegen einen Datensatz, der nichts
    /// beweisen konnte. `frageerkennung.json` ist der Satz, an dem die
    /// Heuristik entwickelt wurde – dort erreichen von 76 Nicht-Fragen fünf
    /// überhaupt die Stufe „Frage“, und keine davon kommt über 0,4. „Null
    /// Fehlalarme bei 0,75“ war auf diesen Daten eine Tautologie.
    ///
    /// Warum es 0,78 wurde und nicht 0,60: `frageerkennung-holdout.json`
    /// (182 Beispiele, 115 davon Nicht-Fragen, geschrieben ohne Blick in
    /// `TextUtilities`) zeigt eine sehr scharfe Kante, die im Abstimmsatz
    /// unsichtbar war. Auf beiden Sätzen zusammen:
    ///
    ///     Stufe 0,95 · 0,90 · 0,80   96 Beispiele, davon  1 Nicht-Frage
    ///     Stufe 0,75                 72 Beispiele, davon 20 Nicht-Fragen
    ///
    /// Die 0,75-Sprosse liegt bei 28 % Fehlalarm. Sie ist auch strukturell
    /// eine andere Klasse: von den 72 Beispielen dort endet **keines** auf
    /// einem Fragezeichen. Das sind Aussagesätze, die nur nach ihrem Bau als
    /// Frage gelesen werden – verbfirste Zusagen („Können wir gerne so
    /// machen“), höfliche Konjunktive („Wäre schön, wenn wir das bis Freitag
    /// hätten“), Konditionalsätze („Sollte das schiefgehen, rollen wir
    /// zurück“) und Ausrufe mit Fragewort („Was für ein Chaos war das
    /// gestern“). Genau diese Sprache füllt eine Besprechung. Eine Schwelle
    /// von 0,75 hätte 17 % aller Nicht-Fragen sofort beantwortet.
    ///
    /// 0,78 liegt bewusst *zwischen* den Sprossen der Konfidenzleiter und
    /// nicht auf 0,80: jeder Wert aus (0,75; 0,80] wirkt identisch, und ein
    /// Wert auf der Kante wäre ein Wert ohne Abstand. Sicherheitsabstand nach
    /// unten: 0,03 zur nächsten Stufe mit Fehlalarmen. In Beispielen
    /// ausgedrückt liegen zwischen 0,78 und 1,0 auf beiden Datensätzen
    /// zusammen 96 Beispiele mit genau einer Nicht-Frage darunter.
    ///
    /// Was das Absenken kostet: nach der Messung nichts – die Menge der
    /// sofortigen Fehlalarme ist bei 0,78 dieselbe wie bei 0,95 (ein Fall,
    /// „Es wäre gut, das nochmal gegenzulesen“, der über das zu breite Muster
    /// `"das nochmal"` in `repeatRequests` läuft und bei *jeder* Schwelle
    /// auftritt – er ist ein Defekt der Musterliste, nicht der Schwelle).
    /// Was es bringt: 95 statt 77 sofort beantwortete Fragen, die graue Zone
    /// schrumpft von 116 auf 98. Rund 18 Fragen sparen die Modellrunde von
    /// ~300 ms Median.
    ///
    /// Die Abwägung dahinter: ein sofortiger Fehlalarm bleibt als Karte
    /// stehen, bis die nächste Frage kommt – eine Gegenprüfung durch das
    /// Modell gibt es nicht mehr, sie hat gemessen nie etwas verworfen. Das
    /// rechtfertigt den Schritt bis an die Kante, nicht darüber hinaus: bei
    /// 0,75 träfe es jede sechste Nicht-Frage, und Nicht-Fragen sind in einer
    /// Besprechung die überwältigende Mehrheit der Äußerungen.
    ///
    /// Der Abstand ist eine einzige Sprosse breit. Hebt eine künftige Regel
    /// eine der 20 Formulierungen von 0,75 auf 0,80, kippt der Wert sofort –
    /// deshalb hängt am Sweep-Test eine Zusicherung, die genau das bemerkt.
    public var questionCertaintyShortcut: Double = 0.78
    public var summarizeEveryUtterances: Int = 14
    public var verbatimTurns: Int = 12
    /// Free-form background about the user; folded into the answer prompt.
    public var userProfile: String = ""
    /// Ordner mit eigenen Unterlagen (Notizen, Agenda, Produktblätter), aus
    /// denen zu jeder Frage passende Abschnitte mitgegeben werden. Leer heißt
    /// aus – ohne ausdrückliche Wahl liest die App keine Dateien des Nutzers.
    public var knowledgeFolderPath: String = ""
    /// Vor der Antwort prüfen, ob die gefragte Angabe vorliegt (siehe
    /// `EvidenceCheck`). Kostet im Median rund 0,6 Sekunden bis zum ersten Wort.
    public var verifyEvidence: Bool = true

    // MARK: Interface
    public var overlayHiddenFromScreenSharing: Bool = true
    public var overlayOpacity: Double = 1.0
    public var showOriginalText: Bool = true
    public var overlayFontSize: Double = 14
    public var storeTranscripts: Bool = true
    /// Wohin die fertigen Gesprächsprotokolle geschrieben werden.
    ///
    /// Ein absoluter POSIX-Pfad auf einen **Ordner**, oder leer. Leer heißt
    /// Vorgabe, und zwar genau der bisherige Ort unter Application Support –
    /// eine frische Installation verhält sich damit wie jede Fassung davor,
    /// und es gibt keinen Pfad, der auf einem anderen Rechner ins Leere
    /// zeigt. Ein führendes `~` ist erlaubt und wird beim Lesen aufgelöst,
    /// damit ein von Hand gesetzter Wert nicht an der Tilde scheitert.
    ///
    /// Der Pfad wird hier **nicht** geprüft: ob er noch existiert, entscheidet
    /// sich erst beim Schreiben (siehe `SessionArchive.resolvedLocation`).
    /// Eine Prüfung beim Speichern der Einstellung wäre ohnehin nur eine
    /// Momentaufnahme – die externe Platte wird danach abgezogen, nicht davor.
    public var transcriptFolderPath: String = ""
    public var launchOverlayOnStart: Bool = true
    /// Wurde der Systemton schon einmal mit echten Samples verifiziert?
    public var systemAudioVerified: Bool = false
    /// Welcher Aufnahmeweg wurde dabei tatsächlich geprüft?
    public var verifiedSystemAudioBackend: SystemAudioBackend? = nil
    /// Code-Signatur, unter der die Verifikation gelang. Ändert sie sich, ist
    /// die macOS-Freigabe hinfällig und muss erneut erteilt werden.
    public var verifiedCodeHash: String = ""

    public init() {}

    /// Jedes Feld einzeln, jedes optional.
    ///
    /// Das synthetische `Codable`-Decoding scheitert komplett, sobald der
    /// gespeicherten Fassung auch nur ein Feld fehlt – und ein Update, das ein
    /// Feld ergänzt, macht damit stillschweigend **alle** Einstellungen des
    /// Nutzers zunichte. Genau das ist in der Entwicklung zweimal passiert
    /// (Modellwahl weg, Sichtbarkeits-Schalter umgesprungen). Fehlende Felder
    /// bekommen deshalb ihren Standardwert, vorhandene bleiben erhalten.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()

        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            // `try?` faltet das doppelte Optional schon zusammen; ein `as? T`
            // stand hier zusätzlich und tat nachweislich nichts (Compilerwarnung
            // „conditional downcast … does nothing").
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }

        systemAudioBackend = value(.systemAudioBackend, defaults.systemAudioBackend)
        captureSystemAudio = value(.captureSystemAudio, defaults.captureSystemAudio)
        captureMicrophone = value(.captureMicrophone, defaults.captureMicrophone)
        powerSaving = value(.powerSaving, defaults.powerSaving)
        systemAudioLocale = value(.systemAudioLocale, defaults.systemAudioLocale)
        microphoneLocale = value(.microphoneLocale, defaults.microphoneLocale)
        fastModel = value(.fastModel, defaults.fastModel)
        qualityModel = value(.qualityModel, defaults.qualityModel)
        autoStartSession = value(.autoStartSession, defaults.autoStartSession)
        installMissingDependencies = value(.installMissingDependencies, defaults.installMissingDependencies)
        keepAlive = value(.keepAlive, defaults.keepAlive)
        contextTokens = value(.contextTokens, defaults.contextTokens)
        maxAnswerTokens = value(.maxAnswerTokens, defaults.maxAnswerTokens)
        translationEnabled = value(.translationEnabled, defaults.translationEnabled)
        autoAnswerEnabled = value(.autoAnswerEnabled, defaults.autoAnswerEnabled)
        answerLanguage = value(.answerLanguage, defaults.answerLanguage)
        answerOnlySystemAudio = value(.answerOnlySystemAudio, defaults.answerOnlySystemAudio)
        questionHeuristicThreshold = value(.questionHeuristicThreshold, defaults.questionHeuristicThreshold)
        questionCertaintyShortcut = value(.questionCertaintyShortcut, defaults.questionCertaintyShortcut)
        summarizeEveryUtterances = value(.summarizeEveryUtterances, defaults.summarizeEveryUtterances)
        verbatimTurns = value(.verbatimTurns, defaults.verbatimTurns)
        userProfile = value(.userProfile, defaults.userProfile)
        knowledgeFolderPath = value(.knowledgeFolderPath, defaults.knowledgeFolderPath)
        verifyEvidence = value(.verifyEvidence, defaults.verifyEvidence)
        overlayHiddenFromScreenSharing = value(.overlayHiddenFromScreenSharing, defaults.overlayHiddenFromScreenSharing)
        overlayOpacity = value(.overlayOpacity, defaults.overlayOpacity)
        showOriginalText = value(.showOriginalText, defaults.showOriginalText)
        overlayFontSize = value(.overlayFontSize, defaults.overlayFontSize)
        storeTranscripts = value(.storeTranscripts, defaults.storeTranscripts)
        transcriptFolderPath = value(.transcriptFolderPath, defaults.transcriptFolderPath)
        launchOverlayOnStart = value(.launchOverlayOnStart, defaults.launchOverlayOnStart)
        systemAudioVerified = value(.systemAudioVerified, defaults.systemAudioVerified)
        verifiedSystemAudioBackend = value(.verifiedSystemAudioBackend, defaults.verifiedSystemAudioBackend)
        verifiedCodeHash = value(.verifiedCodeHash, defaults.verifiedCodeHash)
    }

    /// Der eingestellte Protokollordner als URL – `nil`, wenn die Vorgabe gilt.
    ///
    /// Leerraum zählt als leer: ein versehentliches Leerzeichen soll nicht als
    /// Pfad durchgehen, und ein relativer Pfad auch nicht. Das Arbeitsverzeichnis
    /// einer App aus dem Finder ist `/`, ein relativer Wert hieße also ein Ort,
    /// den niemand gewählt hat.
    public var transcriptFolderURL: URL? { Self.folderURL(transcriptFolderPath) }

    /// Der Ordner mit den eigenen Unterlagen – `nil`, wenn keiner gewählt ist.
    public var knowledgeFolderURL: URL? { Self.folderURL(knowledgeFolderPath) }

    private static func folderURL(_ path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    public var systemLocale: Locale { Locale(identifier: systemAudioLocale) }
    public var microphoneLocaleValue: Locale { Locale(identifier: microphoneLocale) }

    /// Human-readable name of the conversation language, used inside prompts.
    public var conversationLanguageName: String {
        let locale = Locale(identifier: systemAudioLocale)
        guard let code = locale.language.languageCode?.identifier else { return systemAudioLocale }
        return Locale(identifier: "de_DE").localizedString(forLanguageCode: code) ?? systemAudioLocale
    }

    /// True when the other side already speaks German – translation is skipped.
    public var systemAudioIsGerman: Bool {
        Locale(identifier: systemAudioLocale).language.languageCode?.identifier == "de"
    }
}

/// Persists `AppSettings`. Reads are cheap; writes are debounced by the caller.
public final class SettingsStore: @unchecked Sendable {

    private static let key = "io.github.PalescoDev.alfredhelp.settings.v1"
    private static let legacyKey = "io.github.fvulcan.alfredhelp.settings.v1"
    private static let autoStartOptInMigrationKey = "io.github.PalescoDev.alfredhelp.autoStartOptInMigration.v1"
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cached: AppSettings

    public convenience init() {
        self.init(defaults: .standard, legacyDefaults: nil)
    }

    public convenience init(defaults: UserDefaults) {
        self.init(defaults: defaults, legacyDefaults: nil)
    }

    init(defaults: UserDefaults, legacyDefaults: UserDefaults?) {
        self.defaults = defaults
        let currentData = defaults.data(forKey: Self.key)
        let legacyData: Data?
        if currentData == nil {
            legacyData = defaults.data(forKey: Self.legacyKey)
                ?? legacyDefaults?.data(forKey: Self.legacyKey)
        } else {
            legacyData = nil
        }
        let savedData = currentData ?? legacyData
        if let data = savedData,
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.cached = decoded
        } else {
            self.cached = AppSettings()
        }

        if currentData == nil, legacyData != nil,
           let data = try? JSONEncoder().encode(self.cached) {
            defaults.set(data, forKey: Self.key)
        }

        // Früher war automatisches Zuhören standardmäßig eingeschaltet. Die
        // erste Version mit Opt-in schaltet diesen alten Standard einmalig aus;
        // eine bewusste spätere Auswahl des Nutzers bleibt erhalten.
        if !defaults.bool(forKey: Self.autoStartOptInMigrationKey) {
            if savedData != nil {
                self.cached.autoStartSession = false
                if let data = try? JSONEncoder().encode(self.cached) {
                    defaults.set(data, forKey: Self.key)
                }
            }
            defaults.set(true, forKey: Self.autoStartOptInMigrationKey)
        }
    }

    public var settings: AppSettings {
        get { lock.withLock { cached } }
        set {
            lock.withLock { cached = newValue }
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.key)
            }
        }
    }

    /// Liest die gespeicherten Einstellungen, ohne etwas zu schreiben.
    ///
    /// `SessionArchive` braucht den eingestellten Protokollordner, ist aber
    /// statisch und hat keinen Store zur Hand. Ein `SettingsStore()` dafür
    /// anzulegen wäre falsch: dessen `init` schreibt – die Übernahme des alten
    /// Schlüssels und die einmalige Opt-in-Umstellung. Beides beim Speichern
    /// eines Protokolls auszulösen, womöglich aus einem Test heraus, wäre ein
    /// Nebeneffekt an einer Stelle, die nur lesen will.
    ///
    /// Bewusst nur der aktuelle Schlüssel: die Einstellung für den Ordner ist
    /// neu, unter dem alten Schlüssel kann sie nicht liegen.
    public static func storedSettings(in defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return decoded
    }

    public func update(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
    }
}
