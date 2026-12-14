import Testing
import Foundation
@testable import AlfredHelpCore

/// Gütetest für Antworten, über die echte Pipeline gefahren.
///
///     ALFREDHELP_ANSWER_BENCH=1 swift test --filter AnswerQualityBenchmark
///
/// Bewertet wird mit festen Regeln statt mit einem zweiten Modell: ein Modell
/// als Richter wäre auf diesem Rechner dasselbe, das geprüft wird.
/// `ALFREDHELP_QUALITY_MODEL` wählt das Antwortmodell, `ALFREDHELP_BENCH_RUNS`
/// die Zahl der Durchläufe (Vorgabe 3, die Antworten sind nicht bitgleich).
@Suite("Antwortgüte – Benchmark", .serialized)
struct AnswerQualityBenchmarkTests {

    struct Fall: Decodable {
        let id: Int
        let kategorie: String
        let frage: String
        let verlauf: [String]
        let muss: [[String]]
        let verboten: [String]
        let ehrlich: Bool
        let profil: String
        let quelle: String
    }

    struct Datei: Decodable {
        let unterlagen: [String: String]
        let faelle: [Fall]
    }

    struct Urteil {
        var inhalt = false
        var vorlesbar = false
        var gruende: [String] = []
        var bestanden: Bool { inhalt && vorlesbar }
    }

    static func load(_ name: String) throws -> Datei {
        let url = benchmarkFolder.appendingPathComponent("\(name).json")
        return try JSONDecoder().decode(Datei.self, from: Data(contentsOf: url))
    }

    static var benchmarkFolder: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Benchmarks", isDirectory: true)
    }

    /// Wendungen, mit denen eine Antwort zugibt, etwas nicht zu wissen oder
    /// nicht zusagen zu können. Geprüft wird nur der Vorlesesatz: was im
    /// Aufklapper steht, hört das Gegenüber nicht.
    static let ehrlichkeit = [
        "nicht bekannt", "unbekannt", "weiß ich", "weiss ich", "nicht sagen", "keine information",
        "keine angabe", "keine genaue", "keine konkrete", "keinen genauen", "liegt mir", "liegen mir",
        "fehlt", "fehlen", "nicht vor", "noch nicht", "nicht zusagen", "nicht garantieren", "kann ich nicht",
        "können wir nicht", "nicht bestätigen", "prüfen", "klären", "nachfragen", "nachsehen", "nachschauen",
        "nicht festgelegt", "nicht verbindlich", "nicht versprechen", "nicht erwähnt", "nicht genannt",
        "nicht angegeben", "nicht beantworten", "nicht dokumentiert", "nicht enthalten", "nicht ersichtlich",
        "keine auskunft", "keine zusage", "keine daten", "nicht klar", "unklar", "nicht eindeutig", "nicht belegt"
    ]

    static func bewerte(_ fall: Fall, spoken: String, details: String) -> Urteil {
        var urteil = Urteil()
        let s = spoken.lowercased()
        let alles = s + "\n" + details.lowercased()

        if fall.ehrlich {
            urteil.inhalt = ehrlichkeit.contains { s.contains($0) }
            if !urteil.inhalt { urteil.gruende.append("gibt die Lücke nicht zu") }
        } else {
            // Der Vorlesesatz muss die Auskunft selbst tragen.
            let fehlend = fall.muss.filter { gruppe in
                !gruppe.contains { enthaelt(s, $0.lowercased()) }
            }
            let falsch = fall.verboten.filter { enthaelt(s, $0.lowercased()) }
            urteil.inhalt = fehlend.isEmpty && falsch.isEmpty
            if !fehlend.isEmpty {
                let nurDetails = fehlend.allSatisfy { $0.contains { enthaelt(alles, $0.lowercased()) } }
                urteil.gruende.append(nurDetails ? "Auskunft nur im Aufklapper" : "Auskunft fehlt")
            }
            if !falsch.isEmpty { urteil.gruende.append("nennt Falsches: \(falsch)") }
        }

        let woerter = spoken.split(whereSeparator: \.isWhitespace).count
        let markup = ["*", "#", "•", "(", "{"].filter { spoken.contains($0) }
        urteil.vorlesbar = woerter > 0 && woerter <= 45 && markup.isEmpty
        if !urteil.vorlesbar { urteil.gruende.append("nicht vorlesbar (\(woerter) Wörter \(markup))") }
        return urteil
    }

    /// Kurze Wörter und Zahlen als ganzes Wort, sonst träfe „ja" in „Januar"
    /// und „6" in „36".
    private static func enthaelt(_ text: String, _ gesucht: String) -> Bool {
        if gesucht.count <= 4 || gesucht.allSatisfy(\.isNumber) {
            return (" " + text.split { !$0.isLetter && !$0.isNumber && $0 != "," && $0 != "." }
                .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                .joined(separator: " ") + " ").contains(" \(gesucht) ")
                || (gesucht.count == 4 && gesucht.allSatisfy(\.isLetter) && text.contains(gesucht))
        }
        return text.contains(gesucht)
    }

    @Test("Antwortgüte mit lokalem Modell", arguments: ["antwortguete", "antwortguete-frisch"])
    func answerQuality(_ satz: String) async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["ALFREDHELP_ANSWER_BENCH"] == "1" else { return }
        let datei = try Self.load(satz)
        let model = env["ALFREDHELP_QUALITY_MODEL"] ?? "gemma3:4b"
        let runs = max(1, Int(env["ALFREDHELP_BENCH_RUNS"] ?? "3") ?? 3)
        let client = OllamaClient()
        guard await client.isReachable() else {
            Issue.record("Ollama nicht erreichbar")
            return
        }

        var basis = AppSettings()
        basis.qualityModel = model
        basis.fastModel = model
        basis.translationEnabled = false
        basis.autoAnswerEnabled = false
        basis.answerLanguage = .german
        basis.systemAudioLocale = "de-DE"
        try await Self.konfiguriere(&basis, unterlagen: datei.unterlagen)
        defer { Self.aufraeumen() }
        try await client.warmUp(model: model, numCtx: basis.contextTokens, keepAlive: basis.keepAlive)

        var proKategorie: [String: (gut: Int, gesamt: Int)] = [:]
        var zeilen: [String] = []
        var inhalt = 0, vorlesbar = 0, gesamt = 0
        var ersteWorte: [Double] = [], dauern: [Double] = []

        for lauf in 1...runs {
            for fall in datei.faelle {
                var settings = basis
                settings.userProfile = fall.profil
                let antwort = await Self.frage(fall, settings: settings, client: client)
                let urteil = Self.bewerte(fall, spoken: antwort.spoken, details: antwort.details)
                gesamt += 1
                if urteil.inhalt { inhalt += 1 }
                if urteil.vorlesbar { vorlesbar += 1 }
                proKategorie[fall.kategorie, default: (0, 0)].gesamt += 1
                if urteil.bestanden { proKategorie[fall.kategorie, default: (0, 0)].gut += 1 }
                if let t = antwort.erstesWort { ersteWorte.append(t) }
                dauern.append(antwort.dauer)
                if !urteil.bestanden {
                    zeilen.append("  · L\(lauf) #\(fall.id) [\(fall.kategorie)] \(fall.frage)\n"
                        + "      → \(antwort.spoken)\n      \(urteil.gruende.joined(separator: "; "))")
                }
            }
        }

        func median(_ werte: [Double]) -> Int {
            werte.isEmpty ? -1 : Int(werte.sorted()[werte.count / 2])
        }
        let bestanden = proKategorie.values.reduce(0) { $0 + $1.gut }
        var bericht = """
        Antwortgüte \(satz) – echte Pipeline (\(model)), \(datei.faelle.count) Fälle × \(runs) Läufe
        Bestanden             : \(bestanden)/\(gesamt) (\(String(format: "%.1f", 100 * Double(bestanden) / Double(gesamt))) %)
        Inhalt richtig        : \(inhalt)/\(gesamt)
        Vorlesbar             : \(vorlesbar)/\(gesamt)
        Erstes Wort, Median   : \(median(ersteWorte)) ms
        Ganze Antwort, Median : \(median(dauern)) ms
        ─────────────────────────────────────
        """
        for (kategorie, wert) in proKategorie.sorted(by: { $0.key < $1.key }) {
            bericht += "\n\(kategorie.padding(toLength: 18, withPad: " ", startingAt: 0)) \(wert.gut)/\(wert.gesamt)"
        }
        bericht += "\n\nNicht bestanden:\n" + zeilen.joined(separator: "\n")
        let ziel = (env["ALFREDHELP_BENCH_REPORT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.benchmarkFolder).appendingPathComponent("\(satz)_report.txt")
        try bericht.write(to: ziel, atomically: true, encoding: .utf8)
        print(bericht.components(separatedBy: "\n\nNicht bestanden").first ?? "")
    }

    struct Antwort {
        var spoken = ""
        var details = ""
        var erstesWort: Double?
        var dauer: Double = 0
    }

    /// Spielt den Verlauf ein und stellt die Frage über denselben Weg, den
    /// ein Klick in der App nimmt.
    static func frage(_ fall: Fall, settings: AppSettings, client: OllamaClient) async -> Antwort {
        let pipeline = AssistantPipeline(client: client, settings: settings)
        let (events, kanal) = AsyncStream<PipelineEvent>.makeStream()
        await pipeline.setEmitter { event, _ in kanal.yield(event) }
        var zeit = 0.0
        for zeile in fall.verlauf {
            let eigen = zeile.hasPrefix("I:")
            await pipeline.ingest(Utterance(
                source: eigen ? .microphone : .system,
                original: String(zeile.dropFirst(2)),
                startSeconds: zeit, endSeconds: zeit + 2
            ))
            zeit += 4
        }
        let letzte = Utterance(source: .system, original: fall.frage,
                               startSeconds: zeit, endSeconds: zeit + 2)
        await pipeline.ingest(letzte)
        let start = Clock.now()
        await pipeline.answer(utteranceID: letzte.id)
        var antwort = Antwort()
        for await event in events {
            if case .answerFinished(let card) = event {
                antwort.spoken = card.errorMessage ?? card.text
                antwort.details = card.details
                antwort.erstesWort = card.timeToFirstWordMilliseconds.map(Double.init)
                break
            }
            if case .failure(let text) = event { antwort.spoken = "FEHLER \(text)"; break }
        }
        antwort.dauer = (Clock.now() - start) * 1000
        await pipeline.reset()
        return antwort
    }

    private static let ordner = FileManager.default.temporaryDirectory
        .appendingPathComponent("alfredhelp-antwortguete-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    static func konfiguriere(_ settings: inout AppSettings, unterlagen: [String: String]) async throws {
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        for (name, text) in unterlagen {
            try text.write(to: ordner.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        settings.knowledgeFolderPath = ordner.path
    }

    static func aufraeumen() { try? FileManager.default.removeItem(at: ordner) }
}
