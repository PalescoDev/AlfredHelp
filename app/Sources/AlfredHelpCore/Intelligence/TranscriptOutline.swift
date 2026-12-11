import Foundation

/// Eine Themengliederung für ein mitgeschriebenes Gespräch.
///
/// **Was das Modell darf und was nicht.** Das Modell bekommt die Äußerungen
/// durchnummeriert und gibt nur Abschnitte zurück: je eine Überschrift und die
/// Nummern der Äußerungen, die dazugehören. Es gibt **keinen Gesprächstext**
/// zurück. Gerendert wird danach aus den echten Äußerungen, über die Nummern.
/// Damit ist Erfinden nicht etwa unwahrscheinlich, sondern strukturell
/// unmöglich – ein Modell, das ein Protokoll „schön macht“, hat hier keinen
/// Kanal dafür. Frei geschrieben ist allein die Überschrift, und genau das sagt
/// die Datei im Kopf.
public struct TranscriptOutline: Codable, Sendable, Equatable {

    public struct Section: Codable, Sendable, Equatable {
        /// Die Überschrift – das Einzige, was das Modell selbst formuliert.
        public let title: String
        /// Nummern der Äußerungen, 1-basiert, aufsteigend.
        public let entries: [Int]

        public init(title: String, entries: [Int]) {
            self.title = title
            self.entries = entries
        }
    }

    public let sections: [Section]
    /// Welches Modell die Einteilung geschrieben hat. Steht in der Datei, damit
    /// der Nutzer nie im Zweifel ist, was von ihm und was von der Maschine ist.
    public let model: String
    public let createdAt: Date

    public init(sections: [Section], model: String, createdAt: Date = Date()) {
        self.sections = sections
        self.model = model
        self.createdAt = createdAt
    }

    /// Längste zugelassene Überschrift.
    ///
    /// Nicht Schönheit, sondern dieselbe Grenze wie oben: eine „Überschrift“
    /// von Absatzlänge wäre freier Text, den das Modell in die Datei schreibt.
    /// Eine kurze Überschrift ist die Abmachung; wer stattdessen Prosa liefert,
    /// hat sich nicht an sie gehalten, und dann gilt die Gliederung nicht.
    public static let maximumTitleCharacters = 120

    /// Wie viele Äußerungen ein Abschnitt mindestens fasst.
    ///
    /// Zwei. Ein Abschnitt mit einer einzigen Äußerung gliedert nicht, er
    /// schreibt eine Überschrift über einen Satz – und die sagt fast immer
    /// weniger als der Satz selbst.
    static let minimumEntriesPerSection = 2

    // MARK: - Prüfung

    /// Prüft eine Modellantwort hart und gibt nur eine vollständig stimmige
    /// Gliederung zurück.
    ///
    /// Verlangt wird: jede Nummer liegt in `1...entryCount`, jede kommt **genau
    /// einmal** vor, keine fehlt. Stimmt irgendetwas nicht, ist das Ergebnis
    /// `nil` – kein Nachbessern, kein Teilergebnis. Die Darstellung fällt dann
    /// auf die chronologische zurück: die Gliederung ist Kür, das Protokoll ist
    /// Pflicht.
    ///
    /// Vereinheitlicht wird nur die Reihenfolge – Nummern innerhalb eines
    /// Abschnitts aufsteigend, Abschnitte nach ihrer kleinsten Nummer. Das ist
    /// keine Korrektur am Inhalt, sondern macht aus derselben Zuordnung immer
    /// dieselbe Datei; und die Zeit läuft im Abschnitt vorwärts statt hin und
    /// her.
    public static func validated(
        sections: [Section],
        entryCount: Int,
        model: String,
        createdAt: Date = Date()
    ) -> TranscriptOutline? {
        guard entryCount > 0, !sections.isEmpty else { return nil }

        var seen = Set<Int>()
        var canonical: [Section] = []
        canonical.reserveCapacity(sections.count)

        for section in sections {
            let title = section.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= maximumTitleCharacters else { return nil }
            // Nicht nur „nicht leer": mindestens zwei. Im echten Betrieb
            // gemessen – acht Äußerungen, sechs Abschnitte, fünf davon mit
            // genau einer Äußerung, überschrieben mit „Kurze Aussagen und
            // Namen" oder „Zufällige Wortverwendung". Das ist keine
            // Gliederung, das ist eine Aufzählung mit Zwischenrufen.
            guard section.entries.count >= minimumEntriesPerSection else { return nil }
            for number in section.entries {
                // Erfunden, doppelt, außerhalb: jeder dieser Fälle verwirft die
                // ganze Gliederung.
                guard (1...entryCount).contains(number), seen.insert(number).inserted else {
                    return nil
                }
            }
            canonical.append(Section(title: title, entries: section.entries.sorted()))
        }

        // Keine darf fehlen – sonst verschwände eine Äußerung aus der Datei.
        guard seen.count == entryCount else { return nil }

        canonical.sort { ($0.entries.first ?? 0) < ($1.entries.first ?? 0) }
        return TranscriptOutline(sections: canonical, model: model, createdAt: createdAt)
    }

    /// Passt diese Gliederung noch zu diesem Gespräch?
    ///
    /// Geprüft wird auch beim Darstellen, nicht nur beim Erzeugen: die JSON-Datei
    /// ist eine Datei auf der Platte, und eine Gliederung, die nicht mehr zu den
    /// Äußerungen passt, darf keine Zeile verschlucken.
    public func matches(entryCount: Int) -> Bool {
        TranscriptOutline.validated(
            sections: sections, entryCount: entryCount, model: model
        ) != nil
    }
}
