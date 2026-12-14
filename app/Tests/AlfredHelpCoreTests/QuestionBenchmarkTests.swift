import Testing
import Foundation
@testable import AlfredHelpCore

/// Loads `Benchmarks/frageerkennung.json` – the single labelled dataset both
/// benchmark stages share.
struct QuestionDataset {
    struct Example: Decodable {
        let text: String
        let kontext: String
        let lang: String
        let label: String       // frage | keine | unvollstaendig
        let kategorie: String
    }

    struct File: Decodable {
        let beispiele: [Example]
    }

    static func load(_ dateiname: String = "frageerkennung.json") throws -> [Example] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // AlfredHelpCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // Paketwurzel
            .appendingPathComponent("Benchmarks/\(dateiname)")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(File.self, from: data).beispiele
    }

    /// Der Haltedatensatz. Bewusst eine zweite Datei und nicht ein Flag in der
    /// ersten: `frageerkennung.json` ist der Satz, an dem die Heuristik
    /// *entwickelt* wurde – ein Teil seiner Negativbeispiele wurde ausdrücklich
    /// als Schatten der eigenen neuen Regeln geschrieben. Null Fehlalarme
    /// darauf sind deshalb kein Messwert, sondern eine Tautologie. Der
    /// Haltedatensatz entstand ohne Blick in `TextUtilities.swift` und ist die
    /// einzige Grundlage im Projekt, aus der sich eine Aussage über eine
    /// *ungesehene* Formulierung ableiten lässt.
    static func loadHoldout() throws -> [Example] {
        try load("frageerkennung-holdout.json")
    }
}

/// Wohin die Heuristik eine Äußerung bei einer gegebenen Sofort-Schwelle legt.
///
/// Steht hier einmal, weil drei Tests dieselbe Einordnung brauchen und drei
/// Kopien genau die Art von Doppelung wären, bei der später eine gepflegt wird
/// und die anderen nicht.
enum QuestionTier: String {
    /// Wird ohne Rückfrage beim Modell beantwortet.
    case sofort
    /// Wartet auf die Modellstufe – rund 300 ms Median.
    case pruefen
    case keine
    case unvollstaendig

    static func of(_ text: String, shortcut: Double, gate: Double) -> QuestionTier {
        switch TextUtilities.assessQuestion(text) {
        case .notQuestion: return .keine
        case .incomplete: return .unvollstaendig
        case .question(let confidence):
            if confidence >= shortcut { return .sofort }
            if confidence >= gate { return .pruefen }
            return .keine
        }
    }
}

/// Stage-1 benchmark: pure heuristic, runs on every `swift test`.
///
/// What must hold:
/// - The immediate-answer tier must never fire on a non-question: those
///   answers appear before any model can veto them.
/// - Real questions must not be dropped below the gate, because nothing
///   downstream ever sees them again.
///
/// Beide Schwellen stehen nicht mehr hier, sondern in `AppSettings` – der
/// Test misst, was ausgeliefert wird. Wo sie liegen dürfen, klärt der
/// Schwellen-Sweep in `HoldoutBenchmarkTests`.
@Suite("Frageerkennung – Heuristik-Benchmark")
struct HeuristicBenchmarkTests {

    /// Beide Schwellen kommen aus den ausgelieferten Standardwerten und nicht
    /// mehr aus Konstanten im Test. Vorher stand hier 0,95 fest verdrahtet –
    /// wer `AppSettings.questionCertaintyShortcut` verstellte, bekam davon im
    /// Test nichts mit, und die Zusicherung „0 sofortige Fehlalarme" galt
    /// stillschweigend für einen Wert, den die App gar nicht mehr benutzte.
    static let gate = AppSettings().questionHeuristicThreshold
    static let shortcut = AppSettings().questionCertaintyShortcut

    @Test("Konfusionsmatrix und Schwellen")
    func benchmark() throws {
        let examples = try QuestionDataset.load()
        #expect(examples.count >= 100)

        var immediateFalsePositives: [String] = []
        var droppedQuestions: [String] = []
        var incompleteAsQuestion: [String] = []
        var incompleteImmediate: [String] = []
        var counts: [String: [String: Int]] = [:]   // label -> predicted tier -> n

        for example in examples {
            let tier = QuestionTier.of(example.text, shortcut: Self.shortcut, gate: Self.gate)
            counts[example.label, default: [:]][tier.rawValue, default: 0] += 1

            if example.label == "keine" && tier == .sofort {
                immediateFalsePositives.append(example.text)
            }
            if example.label == "frage" && (tier == .keine || tier == .unvollstaendig) {
                droppedQuestions.append(example.text)
            }
            if example.label == "unvollstaendig" && (tier == .sofort || tier == .pruefen) {
                incompleteAsQuestion.append(example.text)
            }
            if example.label == "unvollstaendig" && tier == .sofort {
                incompleteImmediate.append(example.text)
            }
        }

        // Report for the transcript.
        print("── Heuristik-Konfusion (Zeile = Goldlabel) ──")
        for label in ["frage", "keine", "unvollstaendig"] {
            let row = counts[label] ?? [:]
            print(String(
                format: "%-14@ sofort:%3d  pruefen:%3d  keine:%3d  unvollst.:%3d",
                label as NSString,
                row["sofort"] ?? 0, row["pruefen"] ?? 0,
                row["keine"] ?? 0, row["unvollstaendig"] ?? 0
            ))
        }
        if !immediateFalsePositives.isEmpty {
            print("Sofort-FPs: \(immediateFalsePositives)")
        }
        if !droppedQuestions.isEmpty {
            print("Verlorene Fragen: \(droppedQuestions)")
        }
        if !incompleteAsQuestion.isEmpty {
            print("Fragmente als Frage: \(incompleteAsQuestion)")
        }

        // Hard requirements.
        #expect(immediateFalsePositives.isEmpty,
                "Nicht-Fragen dürfen nie die Sofort-Stufe erreichen")
        // Ein Fragment auf der **Sofort**-Stufe wäre eine Antwort auf einen
        // halben Satz, die kein Modell mehr abfangen kann – dafür gibt es
        // keine Toleranz. Auf der **Prüf**-Stufe entscheidet das Modell, und
        // dort wird ein bekannter Defekt namentlich geduldet, nach demselben
        // Muster wie `HoldoutBenchmarkTests.bekannteFehlalarme`: wegwünschen
        // würde die Zusicherung wertlos machen, namentlich dulden hält sie
        // scharf für alles andere und macht den offenen Defekt sichtbar.
        #expect(incompleteImmediate.isEmpty,
                "Fragmente dürfen keine sofortige Antwort auslösen")
        #expect(incompleteAsQuestion.sorted() == Self.bekannteFragmenteAufPruefstufe.sorted(),
                "Neues Fragment auf der Prüfstufe: \(incompleteAsQuestion)")

        let questionTotal = examples.filter { $0.label == "frage" }.count
        let dropped = droppedQuestions.count
        let gateRecall = Double(questionTotal - dropped) / Double(questionTotal)
        print(String(format: "Gate-Recall (Fragen, die Stufe 1 überleben): %.3f", gateRecall))
        #expect(gateRecall >= 0.95, "Zu viele Fragen fallen unter die Prüfschwelle")
    }

    /// Fragmente, die die Heuristik noch bis auf die Prüfstufe hebt, statt sie
    /// festzuhalten. Wer einen davon behebt, streicht ihn hier.
    ///
    /// `How many` steht hier, seit der Widerspruch zwischen den beiden
    /// Datensätzen aufgelöst ist: `frageerkennung.json` führte es als `frage`,
    /// der Haltedatensatz führt `Wie viele` und `How many of the` als
    /// `fragment`. Entschieden wurde zugunsten des Haltedatensatzes, und zwar
    /// am Verhalten der App: `unvollstaendig` kostet nichts, was schon
    /// beantwortbar wäre – `UtteranceStitcher` hält den Text auf dem weiten
    /// Halt (`maximumGapSeconds`, zusammengefügt auch ohne Zeitachse), und
    /// `AssistantPipeline.scheduleFragmentReassessment` legt nach 9 s noch
    /// einmal das Modell darauf, das die Auslassung zu einer selbständigen
    /// Frage ausschreibt. `frage` dagegen antwortet sofort und unwiderruflich
    /// auf „How many“ – ohne das Nomen, das sagt, *was* gezählt wird – und
    /// hält den Rest nur noch auf dem engen Halt (`sentenceEndGapSeconds`,
    /// Zeitachse zwingend) fest.
    ///
    /// `TextUtilities.structuralVerdict` zieht diese Grenze seit den
    /// Satzbau-Regeln selbst; die Liste ist deshalb leer.
    static let bekannteFragmenteAufPruefstufe: [String] = []

    @Test("Fragment-Erkennung fürs längere Warten im Assembler")
    func fragmentDetection() throws {
        let examples = try QuestionDataset.load().filter { $0.label == "unvollstaendig" }
        var missed: [String] = []
        for example in examples where !TextUtilities.endsIncomplete(example.text) {
            missed.append(example.text)
        }
        if !missed.isEmpty { print("Nicht als unvollständig erkannt: \(missed)") }
        #expect(Double(missed.count) / Double(examples.count) <= 0.2)
    }
}

/// Haltedatensatz-Benchmark: dieselbe Heuristik, andere Daten.
///
/// Warum es diese zweite Suite gibt: `frageerkennung.json` ist der Satz, an dem
/// die Heuristik entwickelt wurde. Dort erreichen von 76 Nicht-Fragen ganze
/// fünf überhaupt die Stufe „Frage“ – und ein Teil dieser Negativbeispiele
/// wurde erst geschrieben, als die zugehörigen Regeln schon standen. „Null
/// Fehlalarme“ auf so einem Satz ist kein Messwert über eine ungesehene
/// Formulierung, sondern eine Aussage über die Regeln über sich selbst.
///
/// `frageerkennung-holdout.json` dreht das Verhältnis um: 139 Nicht-Fragen
/// gegen 56 Fragen, mit Schwerpunkt auf Besprechungssprache, die *fast* wie
/// eine Frage klingt – berichtete Fragen („Er hat gefragt, wann wir liefern
/// können“), höfliche Konjunktive („Wäre schön, wenn wir das bis Freitag
/// hätten“), verbfirste Zusagen („Können wir gerne so machen“), Ausrufe mit
/// Fragewort („Was für ein Chaos war das gestern“), laut Gedachtes („Ich frag
/// mich, ob das überhaupt jemand braucht“).
///
/// Die vier Familien, an denen der auf den Abstimmsatz überangepasste Prompt
/// zerbrach – Konjunktiv-Wünsche, Bedingungssätze mit Verb an erster Stelle,
/// Ausrufe mit Fragewort, Zusagen – sind seither ausgebaut, und zwar **mit
/// echten Fragen derselben Bauart daneben** („Wäre praktisch, wenn …“ gegen
/// „Wäre es denkbar, …?“). Ohne diese Gegenstücke bestünde ein Prompt den
/// Satz, indem er die Familien pauschal verwirft, und der nächste Durchgang
/// würde den Fehler nur spiegeln statt ihn zu finden.
@Suite("Frageerkennung – Haltedatensatz")
struct HoldoutBenchmarkTests {

    @Test("Konfusionsmatrix auf ungesehenen Formulierungen")
    func holdout() throws {
        let examples = try QuestionDataset.loadHoldout()
        #expect(examples.count >= 150)
        // Der Zweck des Satzes steht und fällt mit dem Übergewicht der
        // Negativbeispiele. Kippt das durch eine spätere Erweiterung, ist die
        // Fehlalarm-Aussage wieder so dünn wie im Abstimmsatz.
        let negatives = examples.filter { $0.label == "keine" }.count
        let positives = examples.filter { $0.label == "frage" }.count
        #expect(negatives > positives, "Der Haltedatensatz lebt von den Negativbeispielen")

        let shortcut = HeuristicBenchmarkTests.shortcut
        let gate = HeuristicBenchmarkTests.gate

        var immediateFalsePositives: [String] = []
        var droppedQuestions: [String] = []
        var incompleteAsQuestion: [String] = []
        var counts: [String: [String: Int]] = [:]

        for example in examples {
            let tier = QuestionTier.of(example.text, shortcut: shortcut, gate: gate)
            counts[example.label, default: [:]][tier.rawValue, default: 0] += 1
            if example.label == "keine" && tier == .sofort {
                immediateFalsePositives.append(example.text)
            }
            if example.label == "frage" && (tier == .keine || tier == .unvollstaendig) {
                droppedQuestions.append(example.text)
            }
            if example.label == "unvollstaendig" && (tier == .sofort || tier == .pruefen) {
                incompleteAsQuestion.append(example.text)
            }
        }

        print("── Haltedatensatz-Konfusion (Zeile = Goldlabel) ──")
        for label in ["frage", "keine", "unvollstaendig"] {
            let row = counts[label] ?? [:]
            print(String(
                format: "%-14@ sofort:%3d  pruefen:%3d  keine:%3d  unvollst.:%3d",
                label as NSString,
                row["sofort"] ?? 0, row["pruefen"] ?? 0,
                row["keine"] ?? 0, row["unvollstaendig"] ?? 0
            ))
        }
        if !immediateFalsePositives.isEmpty { print("Sofort-FPs: \(immediateFalsePositives)") }
        if !droppedQuestions.isEmpty { print("Verlorene Fragen: \(droppedQuestions)") }
        if !incompleteAsQuestion.isEmpty { print("Fragmente als Frage: \(incompleteAsQuestion)") }

        let questionTotal = max(1, positives)
        let gateRecall = Double(questionTotal - droppedQuestions.count) / Double(questionTotal)
        print(String(format: "Gate-Recall auf dem Haltedatensatz: %.3f", gateRecall))

        // Die Konfidenzverteilung der Nicht-Fragen ist die eigentlich
        // interessante Zahl: sie sagt, wie viel Luft zwischen der höchsten
        // Nicht-Frage und der Sofort-Schwelle liegt. Auf dem Abstimmsatz
        // kommen die Nicht-Fragen nie über 0,4 – auf ungesehener Sprache
        // sieht das anders aus, und genau das soll im Protokoll stehen.
        var verteilung: [Double: [String]] = [:]
        for beispiel in examples where beispiel.label == "keine" {
            if case .question(let confidence) = TextUtilities.assessQuestion(beispiel.text) {
                verteilung[confidence, default: []].append(beispiel.text)
            }
        }
        print("── Nicht-Fragen, die die Stufe „Frage“ überhaupt erreichen ──")
        for stufe in verteilung.keys.sorted(by: >) {
            let texte = verteilung[stufe] ?? []
            print(String(format: "  %.2f × %2d", stufe, texte.count))
            for text in texte { print("        · \(text)") }
        }
        let hoechsteNichtFrage = verteilung.keys.max() ?? 0
        print(String(format: "Höchste Nicht-Frage: %.2f – ausgelieferte Schwelle: %.2f",
                     hoechsteNichtFrage, shortcut))

        // Bewusst keine Forderung „keine Fehlalarme“, sondern „kein *anderer*
        // Fehlalarm als der bekannte“. Der eine Fall läuft über das Muster
        // `"das nochmal"` in `repeatRequests` (TextUtilities) und trifft jeden
        // Satz der Bauart „…, das nochmal <Verb>“ – er sitzt fest auf 0,95 und
        // tritt bei jeder Schwelle auf. Ihn hier wegzuwünschen würde die
        // Zusicherung wertlos machen; ihn namentlich zu dulden hält den Test
        // scharf für alles andere und macht den offenen Defekt sichtbar.
        #expect(immediateFalsePositives == Self.bekannteFehlalarme,
                "Neue Nicht-Frage auf der Sofort-Stufe: \(immediateFalsePositives)")
    }

    /// Sofortige Fehlalarme, die nicht an der Schwelle hängen, sondern an
    /// einer zu breiten Musterliste. Wer einen davon behebt, streicht ihn hier.
    static let bekannteFehlalarme: [String] = []

    /// Der eigentliche Kalibrierungstest: bei welchem Wert bricht die
    /// Sofort-Stufe?
    ///
    /// Vorbild ist die Fenster-Messung in `StitchTests` – dieselbe Idee, nur
    /// mit einer Schwelle statt einer Frist: den ganzen Bereich abtasten,
    /// das Plateau ausdrucken, und den ausgelieferten Wert daraufhin prüfen,
    /// dass er *mit Abstand* darin liegt. Ein Plateau aus einem einzigen Wert
    /// wäre kein Plateau, sondern Zufall.
    ///
    /// Gemessen wird gegen **beide** Datensätze zusammen. Der Abstimmsatz
    /// allein würde jedes Absenken rechtfertigen, weil er die Regeln kennt;
    /// der Haltedatensatz allein hätte zu wenige echte Fragen, um die
    /// Sofort-Ausbeute zu beurteilen.
    @Test("Schwellen-Sweep: wo liegt das Plateau der Sofort-Schwelle?")
    func shortcutSweep() throws {
        let tuning = try QuestionDataset.load()
        let holdout = try QuestionDataset.loadHoldout()
        let gate = HeuristicBenchmarkTests.gate

        /// Die Konfidenzleiter in `TextUtilities.assessSentence` ist diskret:
        /// 0,4 · 0,5 · 0,55 · 0,6 · 0,65 · 0,7 · 0,75 · 0,8 · 0,9 · 0,95.
        /// Abgetastet wird auf den Sprossen **und** dazwischen – nur so wird
        /// sichtbar, dass der ausgelieferte Wert in einer Lücke sitzt und
        /// nicht auf einer Kante.
        let candidates: [Double] = [0.45, 0.55, 0.6, 0.65, 0.7, 0.75, 0.78, 0.8, 0.85, 0.9, 0.95]

        struct Zeile {
            let schwelle: Double
            let sofort: Int
            let grau: Int
            let fpAbstimm: [String]
            let fpHalte: [String]
        }

        func messen(_ schwelle: Double) -> Zeile {
            func zaehlen(_ satz: [QuestionDataset.Example]) -> (sofort: Int, grau: Int, fp: [String]) {
                var sofort = 0, grau = 0
                var fp: [String] = []
                for beispiel in satz {
                    let tier = QuestionTier.of(beispiel.text, shortcut: schwelle, gate: gate)
                    if beispiel.label == "frage" {
                        if tier == .sofort { sofort += 1 }
                        if tier == .pruefen { grau += 1 }
                    } else if tier == .sofort {
                        fp.append(beispiel.text)
                    }
                }
                return (sofort, grau, fp)
            }
            let a = zaehlen(tuning)
            let h = zaehlen(holdout)
            return Zeile(schwelle: schwelle,
                         sofort: a.sofort + h.sofort,
                         grau: a.grau + h.grau,
                         fpAbstimm: a.fp,
                         fpHalte: h.fp)
        }

        // Belegt, dass der Sprung zwischen 0,75 und 0,80 keine Datengrenze ist,
        // sondern eine Strukturgrenze: ab 0,80 vergibt die Heuristik ihre
        // Konfidenz fast nur noch an Sätze, die der Erkenner mit Fragezeichen
        // abgeschlossen hat – also an gemessene Intonation statt an Satzbau.
        var proStufe: [Double: (gesamt: Int, mitZeichen: Int, nichtFragen: Int)] = [:]
        for beispiel in tuning + holdout {
            guard case .question(let c) = TextUtilities.assessQuestion(beispiel.text) else { continue }
            var eintrag = proStufe[c] ?? (0, 0, 0)
            eintrag.gesamt += 1
            if beispiel.text.trimmingCharacters(in: .whitespaces).hasSuffix("?") { eintrag.mitZeichen += 1 }
            if beispiel.label != "frage" { eintrag.nichtFragen += 1 }
            proStufe[c] = eintrag
        }
        print("── Konfidenzleiter, beide Datensätze ──")
        print("Stufe | Beispiele | davon mit „?“ | davon Nicht-Fragen")
        for stufe in proStufe.keys.sorted(by: >) {
            let e = proStufe[stufe]!
            print(String(format: " %.2f |   %4d    |     %4d      |      %4d",
                         stufe, e.gesamt, e.mitZeichen, e.nichtFragen))
        }

        print("── Sofort-Schwelle, beide Datensätze ──")
        print("Schwelle | sofort | grau | FP Abstimmsatz | FP Haltedatensatz")
        var zeilen: [Double: Zeile] = [:]
        for kandidat in candidates {
            let z = messen(kandidat)
            zeilen[kandidat] = z
            print(String(format: "  %.2f   |  %4d  | %4d |       %3d      |       %3d",
                         z.schwelle, z.sofort, z.grau, z.fpAbstimm.count, z.fpHalte.count))
        }

        // Der Bezugspunkt ist der frühere Auslieferungswert 0,95 – die
        // vorsichtigste Einstellung, die je gefahren wurde. Das Plateau ist
        // der Bereich, in dem das Absenken *nichts kostet*: dieselben
        // Fehlalarme wie bei 0,95, kein einziger neuer. Absolute
        // Fehlalarmfreiheit taugt hier nicht als Maßstab, weil ein bekannter
        // Musterlisten-Defekt schon bei 0,95 zuschlägt (siehe
        // `bekannteFehlalarme`) und jede Schwelle gleichermaßen belastet.
        let referenz = messen(0.95)
        let referenzFP = Set(referenz.fpAbstimm + referenz.fpHalte)
        let plateau = candidates.filter {
            let z = zeilen[$0]!
            return Set(z.fpAbstimm + z.fpHalte) == referenzFP
        }
        print("Plateau (keine zusätzlichen Fehlalarme gegenüber 0,95): \(plateau)")

        let ausgeliefert = HeuristicBenchmarkTests.shortcut
        let hier = zeilen[ausgeliefert]
        #expect(hier != nil, "Der ausgelieferte Wert \(ausgeliefert) wird gar nicht abgetastet – Raster ergänzen")
        let gekauft = Set((hier?.fpAbstimm ?? []) + (hier?.fpHalte ?? [])).subtracting(referenzFP)
        #expect(plateau.contains(ausgeliefert),
                Comment(rawValue: "Die ausgelieferte Sofort-Schwelle kauft Fehlalarme, "
                        + "die es bei 0,95 nicht gab: \(gekauft.sorted())"))
        // Ein Plateau aus einem einzigen Wert wäre kein Plateau, sondern Zufall.
        #expect(plateau.count >= 3)

        // Der untere Rand des Plateaus ist die eigentliche Zahl, um die es
        // geht: unterhalb davon bricht die Sofort-Stufe, und zwar nicht
        // allmählich, sondern in einem Schritt. Wird dieser Rand nicht mehr
        // gefunden, hat die Messung ihre Trennschärfe verloren – dann sagt
        // auch das Plateau darüber nichts mehr.
        guard let untererRand = plateau.min(),
              let letzteSaubere = candidates.last(where: { $0 < untererRand }) else {
            Issue.record("Kein unterer Plateaurand im Raster – der Sweep misst nichts mehr")
            return
        }
        let unterhalb = zeilen[letzteSaubere]!
        let zusaetzlich = Set(unterhalb.fpAbstimm + unterhalb.fpHalte).subtracting(referenzFP)
        print(String(format: "Unterer Plateaurand: %.2f – eine Stufe tiefer (%.2f) kommen %d Fehlalarme dazu",
                     untererRand, letzteSaubere, zusaetzlich.count))
        print(String(format: "Sicherheitsabstand des ausgelieferten Werts nach unten: %.2f",
                     ausgeliefert - letzteSaubere))
        #expect(!zusaetzlich.isEmpty, """
                Unterhalb des Plateaus müsste es schlechter werden – tut es das nicht, \
                steht die Schwelle unnötig hoch oder der Haltedatensatz greift nicht mehr
                """)
        #expect(ausgeliefert > letzteSaubere,
                "Der ausgelieferte Wert liegt nicht über der letzten Stufe mit zusätzlichen Fehlalarmen")
    }
}

/// Stage-2 benchmark: the full shipped decision path including gemma3:4b.
/// Slow (one model call per mid-confidence example), therefore opt-in:
///
///     ALFREDHELP_LLM_BENCH=1 swift test --filter VollerPfad
///
/// Measures precision, recall, false positives/negatives and the decision
/// latency after end of sentence, then writes `Benchmarks/frage_report.txt`.
@Suite("Frageerkennung – VollerPfad", .serialized)
struct FullPathBenchmarkTests {

    /// Fehlalarme des **Prompts**, die hier namentlich geduldet werden, weil
    /// ihre Behebung in `Intelligence/Prompts.swift` gehört und nicht in den
    /// Datensatz. Dasselbe Muster wie `HoldoutBenchmarkTests.bekannteFehlalarme`:
    /// eine Liste ist eine Aussage, eine gesenkte Schwelle ist keine. Wer einen
    /// davon behebt, streicht ihn hier – und die Zusicherung „kein *anderer*
    /// Fehlalarm“ wird dadurch von sich aus schärfer.
    ///
    /// Diese beiden sind **älter** als die Klärung des Widerspruchs und stehen
    /// hier nur, weil die Zusicherung von „Precision ≥ 0,9“ auf „kein
    /// *anderer* Fehlalarm“ verschärft wurde: unter der alten Schwelle gingen
    /// sie in 0,987 unter, ohne je benannt zu werden. Beide sind
    /// Aussagesätze mit eingebettetem Fragewort, die das Modell für eine Frage
    /// hält – „was du gesucht hast“, „was wir dazu haben“.
    static let offeneFehlalarmeAbstimmsatz: Set<String> = [
        "Das ist genau das, was du gesucht hast.",
        "Ich schicke dir gleich, was wir dazu haben."
    ]

    /// Die sieben neuen Einträge hier sind der eigentliche Befund: der
    /// Haltedatensatz enthielt Konjunktiv-Wünsche und Ausrufe mit Fragewort
    /// schon vorher, und der Prompt besteht **alle** davon. Neu formulierte
    /// Fälle derselben beiden Familien fallen durch. Der Prompt hat also die
    /// *Wortlaute* gelernt, nicht die Muster – der Haltedatensatz war nach der
    /// letzten Überarbeitung selbst zu einem Abstimmsatz geworden, und genau
    /// das sollten die neuen Beispiele sichtbar machen. Die Behebung gehört in
    /// `Prompts.swift`, nicht hierher: ein Datensatz, den man an den Prompt
    /// anpasst, misst den Prompt nicht mehr.
    static let offeneFehlalarmeHaltedatensatz: Set<String> = [
        // Bare Fragewort-Anfänge: der Prompt hält sie für Fragen, obwohl
        // beide Datensätze sie jetzt als Bruchstück führen. Siehe
        // `HeuristicBenchmarkTests.bekannteFragmenteAufPruefstufe`.
        "Wie viele",
        "Could we maybe",
        // Wünsche im Konjunktiv – neu formuliert, gleiche Bauart wie die
        // bestandenen „Wäre schön, wenn wir das bis Freitag hätten.“
        "Wäre praktisch, wenn der Export die Summen gleich mitliefert.",
        "Would be handy if the export carried the totals as well.",
        // Ausrufe mit Fragewort – neu formuliert, gleiche Bauart wie die
        // bestandenen „Was für ein Chaos war das gestern.“
        "Wie oft wir das jetzt schon erklärt haben.",
        "Was wir da an Zeit verbrannt haben.",
        "Wie wir da letztes Mal durchgekommen sind, ist mir bis heute ein Rätsel.",
        "How many hours that one line cost us.",
        "What a difference that index made."
    ]

    @Test("Precision, Recall und Latenz mit lokalem Modell")
    func fullPath() async throws {
        try await measure(
            examples: QuestionDataset.load(),
            name: "Abstimmsatz",
            reportFile: "Benchmarks/frage_report.txt",
            knownFalsePositives: Self.offeneFehlalarmeAbstimmsatz
        )
    }

    /// Derselbe Pfad auf dem Haltedatensatz.
    ///
    /// Getrennt, weil nur er etwas beweist: auf dem Abstimmsatz sieht nach
    /// ein paar Runden Prompt-Arbeit immer alles gut aus – dort sind die
    /// Fehler ja bekannt. Der Haltedatensatz dreht zudem das Verhältnis um
    /// (115 Nicht-Fragen zu 45 Fragen) und bestraft damit genau das, was eine
    /// zu eifrige Erkennung anrichtet.
    @Test("Precision, Recall und Latenz auf dem Haltedatensatz")
    func fullPathHoldout() async throws {
        try await measure(
            examples: QuestionDataset.loadHoldout(),
            name: "Haltedatensatz",
            reportFile: "Benchmarks/frage_report_holdout.txt",
            knownFalsePositives: Self.offeneFehlalarmeHaltedatensatz
        )
    }

    /// Frisch geschriebene Sätze, an denen nichts abgestimmt wurde. Hier gibt
    /// es deshalb keine Zusicherung, nur den Bericht: ein Satz, dessen Fehler
    /// man wegräumt, bis der Test grün ist, misst danach nichts mehr.
    @Test("Precision und Recall auf den frischen Testsätzen", arguments: ["blind", "blind2"])
    func fullPathBlind(_ satz: String) async throws {
        try await measure(
            examples: QuestionDataset.load("frageerkennung-\(satz).json"),
            name: "Frischer Testsatz \(satz)",
            reportFile: "Benchmarks/frage_report_\(satz).txt",
            knownFalsePositives: [],
            nurBericht: true
        )
    }

    /// Sätze aus eigenen Gesprächen, von `Benchmarks/eigene_gespraeche.py`
    /// beschriftet. Datei und Bericht liegen außerhalb des Repos, weil sie
    /// wörtliche Aussagen echter Personen enthalten.
    @Test("Precision und Recall auf eigenen Gesprächen")
    func fullPathPrivate() async throws {
        guard ProcessInfo.processInfo.environment["ALFREDHELP_EIGENER_SATZ"] == "1" else { return }
        let ordner = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".alfredhelp-testdaten", isDirectory: true)
        let datei = ordner.appendingPathComponent("eigene-gespraeche.json")
        try await measure(
            examples: JSONDecoder().decode(QuestionDataset.File.self, from: Data(contentsOf: datei)).beispiele,
            name: "Eigene Gespräche",
            reportFile: ordner.appendingPathComponent("bericht.txt").path,
            knownFalsePositives: [],
            nurBericht: true
        )
    }

    private func measure(
        examples examplesProvider: @autoclosure () throws -> [QuestionDataset.Example],
        name: String,
        reportFile: String,
        knownFalsePositives: Set<String>,
        nurBericht: Bool = false
    ) async throws {
        guard ProcessInfo.processInfo.environment["ALFREDHELP_LLM_BENCH"] == "1" else {
            return   // opt-in only
        }
        let client = OllamaClient()
        // Vergleichbar machen: das zu prüfende Hilfsmodell ist einstellbar.
        let model = ProcessInfo.processInfo.environment["ALFREDHELP_FAST_MODEL"] ?? "gemma3:4b"
        guard await client.isReachable() else {
            Issue.record("Ollama nicht erreichbar")
            return
        }
        _ = try? await client.chat(
            model: model,
            messages: [.system("Antworte mit OK."), .user("Bereit?")],
            options: GenerationOptions(temperature: 0, numPredict: 4),
            think: false
        )

        let examples = try examplesProvider()
        var truePositives = 0, falsePositives = 0, falseNegatives = 0, trueNegatives = 0
        var falsePositiveTexts: [String] = []
        var newFalsePositives: [String] = []
        var falsePositiveRaw: Set<String> = []
        var falseNegativeTexts: [String] = []
        var latencies: [Double] = []          // ms bis zur Entscheidung
        // Nur die Aufrufe, die wirklich beim Modell landeten. Der Median über
        // alle Fragen hängt davon ab, wie viele die Heuristik mit 0 ms
        // abfängt, und sagt deshalb nichts über die Dauer eines Aufrufs.
        var modelLatencies: [Double] = []
        var immediateCount = 0, modelCount = 0

        for example in examples {
            let goldIsQuestion = example.label == "frage"
            var predictedQuestion = false
            var latency: Double = 0
            // Welche Stufe hat entschieden? Ohne diese Zuordnung weiß man
            // nach der Messung nicht, wo man ansetzen muss.
            var decidedBy = "aus"

            switch TextUtilities.assessQuestion(example.text) {
            case .question(let confidence)
                where confidence >= HeuristicBenchmarkTests.shortcut:
                predictedQuestion = true
                latency = 0
                decidedBy = "sofort"
                immediateCount += 1

            case .question(let confidence)
                where confidence >= HeuristicBenchmarkTests.gate:
                modelCount += 1
                decidedBy = "modell"
                let start = Clock.now()
                let decided = DecisionBox()
                let verdict = await QuestionClassifier.classify(
                    client: client,
                    model: model,
                    context: "Gegenüber: \(example.kontext)",
                    utterance: example.text,
                    onEarlyDecision: { isQuestion in
                        decided.record(isQuestion: isQuestion, at: Clock.now())
                    }
                )
                if let early = decided.snapshot() {
                    predictedQuestion = early.isQuestion
                    latency = (early.at - start) * 1000
                } else if case .question = verdict {
                    predictedQuestion = true
                    latency = (Clock.now() - start) * 1000
                } else {
                    predictedQuestion = false
                    latency = (Clock.now() - start) * 1000
                }

            default:
                predictedQuestion = false
                latency = 0
            }

            if decidedBy == "modell" { modelLatencies.append(latency) }
            if goldIsQuestion && predictedQuestion { truePositives += 1; latencies.append(latency) }
            if !goldIsQuestion && predictedQuestion {
                falsePositives += 1
                let bekannt = knownFalsePositives.contains(example.text)
                falsePositiveRaw.insert(example.text)
                if !bekannt { newFalsePositives.append(example.text) }
                falsePositiveTexts.append(
                    "[\(decidedBy)]\(bekannt ? " [offener Prompt-Defekt]" : "") \(example.text)"
                )
            }
            if goldIsQuestion && !predictedQuestion {
                falseNegatives += 1
                falseNegativeTexts.append("[\(decidedBy)] \(example.text)")
            }
            if !goldIsQuestion && !predictedQuestion { trueNegatives += 1 }
        }

        let precision = Double(truePositives) / Double(max(1, truePositives + falsePositives))
        let recall = Double(truePositives) / Double(max(1, truePositives + falseNegatives))
        // Dieselbe Zahl ohne die namentlich geführten Prompt-Defekte. Sie ist
        // kein Schönrechnen: die eigentliche Zusicherung ist `newFalsePositives
        // .isEmpty` – „kein *anderer* Fehlalarm als die bekannten“ – und die
        // ist strenger als jede Schwelle. Diese Zahl sagt nur, wie viel Luft
        // daneben noch ist.
        let precisionOhneBekannte = Double(truePositives)
            / Double(max(1, truePositives + newFalsePositives.count))
        // Einträge der Duldungsliste, die in diesem Lauf gar nicht mehr
        // auffielen. Kein Fehler – das Modell ist nicht bitgleich – aber ein
        // Hinweis darauf, dass die Liste gekürzt werden kann.
        let ungenutzteEintraege = knownFalsePositives.subtracting(falsePositiveRaw)
        let sorted = latencies.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let p90 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))]

        let modelSorted = modelLatencies.sorted()
        let modelMedian = modelSorted.isEmpty ? 0 : modelSorted[modelSorted.count / 2]

        var report = """
        Frageerkennung – voller Pfad (Heuristik + \(model)) – \(name)
        Beispiele        : \(examples.count)
        Sofort-Stufe     : \(immediateCount) (0 ms)
        Modell-Stufe     : \(modelCount)
        ─────────────────────────────────────
        Precision        : \(String(format: "%.3f", precision))
        Recall           : \(String(format: "%.3f", recall))
        False Positives  : \(falsePositives) (davon offene Prompt-Defekte: \(falsePositives - newFalsePositives.count))
        Precision o. d.  : \(String(format: "%.3f", precisionOhneBekannte))
        False Negatives  : \(falseNegatives)
        Latenz Median    : \(String(format: "%.0f", median)) ms
        Latenz p90       : \(String(format: "%.0f", p90)) ms
        Je Modellaufruf  : \(String(format: "%.0f", modelMedian)) ms (Median)
        """
        if !falsePositiveTexts.isEmpty {
            report += "\n\nFP:\n" + falsePositiveTexts.map { "  · \($0)" }.joined(separator: "\n")
        }
        if !falseNegativeTexts.isEmpty {
            report += "\n\nFN:\n" + falseNegativeTexts.map { "  · \($0)" }.joined(separator: "\n")
        }
        print(report)

        let reportURL = reportFile.hasPrefix("/") ? URL(fileURLWithPath: reportFile) : URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(reportFile)
        try? report.write(to: reportURL, atomically: true, encoding: .utf8)

        if !ungenutzteEintraege.isEmpty {
            print("Duldungsliste kürzbar – fiel nicht mehr auf: \(ungenutzteEintraege.sorted())")
        }
        if nurBericht { return }
        #expect(newFalsePositives.isEmpty,
                Comment(rawValue: "Neuer Fehlalarm im vollen Pfad (\(name)): "
                        + "\(newFalsePositives.sorted())"))
        #expect(precisionOhneBekannte >= 0.9)
        #expect(recall >= 0.9)
    }
}

/// Thread-safe capture of the early-decision moment.
private final class DecisionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (isQuestion: Bool, at: Double)?

    func record(isQuestion: Bool, at: Double) {
        lock.withLock { if value == nil { value = (isQuestion, at) } }
    }

    func snapshot() -> (isQuestion: Bool, at: Double)? {
        lock.withLock { value }
    }
}

@Suite("Frageerkennung – Pipeline-Schutz")
struct QuestionPipelineGuardTests {

    @Test("Wiederholte Frage wird als Duplikat erkannt")
    func duplicateDetection() {
        let first = AssistantPipeline.questionFingerprint(
            "Wie lange dauert eine vollständige Neuindizierung auf dem Produktivsystem?"
        )
        let repeated = AssistantPipeline.questionFingerprint(
            "Wie lange dauert eine vollständige Neuindizierung auf dem Produktivsystem"
        )
        let related = AssistantPipeline.questionFingerprint(
            "Und wie lange dauert danach der inkrementelle Lauf im Testsystem?"
        )
        #expect(AssistantPipeline.questionsSimilar(first, repeated))
        #expect(!AssistantPipeline.questionsSimilar(first, related))
    }

    @Test("Recognizer-Doppelung gilt als Duplikat, neue Kurzfrage nicht")
    func nearDuplicates() {
        let a = AssistantPipeline.questionFingerprint("What happens if all three retries fail?")
        let b = AssistantPipeline.questionFingerprint("What happens if all three retries fail")
        let c = AssistantPipeline.questionFingerprint("And what happens after a success?")
        #expect(AssistantPipeline.questionsSimilar(a, b))
        #expect(!AssistantPipeline.questionsSimilar(a, c))
    }

    @Test("Assembler hält erkennbar halbe Sätze länger zurück")
    func assemblerHoldsFragments() {
        var options = UtteranceAssembler.Options()
        options.silenceFlushSeconds = 1.0
        options.continuationFlushSeconds = 2.5
        let assembler = UtteranceAssembler(source: .system)

        _ = assembler
        let holdAssembler = UtteranceAssembler(source: .system, options: options)
        let event = TranscriptEvent(
            source: .system, text: "Wenn wir das so machen und dann", isFinal: true,
            startSeconds: 0, endSeconds: 1, confidence: nil, capturedAt: 100
        )
        _ = holdAssembler.append(event)
        // Nach 1,4 s noch nichts – das Fragment endet mitten im Gedanken.
        #expect(holdAssembler.flushIfIdle(now: 101.4) == nil)
        // Nach 2,6 s kommt es heraus.
        #expect(holdAssembler.flushIfIdle(now: 102.6) != nil)

        // Ein sauber endendes Fragment fließt weiterhin nach der kurzen Frist.
        let cleanAssembler = UtteranceAssembler(source: .system, options: options)
        let cleanEvent = TranscriptEvent(
            source: .system, text: "Das klingt nach einem guten Plan", isFinal: true,
            startSeconds: 0, endSeconds: 1, confidence: nil, capturedAt: 100
        )
        _ = cleanAssembler.append(cleanEvent)
        #expect(cleanAssembler.flushIfIdle(now: 101.2) != nil)
    }

    @Test("Selbstbeantwortete Frage im selben Redefluss löst nichts aus")
    func selfAnsweredRhetoric() {
        #expect(TextUtilities.assessQuestion(
            "Warum erzähle ich das? Weil uns genau das letztes Jahr passiert ist."
        ) == .notQuestion)
        #expect(TextUtilities.assessQuestion(
            "Why does this matter? Because every minute of downtime costs money."
        ) == .notQuestion)
        // Ohne Selbstantwort bleibt es eine Frage.
        if case .question = TextUtilities.assessQuestion("Warum ist das so?") {} else {
            Issue.record("Echte Frage verworfen")
        }
    }

    @Test("Mehrere Fragen hintereinander bleiben eine Frage")
    func multiQuestion() {
        if case .question(let confidence) = TextUtilities.assessQuestion(
            "Wie teuer ist das? Und wie lange dauert die Einführung?"
        ) {
            #expect(confidence >= 0.9)
        } else {
            Issue.record("Mehrfachfrage nicht erkannt")
        }
    }
}
