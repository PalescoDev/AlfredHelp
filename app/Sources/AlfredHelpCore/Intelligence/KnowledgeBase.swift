import Foundation
import PDFKit

/// Eigene Unterlagen des Nutzers: Notizen, Agenda, Produktblätter.
///
/// Das Modell kann Fakten, die im Gespräch nicht gefallen sind, nur nennen,
/// wenn sie ihm jemand gibt. Hier werden die Dateien eines vom Nutzer
/// gewählten Ordners in Abschnitte zerlegt und zu jeder Frage die passenden
/// herausgesucht.
///
/// Gesucht wird über Wortstämme, nicht über ein Einbettungsmodell: das
/// bräuchte einen zweiten Modellprozess neben der Antwort. Gelesen wird nur,
/// nie geschrieben, und nichts verlässt den Rechner.
public actor KnowledgeBase {

    public struct Passage: Sendable, Equatable {
        public let file: String
        public let heading: String
        public let text: String

        var promptText: String {
            let source = heading.isEmpty ? file : "\(file) › \(heading)"
            return "[\(source)]\n\(text)"
        }
    }

    public static let supportedExtensions: Set<String> = ["md", "markdown", "txt", "pdf"]
    /// Schutz vor einem versehentlich gewählten Riesenordner.
    static let maximumFiles = 200
    static let maximumFileBytes = 5_000_000
    static let maximumPassageCharacters = 700

    private struct Entry {
        let modified: Date
        let size: Int
        let passages: [Passage]
    }

    private var cache: [String: Entry] = [:]

    public init() {}

    /// Die passenden Abschnitte als Prompttext, leer wenn nichts passt.
    /// - Parameter context: die letzten Wortmeldungen. Sie zählen schwächer
    ///   als die Frage, lösen aber „Was wiegt die?“ zu dem Gerät auf, um das
    ///   es gerade geht.
    public func relevantPassages(
        folder: URL,
        question: String,
        context: String = "",
        tokenBudget: Int = 700,
        maximumPassages: Int = 4
    ) -> String {
        Self.select(
            from: passages(in: folder),
            question: question,
            context: context,
            tokenBudget: tokenBudget,
            maximumPassages: maximumPassages
        )
        .map(\.promptText)
        .joined(separator: "\n\n")
    }

    /// Liest alle Dateien einmal, damit die erste Frage nicht darauf wartet.
    @discardableResult
    public func preload(folder: URL) -> Int { passages(in: folder).count }

    // MARK: - Lesen

    /// Die lesbaren Dateien eines Ordners, ohne versteckte und ohne Pakete.
    public static func files(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            guard supportedExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  (values.fileSize ?? 0) <= maximumFileBytes else { continue }
            files.append(url)
            if files.count >= maximumFiles { break }
        }
        return files.sorted { $0.path < $1.path }
    }

    private func passages(in folder: URL) -> [Passage] {
        var fresh: [String: Entry] = [:]
        var result: [Passage] = []
        for url in Self.files(in: folder) {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let modified = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? 0
            let entry: Entry
            if let known = cache[url.path], known.modified == modified, known.size == size {
                entry = known
            } else {
                entry = Entry(
                    modified: modified,
                    size: size,
                    passages: Self.split(Self.readText(url), file: url.lastPathComponent)
                )
            }
            fresh[url.path] = entry
            result += entry.passages
        }
        cache = fresh
        return result
    }

    private static func readText(_ url: URL) -> String {
        if url.pathExtension.lowercased() == "pdf" {
            return PDFDocument(url: url)?.string ?? ""
        }
        guard let data = try? Data(contentsOf: url) else { return "" }
        // Ältere Textdateien liegen oft nicht in UTF-8 vor.
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252) ?? ""
    }

    /// Zerlegt an Überschriften und Leerzeilen. Eine Überschrift gehört zu
    /// jedem Absatz darunter: „Gewicht: 12,5 kg“ sagt ohne „Pumpe P200“ nichts.
    static func split(_ text: String, file: String) -> [Passage] {
        var result: [Passage] = []
        var heading = ""
        var lines: [String] = []

        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            lines = []
            guard !body.isEmpty else { return }
            var rest = body[...]
            while rest.count > maximumPassageCharacters {
                let limit = rest.index(rest.startIndex, offsetBy: maximumPassageCharacters)
                let cut = rest[..<limit].lastIndex(where: { $0.isNewline })
                    ?? rest[..<limit].lastIndex(of: " ") ?? limit
                result.append(Passage(file: file, heading: heading, text: String(rest[..<cut])))
                rest = rest[cut...].drop(while: \.isWhitespace)
            }
            if !rest.isEmpty { result.append(Passage(file: file, heading: heading, text: String(rest))) }
        }

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                flush()
                heading = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            } else if trimmed.isEmpty {
                flush()
            } else {
                lines.append(trimmed)
            }
        }
        flush()
        return result
    }

    // MARK: - Auswählen

    static func select(
        from passages: [Passage],
        question: String,
        context: String,
        tokenBudget: Int,
        maximumPassages: Int
    ) -> [Passage] {
        let queryTerms = Set(ConversationMemory.relevanceTerms(in: question))
        let contextTerms = Set(ConversationMemory.relevanceTerms(in: context)).subtracting(queryTerms)
        guard !passages.isEmpty, !(queryTerms.isEmpty && contextTerms.isEmpty) else { return [] }

        let indexed = passages.map { passage in
            Set(ConversationMemory.relevanceTerms(in: "\(passage.file) \(passage.heading) \(passage.text)"))
        }
        // Seltene Wörter zählen mehr als solche, die in jedem Abschnitt stehen.
        func weight(_ term: String) -> Double {
            let hits = indexed.count { $0.contains { related(term, $0) } }
            return hits == 0 ? 0 : log(1 + Double(passages.count) / Double(hits))
        }
        let queryWeights = queryTerms.map { ($0, weight($0)) }
        let contextWeights = contextTerms.map { ($0, weight($0) * 0.4) }

        let ranked = passages.indices.compactMap { index -> (index: Int, score: Double)? in
            let score = (queryWeights + contextWeights).reduce(0.0) { sum, item in
                indexed[index].contains { related(item.0, $0) } ? sum + item.1 : sum
            }
            return score > 0 ? (index, score) : nil
        }
        .sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }

        guard let best = ranked.first?.score else { return [] }
        var tokens = 0
        var chosen: [Int] = []
        for item in ranked where item.score >= best * 0.3 {
            let cost = TextUtilities.estimatedTokens(passages[item.index].promptText)
            guard tokens + cost <= tokenBudget else { continue }
            tokens += cost
            chosen.append(item.index)
            if chosen.count == maximumPassages { break }
        }
        return chosen.map { passages[$0] }
    }

    /// Gleicher Stamm oder im zusammengesetzten Wort enthalten: „Rabatt“
    /// findet „Mengenrabatt“, „Garantie“ findet „Garantiezeit“.
    private static func related(_ query: String, _ term: String) -> Bool {
        if query == term { return true }
        guard query.count >= 5, term.count >= 5 else { return false }
        return query.prefix(5) == term.prefix(5) || term.contains(query) || query.contains(term)
    }
}
