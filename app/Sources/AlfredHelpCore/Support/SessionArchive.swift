import Foundation

/// Writes finished sessions to disk – locally, in the app's own support folder,
/// and only when the user leaves the option enabled.
public struct SessionArchive: Sendable {

    public struct Entry: Codable, Sendable {
        public let speaker: String
        public let original: String
        public let german: String?
        public let time: Date
    }

    public struct Record: Codable, Sendable {
        /// Wasserzeichen im Dateikopf – jedes exportierte Protokoll trägt es.
        public var erstelltMit: String = Branding.signature
        public let startedAt: Date
        public let endedAt: Date
        public let sourceLanguage: String
        public let entries: [Entry]
        public let summary: String
        public let keyPoints: [String]
        public let openPoints: [String]
        /// Die Themengliederung, wenn das lokale Modell eine geliefert hat, die
        /// der Prüfung standhielt. Optional und nachträglich eingetragen: das
        /// Gespräch ist schon gesichert, bevor gegliedert wird.
        public var outline: TranscriptOutline?

        enum CodingKeys: String, CodingKey {
            case erstelltMit, startedAt, endedAt, sourceLanguage
            case entries, summary, keyPoints, openPoints, outline
        }

        /// Dasselbe Protokoll mit eingetragener Gliederung.
        public func withOutline(_ outline: TranscriptOutline?) -> Record {
            var copy = self
            copy.outline = outline
            return copy
        }
    }

    // MARK: - Wohin die Protokolle gehen

    /// Warum ein eingestellter Ordner nicht benutzt werden konnte.
    public enum FallbackReason: String, Sendable, Equatable {
        /// Weg – gelöschter Ordner, abgezogene Platte, verschobenes Projekt.
        case missing
        /// Da, aber kein Schreibrecht.
        case notWritable
        /// Da, aber eine Datei. In einen Ordner verwandelt sie sich nicht.
        case notADirectory

        /// Ein Satz für die Oberfläche – der Nutzer soll erfahren, *warum*.
        public var germanText: String {
            switch self {
            case .missing: return "Der eingestellte Ordner ist nicht erreichbar."
            case .notWritable: return "Im eingestellten Ordner darf nicht geschrieben werden."
            case .notADirectory: return "Der eingestellte Pfad ist kein Ordner."
            }
        }
    }

    /// Der Ordner, in den gerade geschrieben wird – und warum.
    public struct Location: Sendable, Equatable {
        public let url: URL
        /// Ist das die Vorgabe unter Application Support?
        public let isDefault: Bool
        /// Gesetzt, wenn ein eingestellter Ordner übergangen werden musste.
        /// Dann ist `url` die Vorgabe und `isDefault` wahr.
        public let fallbackReason: FallbackReason?
    }

    /// Der Ordner mit den fertigen Protokollen.
    ///
    /// Jeder Zugriff prüft neu: zwischen zwei Gesprächen kann die externe
    /// Platte abgezogen worden sein. Ein einmal gemerkter Ordner wäre ein
    /// Versprechen, das die Platte nicht hält.
    public static var directory: URL { resolvedLocation().url }

    /// Die Vorgabe: genau der Ort, an dem die Protokolle immer lagen.
    public static var defaultDirectory: URL {
        supportDirectory.appendingPathComponent("Protokolle", isDirectory: true)
    }

    /// Entscheidet, wohin geschrieben wird.
    ///
    /// Woher die Einstellung kommt, ist bewusst geregelt, damit sich die
    /// Überschreibung für Tests und die Einstellung des Nutzers nicht
    /// widersprechen:
    ///
    /// 1. Hat ein Test mit `overrideSettings` eine Einstellung gesetzt, gilt
    ///    die. Nur so lässt sich der eingestellte Ordner überhaupt prüfen.
    /// 2. Sonst, wenn `overrideSupportDirectory` aktiv ist: **gar keine**
    ///    Einstellung. Die Überschreibung existiert, damit ein Test nie in die
    ///    echten Protokolle schreibt, und ein Test, dessen Ziel von den
    ///    Einstellungen des Entwicklers abhängt, prüft nichts. Die
    ///    Überschreibung hat hier also Vorrang – sie wirkt wie ein
    ///    ausgetauschtes Application Support samt Vorgabeordner darin.
    /// 3. Sonst, im Normalbetrieb, die gespeicherte Einstellung.
    ///
    /// Danach entscheidet der Zustand auf der Platte: ein brauchbarer
    /// eingestellter Ordner wird benutzt, sonst die Vorgabe.
    ///
    /// Scheitert der eingestellte Ordner, wird **in die Vorgabe geschrieben**
    /// und der Grund protokolliert. Ein Gespräch am falschen Ort ist ärgerlich,
    /// ein verlorenes Gespräch ist nicht wiederherstellbar; und wer gerade
    /// aufgelegt hat, kann nicht gefragt werden. Umgestellt wird die
    /// Einstellung dabei nicht: die Platte kommt vielleicht morgen wieder.
    public static func resolvedLocation() -> Location {
        guard let chosen = effectiveSettings()?.transcriptFolderURL else {
            return Location(url: defaultDirectory, isDefault: true, fallbackReason: nil)
        }
        if let reason = unusableReason(for: chosen) {
            Log.pipeline.error(
                """
                Protokollordner nicht benutzbar (\(reason.rawValue, privacy: .public)) – \
                es wird in die Vorgabe geschrieben
                """
            )
            return Location(url: defaultDirectory, isDefault: true, fallbackReason: reason)
        }
        return Location(url: chosen, isDefault: chosen == defaultDirectory, fallbackReason: nil)
    }

    /// Prüft den Ordner so, wie das Schreiben ihn vorfindet. `nil` heißt: taugt.
    ///
    /// Ein fehlender Ordner wird ausdrücklich **nicht** angelegt. Ein Pfad, der
    /// nicht mehr da ist, bedeutet meist einen anderen Datenträger – dort einen
    /// leeren Ordner zu erzeugen (etwa im leeren Einhängepunkt einer abgezogenen
    /// Platte) legte die Protokolle an einen Ort, der beim nächsten Einhängen
    /// verschwindet. Gewählt wird der Ordner über einen Dialog, der nur
    /// vorhandene Ordner zurückgibt; „nicht vorhanden“ heißt hier also immer:
    /// seit der Wahl abhanden gekommen.
    static func unusableReason(for url: URL) -> FallbackReason? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .missing
        }
        guard isDirectory.boolValue else { return .notADirectory }
        // `isWritableFile` fragt `access(W_OK)` – für eine App ohne Sandbox
        // genau die Frage, die beim Schreiben wirklich gestellt wird.
        guard FileManager.default.isWritableFile(atPath: url.path) else { return .notWritable }
        return nil
    }

    /// Die Einstellung, die für den Ort gilt – `nil` heißt: keine, also Vorgabe.
    private static func effectiveSettings() -> AppSettings? {
        let (support, injected) = overrideLock.withLock {
            (overriddenSupportDirectory, overriddenSettings)
        }
        if let injected { return injected }
        if support != nil { return nil }
        return SettingsStore.storedSettings()
    }

    /// Der Ordner für die Rettungskopie – getrennt von den Protokollen.
    ///
    /// Eine laufende Sitzung ist kein fertiges Protokoll: sie gehört nicht in
    /// den Ordner, den der Nutzer öffnet, und darf nicht in `Transskript.md`
    /// auftauchen. Ein eigener, erkennbar benannter Ort macht beides unmöglich.
    ///
    /// Und darum wandert die Rettungskopie **nicht** in den eingestellten
    /// Ordner mit: sie ist interner Zwischenstand, kein Ergebnis. Drei Gründe,
    /// die alle in dieselbe Richtung zeigen:
    ///
    /// * Sie wird alle paar Äußerungen überschrieben und nach dem geordneten
    ///   Beenden gelöscht. Im Ordner des Nutzers lägen Dateien, die von selbst
    ///   erscheinen und wieder verschwinden – in einem Projektordner, der
    ///   womöglich versioniert oder synchronisiert wird, ein Ärgernis.
    /// * Sie soll gefunden werden, wenn die App neu startet. Der eingestellte
    ///   Ordner ist genau dann vielleicht nicht da (abgezogene Platte) – die
    ///   Absturzsicherung darf nicht an derselben Platte hängen, gegen deren
    ///   Fehlen sie sichert.
    /// * Ein halbes Gespräch neben den fertigen wäre für den Leser nicht von
    ///   einem fertigen zu unterscheiden.
    static var rescueDirectory: URL {
        supportDirectory.appendingPathComponent("Rettung", isDirectory: true)
    }

    private static var supportDirectory: URL {
        if let override = overrideLock.withLock({ overriddenSupportDirectory }) { return override }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Branding.appName, isDirectory: true)
    }

    /// Nur für Tests – und absichtlich nicht `public`.
    ///
    /// Ohne diesen Weg gäbe es keinen: die Ordner zeigten fest auf den echten
    /// Application-Support-Ordner, jeder Test hätte also in die Protokolle des
    /// Nutzers geschrieben. Für die App ändert sich nichts, solange niemand
    /// überschreibt – `Protokolle` und `Rettung` liegen weiter da, wo sie lagen.
    ///
    /// Vorrang vor der Einstellung: siehe `resolvedLocation()`. Ein Test
    /// bekommt damit einen vollständig eigenen Application-Support-Baum, und
    /// die Einstellung des Entwicklers kann ihm nicht hineinreichen. Wer in
    /// einem Test die Einstellung selbst prüfen will, setzt er zusätzlich
    /// `overrideSettings` – dann liegt die Vorgabe weiter im Sandkasten, und
    /// der „eingestellte“ Ordner ist der, den der Test vorgibt.
    static func overrideSupportDirectory(_ url: URL?) {
        overrideLock.withLock { overriddenSupportDirectory = url }
    }

    /// Nur für Tests: die Einstellung, ohne `UserDefaults` zu berühren.
    ///
    /// Die echten Einstellungen des Nutzers zu lesen wäre in einem Test
    /// zweierlei: unzuverlässig (sie ändern sich) und gefährlich (der Wert
    /// zeigt auf seinen echten Protokollordner).
    static func overrideSettings(_ settings: AppSettings?) {
        overrideLock.withLock { overriddenSettings = settings }
    }

    private static let overrideLock = NSLock()
    // Globaler veränderlicher Zustand braucht in Sprachmodus 6 eine Begründung:
    // Zugriff läuft ausschließlich über `overrideLock`.
    private nonisolated(unsafe) static var overriddenSupportDirectory: URL?
    private nonisolated(unsafe) static var overriddenSettings: AppSettings?

    /// Liest ein Protokoll von der Platte. `nil`, wenn die Datei fehlt oder
    /// nicht lesbar ist – ein Aufrufer soll daraufhin nichts tun, nicht raten.
    public static func read(_ url: URL) -> Record? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? makeDecoder().decode(Record.self, from: data)
    }

    /// Ein Dekodierer, der zu `save` passt. Eine Stelle, damit die Darstellung
    /// die Protokolle nicht anders liest als sie geschrieben wurden.
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Returns the file it wrote, or `nil` when there was nothing worth saving.
    @discardableResult
    public static func save(
        utterances: [Utterance],
        memory: MemorySnapshot,
        sourceLanguage: String
    ) -> URL? {
        guard !utterances.isEmpty else { return nil }
        return save(record(from: utterances, memory: memory, sourceLanguage: sourceLanguage))
    }

    /// Baut das Protokoll, schreibt es aber nicht. Dieselbe Form bekommt die
    /// Rettungskopie – was gerettet wird, ist später ein gewöhnliches Protokoll.
    public static func record(
        from utterances: [Utterance],
        memory: MemorySnapshot,
        sourceLanguage: String
    ) -> Record {
        Record(
            erstelltMit: Branding.signature,
            startedAt: utterances.first?.createdAt ?? Date(),
            endedAt: utterances.last?.createdAt ?? Date(),
            sourceLanguage: sourceLanguage,
            entries: utterances.map {
                Entry(
                    speaker: $0.source.speakerLabel,
                    original: $0.original,
                    german: $0.german,
                    time: $0.createdAt
                )
            },
            summary: memory.summary,
            keyPoints: memory.keyPoints,
            openPoints: memory.openPoints
        )
    }

    /// Schreibt ein fertiges Protokoll und erneuert danach die Übersicht.
    @discardableResult
    static func save(_ record: Record) -> URL? {
        guard !record.entries.isEmpty else { return nil }
        // Einmal auflösen, dann festhalten: Dateiname, Schreiben und Übersicht
        // müssen denselben Ordner meinen. Würde jeder Schritt neu fragen, läge
        // `Transskript.md` nach einer Umstellung mitten im Speichern woanders
        // als das Protokoll, das sie beschreibt.
        let folder = directory
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true
            )
            let url = uniqueURL(for: record.startedAt, in: folder)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(record).write(to: url, options: .atomic)
            overrideLock.withLock { lastSavedPath = url }
            Log.pipeline.info("Session archived (\(record.entries.count, privacy: .public) Einträge)")
            // Die lesbare Übersicht danach – und ausdrücklich erst danach. Sie
            // ist nur eine Darstellung der JSON-Protokolle; scheitert sie, ist
            // das Gespräch trotzdem gesichert. `rebuild` wirft deshalb nicht.
            TranscriptMarkdown.rebuild(in: folder)
            return url
        } catch {
            Log.pipeline.error("Archive failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Ein Dateiname, der nichts überschreibt.
    ///
    /// Der Zeitstempel allein genügte nicht: Er löst nur auf die Minute auf, und
    /// geschrieben wird atomar. Zwei kurze Gespräche hintereinander – beim
    /// Ausprobieren der Normalfall – ließen das erste Protokoll damit
    /// stillschweigend verschwinden. Bei Gleichstand wird deshalb durchgezählt.
    private static func uniqueURL(for date: Date, in folder: URL) -> URL {
        let stamp = DateFormatter()
        // Fest gregorianisch und POSIX: unter einem japanischen oder
        // buddhistischen Kalender läge im Dateinamen sonst ein anderes Jahr.
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.calendar = Calendar(identifier: .gregorian)
        stamp.timeZone = .current
        stamp.dateFormat = "yyyy-MM-dd_HH-mm"

        let base = "Gespräch_\(stamp.string(from: date))"
        var candidate = folder.appendingPathComponent("\(base).json")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base)_\(counter).json")
            counter += 1
        }
        return candidate
    }

    // MARK: - Rettungskopie

    /// Die Vorsorge für den Fall, in dem niemand gefragt werden kann.
    ///
    /// Ein Absturz, ein SIGKILL, ein Stromausfall: `applicationShouldTerminate`
    /// läuft dann nicht, es gibt keinen Dialog und keine Gelegenheit, das
    /// Protokoll noch zu schreiben. Genau so ist einem Nutzer ein ganzes
    /// Gespräch verloren gegangen. Eine Rückfrage beim Beenden hilft dagegen
    /// nichts – gegen diesen Fall hilft nur, während der Sitzung mitzuschreiben
    /// und beim nächsten Start nachzusehen.
    ///
    /// Bewusst **kein** fertiges Protokoll: eigener Ordner, eigener Name. Ein
    /// halb gelaufenes Gespräch soll nicht neben den fertigen liegen und nicht
    /// in `Transskript.md` erscheinen, bevor der Nutzer es angenommen hat.
    public enum Rescue {

        public static let fileName = "laufendes-Gespräch.json"

        public static var fileURL: URL {
            rescueDirectory.appendingPathComponent(fileName)
        }

        /// Legt die Rettungskopie an oder erneuert sie.
        ///
        /// Atomar – und das ist hier der ganze Sinn: wer gegen einen Absturz
        /// schreibt, darf nicht die Datei sein, die der Absturz halb fertig
        /// erwischt. Wirft nicht; ein Fehler darf die laufende Sitzung nicht
        /// behelligen.
        @discardableResult
        public static func write(_ record: Record) -> Bool {
            guard !record.entries.isEmpty else { return false }
            do {
                try FileManager.default.createDirectory(
                    at: rescueDirectory, withIntermediateDirectories: true
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.withoutEscapingSlashes]
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(record).write(to: fileURL, options: .atomic)
                return true
            } catch {
                Log.pipeline.error(
                    "Rettungskopie fehlgeschlagen: \(String(describing: error), privacy: .public)"
                )
                return false
            }
        }

        /// Liegt eine Rettungskopie vor? Dann hat der letzte Lauf nicht geordnet
        /// geendet, denn der geordnete Weg räumt sie weg.
        public static func pending() -> Record? {
            let url = fileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            do {
                let record = try makeDecoder().decode(
                    Record.self, from: Data(contentsOf: url)
                )
                guard !record.entries.isEmpty else {
                    // Leer ist nichts zu retten – und eine Frage danach wäre
                    // nur eine Frage ohne Gegenstand.
                    clear()
                    return nil
                }
                return record
            } catch {
                // Unlesbar wird sie nie mehr lesbar. Bliebe sie liegen, käme die
                // Rückfrage bei jedem Start wieder.
                Log.pipeline.error(
                    "Rettungskopie unlesbar, wird verworfen: \(String(describing: error), privacy: .public)"
                )
                clear()
                return nil
            }
        }

        /// Macht aus der Rettungskopie ein gewöhnliches Protokoll.
        @discardableResult
        public static func adopt(_ record: Record) -> URL? {
            let url = save(record)
            // Erst wenn das Protokoll steht, darf die Kopie weg.
            if url != nil { clear() }
            return url
        }

        /// Entfernt die Rettungskopie. Nach dem geordneten Beenden, nach dem
        /// Sichern und wenn der Nutzer sie verwirft.
        public static func clear() {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    /// Das zuletzt geschriebene Protokoll.
    ///
    /// Die Gliederung entsteht erst **nach** dem Speichern und muss dafür
    /// wissen, welche Datei gerade entstanden ist. Der Coordinator meldet das
    /// nur als Hinweistext in die Oberfläche – daraus einen Pfad
    /// zurückzulesen wäre geraten, nicht gewusst.
    public static var lastSaved: URL? {
        overrideLock.withLock { lastSavedPath }
    }

    private nonisolated(unsafe) static var lastSavedPath: URL?

    /// Trägt eine Gliederung in ein vorhandenes Protokoll ein und erneuert die
    /// Übersicht.
    ///
    /// Gelesen wird die Datei dafür neu, statt ein Protokoll aus dem Speicher
    /// zu überschreiben: zwischen Speichern und Gliedern liegt ein Modellaufruf
    /// von Sekunden, und die Datei auf der Platte ist die Quelle.
    @discardableResult
    public static func attachOutline(_ outline: TranscriptOutline, to url: URL) -> Bool {
        do {
            let record = try makeDecoder().decode(
                Record.self, from: Data(contentsOf: url)
            )
            guard outline.matches(entryCount: record.entries.count) else {
                Log.pipeline.error("Gliederung passt nicht zum Protokoll – nicht eingetragen")
                return false
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(record.withOutline(outline)).write(to: url, options: .atomic)
            // Neben der Datei, die gerade geändert wurde – nicht im gerade
            // eingestellten Ordner. Zwischen Speichern und Gliedern liegen
            // Sekunden; wurde in ihnen umgestellt, beschriebe die Übersicht im
            // neuen Ordner ein Protokoll, das dort nicht liegt.
            TranscriptMarkdown.rebuild(in: url.deletingLastPathComponent())
            return true
        } catch {
            Log.pipeline.error(
                "Gliederung ließ sich nicht eintragen: \(String(describing: error), privacy: .public)"
            )
            return false
        }
    }

    /// Erzeugt `Transskript.md` neu, ohne ein Gespräch zu speichern.
    ///
    /// Für den Fall, dass vorhandene Protokolle nachgetragen werden sollen.
    @discardableResult
    public static func rebuildTranscriptMarkdown() -> URL? {
        TranscriptMarkdown.rebuild(in: directory)
    }

    public static func listSessions() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ))?
        .filter { $0.pathExtension == "json" }
        .sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return left > right
        } ?? []
    }
}

extension SessionArchive.Record {

    /// Nachsichtig beim Lesen, streng beim Schreiben.
    ///
    /// Protokolle aus früheren Fassungen haben kein `erstelltMit` – das
    /// Wasserzeichen kam erst später dazu. Der vom Compiler erzeugte
    /// Dekodierer verlangt den Schlüssel trotz Vorbelegung und wirft, womit
    /// rund die Hälfte der vorhandenen Protokolle aus der Übersicht gefallen
    /// wäre. Dasselbe gilt für Zusammenfassung und Punktelisten: fehlen sie,
    /// sind sie leer, und ein leeres Feld ist kein Fehler. Unverzichtbar
    /// bleiben nur Beginn, Ende und die Äußerungen selbst – ohne sie ist die
    /// Datei kein Gespräch.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.erstelltMit = try container.decodeIfPresent(String.self, forKey: .erstelltMit) ?? ""
        self.startedAt = try container.decode(Date.self, forKey: .startedAt)
        self.endedAt = try container.decode(Date.self, forKey: .endedAt)
        self.sourceLanguage =
            try container.decodeIfPresent(String.self, forKey: .sourceLanguage) ?? ""
        self.entries = try container.decode([SessionArchive.Entry].self, forKey: .entries)
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.keyPoints = try container.decodeIfPresent([String].self, forKey: .keyPoints) ?? []
        self.openPoints = try container.decodeIfPresent([String].self, forKey: .openPoints) ?? []
        // Protokolle von vor der Gliederung haben das Feld nicht, und ein
        // beschädigtes Feld darf das Protokoll nicht mitnehmen: eine fehlende
        // Gliederung heißt chronologisch, und chronologisch ist in Ordnung.
        self.outline = try? container.decodeIfPresent(TranscriptOutline.self, forKey: .outline)
    }
}
