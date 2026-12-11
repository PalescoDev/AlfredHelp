import Foundation

/// Erzeugt `Transskript.md` – die lesbare Gesamtübersicht aller Protokolle.
///
/// Die Datei wird nach jedem Speichern **vollständig neu erzeugt**, nicht
/// angehängt. Das ist bewusst so: Anhängen müsste sich merken, was schon drin
/// steht, und liefe bei einem abgebrochenen Schreibvorgang, einem nachträglich
/// hinzugefügten oder gelöschten Protokoll sofort aus dem Tritt – doppelte
/// Abschnitte, falsche Reihenfolge, keine Möglichkeit zur Korrektur. Eine reine
/// Darstellung kann das nicht: sie repariert sich bei jedem Durchlauf selbst.
/// Die Protokolle sind winzig (das größte knapp 36 KB), die Kosten also
/// belanglos.
public enum TranscriptMarkdown {

    /// Der Dateiname. Liegt im Protokollordner neben den JSON-Dateien.
    static let fileName = "Transskript.md"

    /// Deutsch für alles, was ein Mensch liest. `de_DE` ohne Kalenderangabe
    /// bedeutet gregorianisch – ein Nutzer mit japanischem oder buddhistischem
    /// Systemkalender bekommt hier also nicht plötzlich ein anderes Jahr.
    private static let germanLocale = Locale(identifier: "de_DE")

    // MARK: - Erzeugen

    /// Schreibt die Übersicht neu und gibt die geschriebene Datei zurück.
    ///
    /// Wirft nicht: Schlägt etwas fehl, bleibt es bei einem Protokolleintrag.
    /// Die JSON-Dateien sind die Quelle, dieses Markdown nur ihre Darstellung –
    /// ein Fehler hier darf das Sichern eines Gesprächs nie gefährden.
    @discardableResult
    static func rebuild(in directory: URL, now: Date = Date()) -> URL? {
        let records = loadRecords(in: directory)
        let text = render(records, generatedAt: now)
        let url = directory.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            // Atomar wie `SessionArchive.save`: wer die Datei gerade offen hat,
            // sieht entweder den alten oder den neuen Stand, nie ein Fragment.
            try Data(text.utf8).write(to: url, options: .atomic)
            Log.pipeline.info(
                "Transskript.md erzeugt (\(records.count, privacy: .public) Gespräche)"
            )
            return url
        } catch {
            Log.pipeline.error(
                "Transskript.md fehlgeschlagen: \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    /// Liest alle Protokolle des Ordners, das neueste zuerst.
    ///
    /// Eine kaputte oder fremde JSON-Datei wird übersprungen und protokolliert –
    /// sie darf die ganze Übersicht nicht verhindern.
    private static func loadRecords(in directory: URL) -> [SessionArchive.Record] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        let decoder = SessionArchive.makeDecoder()
        var records: [(record: SessionArchive.Record, name: String)] = []

        for file in files {
            // Nur JSON – und ausdrücklich nicht die eigene Ausgabe: `Transskript.md`
            // ist eine Darstellung, kein Protokoll, und darf hier nie hereinlaufen.
            guard file.pathExtension.lowercased() == "json",
                  file.lastPathComponent != fileName else { continue }
            do {
                let data = try Data(contentsOf: file)
                let record = try decoder.decode(SessionArchive.Record.self, from: data)
                records.append((record, file.lastPathComponent))
            } catch {
                Log.pipeline.error(
                    """
                    Protokoll übersprungen: \
                    \(file.lastPathComponent, privacy: .public) – \
                    \(String(describing: error), privacy: .public)
                    """
                )
            }
        }

        // Das neueste zuerst: wer die Datei öffnet, will sehen, was zuletzt war.
        // Der Dateiname entscheidet bei gleichem Beginn, damit die Reihenfolge
        // bei zwei Gesprächen derselben Minute reproduzierbar bleibt.
        return records.sorted { lhs, rhs in
            if lhs.record.startedAt != rhs.record.startedAt {
                return lhs.record.startedAt > rhs.record.startedAt
            }
            return lhs.name > rhs.name
        }.map(\.record)
    }

    // MARK: - Darstellung

    static func render(_ records: [SessionArchive.Record], generatedAt: Date) -> String {
        var lines: [String] = [
            "# Transskript",
            "",
            "_Alles, was \(Branding.appName) mitgeschrieben hat – das neueste Gespräch zuerst._",
            "",
            "Zuletzt ergänzt: \(longDateTime(generatedAt))  ",
            "\(countText(records.count))",
            ""
        ]

        // Einmal, im Kopf, und nur wenn es zutrifft: der Nutzer soll nie im
        // Zweifel sein, was von ihm und was von der Maschine ist. Die Sätze
        // stehen so da, wie sie gesprochen wurden; eingeteilt hat sie ein
        // Modell, das auf diesem Mac läuft.
        let groupingModels = Set(
            records.compactMap { usableOutline(for: $0)?.model }
        ).sorted()
        if !groupingModels.isEmpty {
            lines.append(
                """
                > **Zur Einteilung in Themen:** Die Überschriften der Abschnitte \
                stammen vom lokalen Modell \(groupingModels.joined(separator: " bzw. ")). \
                Die Äußerungen selbst sind unverändert – das Modell hat sie nur \
                zugeordnet, nicht umformuliert und nichts hinzugefügt. Gespräche \
                ohne Abschnitte stehen in der Reihenfolge, in der sie gesprochen wurden.
                """
            )
            lines.append("")
        }

        guard !records.isEmpty else {
            lines.append("---")
            lines.append("")
            lines.append("Noch kein Gespräch aufgenommen.")
            lines.append("")
            return lines.joined(separator: "\n")
        }

        for record in records {
            lines.append("---")
            lines.append("")
            lines.append(contentsOf: section(for: record))
        }
        lines.append("---")
        lines.append("")
        lines.append("_Erstellt mit \(Branding.signature) – vollständig lokal._")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Die Gliederung, aber nur wenn sie noch zu den Äußerungen passt.
    ///
    /// Geprüft wird auch hier, nicht nur beim Erzeugen: die JSON-Datei kann von
    /// Hand geändert worden sein, und eine Gliederung, deren Nummern nicht mehr
    /// stimmen, würde Äußerungen verschlucken oder doppelt zeigen. Im Zweifel
    /// chronologisch.
    static func usableOutline(for record: SessionArchive.Record) -> TranscriptOutline? {
        guard let outline = record.outline,
              outline.matches(entryCount: record.entries.count) else { return nil }
        return outline
    }

    private static func section(for record: SessionArchive.Record) -> [String] {
        var lines = ["## \(heading(for: record))", ""]
        lines.append(factLine(for: record))
        lines.append("")

        // Diese drei Blöcke sind bei den meisten Protokollen leer. Leere
        // Überschriften sind genau die Unordnung, die hier nicht hineingehört –
        // deshalb erscheint ein Block nur, wenn er etwas enthält.
        let summary = record.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            lines.append("### Zusammenfassung")
            lines.append("")
            lines.append(escaped(summary))
            lines.append("")
        }
        lines.append(contentsOf: bulletBlock("Kernpunkte", record.keyPoints))
        lines.append(contentsOf: bulletBlock("Offene Punkte", record.openPoints))

        if record.entries.isEmpty {
            lines.append("_Keine Äußerungen aufgezeichnet._")
            lines.append("")
            return lines
        }

        guard let outline = usableOutline(for: record) else {
            lines.append("### Gespräch")
            lines.append("")
            lines.append(contentsOf: utteranceLines(record.entries))
            return lines
        }

        for (index, part) in outline.sections.enumerated() {
            // Die Überschrift ist Modelltext und wird wie gesprochener Text
            // maskiert – ein „#“ darin darf die Gliederung nicht zerlegen.
            lines.append("### \(index + 1). \(escaped(part.title))")
            lines.append("")
            // Über die Nummern aus den echten Äußerungen – das ist der Punkt
            // der ganzen Konstruktion. Das Modell hat Zahlen geliefert, keinen
            // Text, und was hier steht, stand schon im Protokoll.
            lines.append(contentsOf: utteranceLines(
                part.entries.map { record.entries[$0 - 1] }
            ))
        }
        return lines
    }

    private static func utteranceLines(_ entries: [SessionArchive.Entry]) -> [String] {
        var lines: [String] = []
        for entry in entries {
            lines.append(
                "**\(shortTime(entry.time)) · \(escaped(entry.speaker))**  "
            )
            let german = (entry.german ?? entry.original)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let original = entry.original.trimmingCharacters(in: .whitespacesAndNewlines)
            if !german.isEmpty {
                lines.append(escaped(german))
            }
            // Der Originalwortlaut nur, wenn er sich unterscheidet – sonst stünde
            // dieselbe Zeile zweimal da.
            if !original.isEmpty, original != german {
                lines.append("<sub>\(escaped(original))</sub>")
            }
            lines.append("")
        }
        return lines
    }

    private static func bulletBlock(_ title: String, _ items: [String]) -> [String] {
        let kept = items
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !kept.isEmpty else { return [] }
        var lines = ["### \(title)", ""]
        lines.append(contentsOf: kept.map { "- \(escaped($0))" })
        lines.append("")
        return lines
    }

    /// „8. August 2026, 16:14 bis 16:53 Uhr“ – und über Mitternacht hinweg mit
    /// beiden Daten, weil „23:50 bis 00:20“ sonst in die Irre führt.
    ///
    /// Öffentlich, weil die Rückfrage nach einer Rettungskopie dasselbe Gespräch
    /// benennen muss wie die Übersicht – zwei Schreibweisen für denselben
    /// Zeitraum wären für den Leser zwei verschiedene Gespräche.
    public static func heading(for record: SessionArchive.Record) -> String {
        let start = longDate(record.startedAt)
        let end = longDate(record.endedAt)
        if start == end {
            return "\(start), \(shortTime(record.startedAt)) bis \(shortTime(record.endedAt)) Uhr"
        }
        return """
        \(start), \(shortTime(record.startedAt)) bis \
        \(end), \(shortTime(record.endedAt)) Uhr
        """
    }

    /// Eine Zeile, drei Angaben – und ausdrücklich nicht mehr. Das Wasserzeichen
    /// steht am Dateiende: in der Faktenzeile trägt es selbst ein „·“ und ließe
    /// nicht mehr erkennen, wo die Angaben zum Gespräch enden.
    private static func factLine(for record: SessionArchive.Record) -> String {
        [
            "Dauer \(duration(from: record.startedAt, to: record.endedAt))",
            utteranceCountText(record.entries.count),
            "Ausgangssprache \(languageName(record.sourceLanguage))"
        ].joined(separator: " · ")
    }

    // MARK: - Maskierung

    /// Macht gesprochenen Text für Markdown harmlos.
    ///
    /// Erkennungstext ist Prosa, aber ein einzelnes `*` oder ein `#` am
    /// Zeilenanfang würde die ganze Darstellung verbiegen – eine Überschrift,
    /// wo jemand nur gesprochen hat. Maskiert wird mit Rückstrich genau dort,
    /// wo Markdown wirklich wirkt:
    ///
    /// * überall die Zeichen, die mitten in einer Zeile etwas auslösen
    ///   (`` ` ``, `*`, `_`, `[`, `]`, `<`, `>` und der Rückstrich selbst),
    /// * am Zeilenanfang zusätzlich die Blockzeichen (`#`, `-`, `+`, `|`, `=`
    ///   sowie „1.“ und „1)“).
    ///
    /// Nicht pauschal alles: Markdown stellt `\#` als `#` dar, der Leser sieht
    /// also in jedem Fall den gesprochenen Wortlaut – aber wer die Datei im
    /// Texteditor liest, soll nicht über Rückstriche in jedem zweiten Wort
    /// stolpern. Ein Bindestrich in „Corona-Virus“ bleibt deshalb ein
    /// Bindestrich; nur der am Zeilenanfang wird maskiert. Zeilenumbrüche
    /// innerhalb einer Äußerung werden zu Leerzeichen – so kann keine
    /// Folgezeile einen eigenen Block beginnen.
    static func escaped(_ text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var result = ""
        result.reserveCapacity(collapsed.count + 8)
        for character in collapsed {
            if inlineActive.contains(character) { result.append("\\") }
            result.append(character)
        }
        return escapingBlockStart(result)
    }

    private static let inlineActive: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">"]
    private static let blockStart: Set<Character> = ["#", "-", "+", "|", "="]

    private static func escapingBlockStart(_ line: String) -> String {
        guard let first = line.first else { return line }
        if blockStart.contains(first) { return "\\" + line }
        if first.isNumber {
            // „1.“ und „1)“ am Zeilenanfang beginnen eine nummerierte Liste.
            let digits = line.prefix { $0.isNumber }
            let rest = line.dropFirst(digits.count)
            if let marker = rest.first, marker == "." || marker == ")" {
                return String(digits) + "\\" + String(rest)
            }
        }
        return line
    }

    // MARK: - Deutsche Zahlen und Zeiten

    private static func countText(_ count: Int) -> String {
        count == 1 ? "1 Gespräch" : "\(count) Gespräche"
    }

    private static func utteranceCountText(_ count: Int) -> String {
        count == 1 ? "1 Äußerung" : "\(count) Äußerungen"
    }

    private static func duration(from start: Date, to end: Date) -> String {
        // Reine Arithmetik, kein Kalender – hier kann keine Zeitzone und keine
        // Kalendereinstellung hineinwirken.
        let seconds = max(0, Int(end.timeIntervalSince(start).rounded()))
        let minutes = seconds / 60
        if minutes < 1 { return "unter einer Minute" }
        if minutes < 60 { return minuteText(minutes) }
        let hours = minutes / 60
        let rest = minutes % 60
        let hourText = hours == 1 ? "1 Stunde" : "\(hours) Stunden"
        return rest == 0 ? hourText : "\(hourText) \(minuteText(rest))"
    }

    private static func minuteText(_ minutes: Int) -> String {
        minutes == 1 ? "1 Minute" : "\(minutes) Minuten"
    }

    private static func languageName(_ identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "unbekannt" }
        let normalized = trimmed.replacingOccurrences(of: "-", with: "_")
        return germanLocale.localizedString(forIdentifier: normalized)
            ?? germanLocale.localizedString(forLanguageCode: normalized)
            ?? trimmed
    }

    private static func longDate(_ date: Date) -> String {
        formatter(pattern: "d. MMMM yyyy").string(from: date)
    }

    private static func longDateTime(_ date: Date) -> String {
        "\(longDate(date)), \(shortTime(date)) Uhr"
    }

    private static func shortTime(_ date: Date) -> String {
        formatter(pattern: "HH:mm").string(from: date)
    }

    private static func formatter(pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = germanLocale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = pattern
        return formatter
    }
}
