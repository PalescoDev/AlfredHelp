import Foundation

/// Installiert Ollama auf einem Mac, der es noch nicht hat.
///
/// AlfredHelp wird weitergegeben, indem jemand ein Programmbündel bekommt. Wer es
/// bekommt, hat in aller Regel kein Ollama – und soll auch nicht erst eine
/// Anleitung lesen müssen. Deshalb holt sich die App die Voraussetzung selbst.
///
/// Heruntergeladen wird ausschließlich das offizielle, notarisierte Bündel von
/// ollama.com. Vor der Installation wird es geprüft, und zwar nicht nur auf eine
/// heile Signatur, sondern auf **die richtige**: Entwickler-ID-Signatur und die
/// Team-Kennung des Herstellers. Ein umgeleiteter Spiegel oder ein
/// zwischengeschalteter Proxy fliegt damit auf, bevor irgendetwas nach
/// `/Applications` wandert.
public enum OllamaInstaller {

    // MARK: - Woher, und was akzeptiert wird

    /// Offizieller Download. Der zweite Eintrag ist dieselbe Datei direkt vom
    /// GitHub-Release des Herstellers – falls ollama.com nicht erreichbar ist.
    static let sources = [
        URL(string: "https://ollama.com/download/Ollama-darwin.zip")!,
        URL(string: "https://github.com/ollama/ollama/releases/latest/download/Ollama-darwin.zip")!
    ]

    /// Apple-Team-Kennung, mit der Ollama signiert wird (Infra Technologies, Inc).
    /// Stimmt sie nicht, wird nichts installiert.
    public static let expectedTeamIdentifier = "3MU9H2V9Y9"

    /// Was der Nutzer währenddessen sieht.
    public struct Progress: Sendable, Equatable {
        public var text: String
        /// 0…1. Negativ, solange sich kein Fortschritt beziffern lässt.
        public var fraction: Double

        public init(text: String, fraction: Double) {
            self.text = text
            self.fraction = fraction
        }
    }

    /// Was ein Installationslauf hinterlassen hat.
    public struct Outcome: Sendable, Equatable {
        /// Wo das einsatzbereite Bündel jetzt liegt.
        public var location: URL
        /// Ein verdrängtes, aber gültiges fremdes Bündel, das stehen gelassen
        /// wurde. `nil` heißt: es gab keines, oder es war eine Ruine.
        public var keptDisplaced: URL?
        /// Es war schon alles da – es wurde nichts geladen und nichts ersetzt.
        public var wasAlreadyInstalled = false
    }

    public enum InstallError: LocalizedError, Equatable {
        case downloadFailed(String)
        case unpackFailed(String)
        case bundleNotFound
        case signatureInvalid(String)
        case unexpectedPublisher(String)
        case notNotarized(String)
        case noWritableLocation
        case moveFailed(String)
        /// `purpose` benennt, wofür der Platz fehlt – die Meldung dient dem
        /// Nutzer, und „2 GB fehlen" ohne „wofür" ist keine Handlungsanweisung.
        case notEnoughSpace(needed: Int64, available: Int64, purpose: String)

        public var errorDescription: String? {
            switch self {
            case .downloadFailed(let detail):
                return "Ollama konnte nicht geladen werden: \(detail)"
            case .unpackFailed(let detail):
                return "Das Ollama-Archiv ließ sich nicht entpacken: \(detail)"
            case .bundleNotFound:
                return "Im geladenen Archiv war kein Ollama.app enthalten."
            case .signatureInvalid(let detail):
                return "Die Signatur des geladenen Ollama ist beschädigt: \(detail)"
            case .unexpectedPublisher(let detail):
                return "Das geladene Ollama stammt nicht vom Hersteller (\(detail)). Es wurde verworfen."
            case .notNotarized(let detail):
                // Der häufigste harmlose Grund ist eine fehlende
                // Internetverbindung: macOS fragt das Notarisierungsticket
                // beim Apple-Dienst nach, wenn es nicht im Bündel geheftet
                // ist. Deshalb steht hier ein Schritt, den der Nutzer tun
                // kann, und nicht nur ein Befund.
                return "Das geladene Ollama wurde von macOS nicht als notarisiert"
                    + " akzeptiert (\(detail)). Es wurde verworfen."
                    + " Prüfen Sie die Internetverbindung und starten Sie die"
                    + " Einrichtung in den Einstellungen erneut. Bleibt es dabei,"
                    + " installieren Sie Ollama von ollama.com selbst –"
                    + " AlfredHelp benutzt dann Ihre Installation."
            case .noWritableLocation:
                return "Weder „/Programme“ noch der eigene Programme-Ordner ließen sich beschreiben."
            case .moveFailed(let detail):
                return "Ollama ließ sich nicht ablegen: \(detail)"
            case .notEnoughSpace(let needed, let available, let purpose):
                return "Auf der Festplatte sind nur noch \(byteText(available)) frei,"
                    + " für \(purpose) werden \(byteText(needed)) gebraucht."
                    + " Machen Sie Platz und starten Sie die Einrichtung in den"
                    + " Einstellungen erneut."
            }
        }
    }

    // MARK: - Ablauf

    /// Lädt, prüft und installiert Ollama. Gibt den Ort des fertigen Bündels
    /// zurück.
    ///
    /// Der Fortschritt wird von einem beliebigen Thread gemeldet.
    @discardableResult
    public static func install(
        progress: @escaping @Sendable (Progress) -> Void
    ) async throws -> Outcome {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelp-Ollama-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let archive = workspace.appendingPathComponent("Ollama-darwin.zip")

        // 0. Rest eines abgestürzten Laufs einsammeln – vor allem anderen.
        //    Stirbt der Prozess zwischen „beiseitelegen" und „neues ablegen",
        //    hat der Nutzer kein `Ollama.app` mehr, sondern nur den
        //    Zwischennamen. Früher trug der eine Zufallskennung und war damit
        //    für immer verloren; jetzt ist er fest und wird hier zurückgeholt,
        //    statt mehrere Gigabyte neu zu laden.
        if let recovered = recoverDisplacedBundle() {
            progress(Progress(text: "Ollama ist installiert.", fraction: 1.0))
            return Outcome(location: recovered, wasAlreadyInstalled: true)
        }

        // 0. Platz. Erst fragen, dann minutenlang laden.
        try checkSpace(
            needed: requiredInstallBytes, at: workspace,
            purpose: "die Installation von Ollama"
        )

        // 1. Laden. Der zweite Ort ist der Ausweichweg, nicht die Regel.
        var lastError: Error?
        var loaded = false
        for source in sources {
            do {
                try await download(
                    source,
                    to: archive,
                    waiting: {
                        // `waitsForConnectivity` lässt `URLSession` auf ein Netz
                        // warten, statt zu scheitern. Ohne diese Meldung stand
                        // der Balken dabei stumm bei null – bis zur
                        // Ressourcenfrist. Wer das sieht, hält die App für
                        // hängengeblieben.
                        progress(Progress(
                            text: "Wartet auf eine Internetverbindung …",
                            fraction: -1
                        ))
                    }
                ) { fraction, written, total in
                    progress(Progress(
                        text: total > 0
                            ? "Ollama wird geladen – \(byteText(written)) von \(byteText(total))"
                            : "Ollama wird geladen – \(byteText(written))",
                        fraction: fraction < 0 ? -1 : fraction * 0.85
                    ))
                }
                loaded = true
                break
            } catch {
                Log.ollama.error("Download von \(source.host ?? "?", privacy: .public) fehlgeschlagen: \(String(describing: error), privacy: .public)")
                lastError = error
                try? FileManager.default.removeItem(at: archive)
            }
        }
        guard loaded else {
            throw InstallError.downloadFailed(
                lastError.map { $0.localizedDescription } ?? "keine Verbindung"
            )
        }

        // 2. Entpacken. `ditto` statt `unzip`, weil es Bündel samt Rechten und
        //    erweiterten Attributen originalgetreu wiederherstellt – `unzip`
        //    zerlegt dabei die Signatur.
        progress(Progress(text: "Ollama wird entpackt …", fraction: 0.87))
        let unpacked = workspace.appendingPathComponent("unpacked", isDirectory: true)
        let ditto = shell("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
        guard ditto.status == 0 else {
            throw InstallError.unpackFailed(ditto.output.isEmpty ? "Status \(ditto.status)" : ditto.output)
        }

        guard let bundle = findBundle(in: unpacked) else { throw InstallError.bundleNotFound }

        // 3. Prüfen – vor jedem Schreibzugriff außerhalb des Temp-Ordners.
        progress(Progress(text: "Signatur wird geprüft …", fraction: 0.92))
        try verify(bundle)
        try verifyNotarization(bundle)

        // 4. Ablegen.
        progress(Progress(text: "Ollama wird abgelegt …", fraction: 0.96))
        let destination = try installLocation()

        // Zwischen der Prüfung des Aufrufers (`isInstalledAnywhere`) und diesem
        // Punkt lag ein mehrminütiger Download. Genau in diesen Minuten
        // installiert ein ungeduldiger Nutzer Ollama gern selbst – das ist der
        // naheliegende Reflex, wenn ein Balken lange steht. Deshalb wird hier
        // noch einmal gefragt: liegt am Ziel inzwischen ein Bündel, das die
        // Herkunftsprüfung besteht, wird es nicht angefasst. Das geladene
        // Archiv wandert mit dem Arbeitsordner in den Müll.
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path),
           (try? verify(destination)) != nil {
            Log.ollama.info("Am Ziel liegt bereits ein gültiges Ollama – nichts verdrängt")
            progress(Progress(text: "Ollama ist installiert.", fraction: 1.0))
            return Outcome(location: destination, wasAlreadyInstalled: true)
        }

        // Was am Zielort liegt, ist aller Voraussicht nach eine Ruine – sonst
        // hätte der Aufrufer gar nicht erst installiert. „Aller Voraussicht
        // nach" ist aber keine Grundlage, um es zu löschen: `installLocation()`
        // kann durchaus auf ein vorhandenes Ollama zeigen, das der Supervisor
        // nur nicht erkannt hat. Deshalb wird es beiseitegelegt und erst
        // weggeworfen, wenn das Verschieben wirklich geklappt hat. Scheitert es
        // – volle Platte, gesperrte Datei –, kommt das Alte zurück, statt dass
        // der Nutzer am Ende gar kein Ollama mehr hat.
        var displaced: URL?
        if manager.fileExists(atPath: destination.path) {
            let aside = displacedLocation(for: destination)
            // Ein Rest von einem früheren, abgestürzten Lauf steht im Weg.
            // Er ist per Definition älter als das, was gerade am Ziel liegt.
            try? manager.removeItem(at: aside)
            do {
                try manager.moveItem(at: destination, to: aside)
                displaced = aside
            } catch {
                throw InstallError.moveFailed(error.localizedDescription)
            }
        }

        do {
            try manager.moveItem(at: bundle, to: destination)
        } catch {
            if let displaced {
                try? manager.moveItem(at: displaced, to: destination)
            }
            throw InstallError.moveFailed(error.localizedDescription)
        }

        // Das Verdrängte wird nur dann weggeworfen, wenn es die
        // Herkunftsprüfung **nicht** besteht – dann ist es die Ruine, von der
        // der Aufrufer ausgegangen ist. Alles andere ist fremdes Eigentum, in
        // dem Daten liegen können; vorher löschte diese Zeile es
        // bedingungslos. Stehenbleiben kostet Platz, und das wird gemeldet.
        var keptDisplaced: URL?
        if let displaced {
            if (try? verify(displaced)) == nil {
                try? manager.removeItem(at: displaced)
            } else {
                keptDisplaced = displaced
                Log.ollama.info("Verdrängtes, gültiges Ollama bleibt unter \(displaced.lastPathComponent, privacy: .public) liegen")
            }
        }

        // Der Quarantäne-Merker führt beim Start zum Gatekeeper-Dialog. Er wird
        // erst hier entfernt – nachdem Entwickler-ID-Signatur und Team-Kennung
        // des Herstellers oben nachgewiesen wurden. Was Gatekeeper prüfen würde,
        // ist an dieser Stelle also bereits geprüft.
        _ = shell("/usr/bin/xattr", ["-dr", "com.apple.quarantine", destination.path])

        progress(Progress(text: "Ollama ist installiert.", fraction: 1.0))
        Log.ollama.info("Ollama nach \(destination.path, privacy: .public) installiert")
        return Outcome(location: destination, keptDisplaced: keptDisplaced)
    }

    // MARK: - Beiseitegelegtes

    /// Fester Zwischenname für ein verdrängtes Bündel.
    ///
    /// Fest, nicht mit Zufallskennung: nur ein Name, den dieser Code auch beim
    /// nächsten Start wieder bildet, lässt sich nach einem Absturz
    /// wiederfinden. Der alte `Ollama.app.ersetzt-<uuid>` war in dem Moment
    /// unauffindbar, in dem der Prozess starb – kein Suchpfad des Supervisors
    /// kennt ihn, und niemand sammelt ihn je wieder ein.
    static let displacedBundleName = "Ollama.app.alfredhelp-ersetzt"

    static func displacedLocation(for destination: URL) -> URL {
        destination
            .deletingLastPathComponent()
            .appendingPathComponent(displacedBundleName)
    }

    /// Schiebt einen liegengebliebenen Rest zurück, wenn am Ziel nichts liegt.
    ///
    /// Gibt den zurückgeschobenen Ort nur zurück, wenn er die
    /// Herkunftsprüfung besteht – ein kaputter Rest wird nicht als Erfolg
    /// ausgegeben, sondern bleibt liegen und der normale Lauf übernimmt.
    /// Geprüft werden alle Orte, an die installiert werden kann, nicht nur der
    /// gerade beschreibbare: der Rest kann aus einem Lauf mit anderen Rechten
    /// stammen.
    @discardableResult
    static func recoverDisplacedBundle(
        candidates: [String] = OllamaSupervisor.applicationPaths,
        manager: FileManager = .default,
        verifier: (URL) throws -> Void = verify
    ) -> URL? {
        for path in candidates {
            let destination = URL(fileURLWithPath: path)
            let aside = displacedLocation(for: destination)
            guard manager.fileExists(atPath: aside.path),
                  !manager.fileExists(atPath: destination.path) else { continue }
            do {
                try manager.moveItem(at: aside, to: destination)
            } catch {
                Log.ollama.error("Rest \(aside.lastPathComponent, privacy: .public) ließ sich nicht zurückschieben: \(error.localizedDescription, privacy: .public)")
                continue
            }
            guard (try? verifier(destination)) != nil else {
                Log.ollama.error("Zurückgeschobener Rest besteht die Herkunftsprüfung nicht – es wird neu geladen")
                continue
            }
            Log.ollama.info("Beiseitegelegtes Ollama nach \(destination.path, privacy: .public) zurückgeschoben")
            return destination
        }
        return nil
    }

    // MARK: - Prüfung

    /// Der Anforderungsausdruck, den das Bündel erfüllen muss.
    ///
    /// Drei Aussagen in einer: die Kette hängt an Apples Wurzel, das
    /// Blattzertifikat ist ein Entwickler-ID-Programmzertifikat (die
    /// Erweiterung `1.2.840.113635.100.6.1.13` gibt es nur dort), und die
    /// Organisationseinheit ist die Team-Kennung des Herstellers.
    /// Das führende `=` ist nicht schmückend: ohne es deutet `codesign` das
    /// Argument von `-R` als *Dateipfad* zu einer Anforderungsdatei und
    /// scheitert – jedes Bündel würde abgelehnt, auch das echte.
    static var signingRequirement: String {
        "=anchor apple generic"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(expectedTeamIdentifier)\""
    }

    /// Wirft, sobald irgendetwas an der Herkunft nicht stimmt.
    ///
    /// Geprüft wird mit **einem** Aufruf gegen einen Anforderungsausdruck, nicht
    /// mit zwei Aufrufen und einem Textvergleich auf deren Ausgabe. Der
    /// Unterschied ist nicht kosmetisch: `codesign -dv` ist ein Diagnoseformat
    /// ohne Zusage über seinen Aufbau, und ein Aufruf, der gar nicht erst
    /// zustande kommt, liefert einen leeren Text – bei einer Prüfung per
    /// `contains` fällt das nur dadurch auf, dass zufällig nichts passt. Der
    /// Rückgabestatus von `-R` ist dagegen die vollständige Aussage.
    static func verify(_ bundle: URL) throws {
        let result = shell("/usr/bin/codesign", [
            "--verify", "--deep", "--strict",
            "-R", signingRequirement,
            bundle.path
        ])
        guard result.status == 0 else {
            let detail = result.output.isEmpty ? "Status \(result.status)" : result.output
            // Eine heile, aber fremde Signatur ist etwas anderes als eine
            // kaputte – der Nutzer soll die beiden auseinanderhalten können.
            let intact = shell("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path])
            if intact.status == 0 {
                throw InstallError.unexpectedPublisher(describePublisher(of: bundle))
            }
            throw InstallError.signatureInvalid(detail)
        }
    }

    /// Die Anforderung, die das Notarisierungsticket nachweist.
    ///
    /// `notarized` ist ein Schlüsselwort der Anforderungssprache; `codesign`
    /// wertet es über denselben Systemdienst aus, den auch Gatekeeper fragt.
    /// Nachgemessen auf dem Entwicklungsrechner: gegen
    /// `/Applications/Ollama.app` endet der Aufruf mit Status 0, gegen das
    /// lokal signierte `dist/AlfredHelp.app` mit Status 3 und „code failed to
    /// satisfy specified code requirement(s)".
    static let notarizationRequirement = "=anchor apple generic and notarized"

    /// Lässt Gatekeeper die Developer-ID- und Notarisierungsrichtlinie
    /// anwenden. Erst wenn auch diese Prüfung besteht, darf die Quarantäne
    /// entfernt werden; eine gültige Herstellersignatur allein genügt nicht.
    ///
    /// Hier stand früher nach `spctl` ein zwingendes
    /// `/usr/bin/stapler validate`. Das machte die Ersteinrichtung auf jedem
    /// fremden Mac unmöglich – also genau dort, wo sie gebraucht wird:
    /// `/usr/bin/stapler` ist kein Systemwerkzeug, sondern ein
    /// `libxcselect`-Platzhalter aus der Xcode-Werkzeugfamilie
    /// (`find /usr/bin -samefile /usr/bin/stapler` liefert `xcodebuild`,
    /// `actool`, `ibtool`, `xed` …). Ohne vollständiges Xcode antwortet er mit
    /// „tool 'stapler' requires Xcode" und Status ≠ 0 – nachgefahren mit
    /// `DEVELOPER_DIR=/Library/Developer/CommandLineTools`. Auf dem Zielrechner
    /// ist gar kein Entwicklerpfad gesetzt. Ergebnis war in jedem Fall
    /// `InstallError.notNotarized`, und `DependencySetup.run` brach in
    /// Schritt 1 ab.
    ///
    /// `stapler` wird deshalb überhaupt nicht mehr aufgerufen – auch nicht
    /// „falls vorhanden": ein über `libxcselect` vermitteltes Werkzeug ohne
    /// Entwicklerpfad kann die Nachfrage nach den Befehlszeilenwerkzeugen
    /// auslösen, und ein Systemdialog mitten in der Ersteinrichtung ist das
    /// Letzte, was hier passieren soll. Den unabhängigen Ticketnachweis
    /// liefert stattdessen `codesign` mit der Anforderung `notarized`, einem
    /// echten Systembinary ohne jede Entwicklerinstallation.
    static func verifyNotarization(
        _ bundle: URL,
        runner: (String, [String]) -> ShellResult = shell
    ) throws {
        let assessment = runner("/usr/sbin/spctl", [
            "--assess", "--type", "execute", "--verbose=2", bundle.path
        ])
        guard assessment.status == 0 else {
            throw InstallError.notNotarized(
                assessment.output.isEmpty ? "Gatekeeper-Status \(assessment.status)" : assessment.output
            )
        }
        // Beide Prüfungen, nicht nur eine: `spctl` kann lokale Ausnahmen
        // berücksichtigen (`spctl --add`), die Anforderung `notarized` nicht.
        // Sie ist der unabhängige Nachweis, dass exakt dieses Artefakt
        // notarisiert ist.
        let ticket = runner("/usr/bin/codesign", [
            "--verify", "--strict",
            "-R", notarizationRequirement,
            bundle.path
        ])
        guard ticket.status == 0 else {
            throw InstallError.notNotarized(
                ticket.output.isEmpty
                    ? "kein Notarisierungsticket (codesign-Status \(ticket.status))"
                    : ticket.output
            )
        }
    }

    /// Wer das Bündel wirklich signiert hat – nur für die Fehlermeldung.
    private static func describePublisher(of bundle: URL) -> String {
        let details = shell("/usr/bin/codesign", ["-dv", "--verbose=4", bundle.path])
        return details.output
            .split(separator: "\n")
            .first { $0.hasPrefix("TeamIdentifier=") }
            .map(String.init) ?? "keine Team-Kennung"
    }

    /// Sucht das Programmbündel im entpackten Archiv – oberste Ebene zuerst.
    static func findBundle(in directory: URL) -> URL? {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return nil }

        if let direct = entries.first(where: { $0.lastPathComponent == "Ollama.app" }) {
            return direct
        }
        // Manche Archivfassungen packen noch einen Ordner drumherum.
        for entry in entries where entry.hasDirectoryPath {
            if let nested = findBundle(in: entry) { return nested }
        }
        return nil
    }

    // MARK: - Wohin

    /// `/Programme`, wenn dieser Nutzer dort schreiben darf – sonst der eigene
    /// Programme-Ordner. Letzterer braucht keine Administratorrechte, weshalb
    /// die Installation auch ohne Passwortabfrage durchläuft.
    static func installLocation() throws -> URL {
        let manager = FileManager.default
        let shared = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if manager.isWritableFile(atPath: shared.path) {
            return shared.appendingPathComponent("Ollama.app")
        }

        let personal = manager.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        if !manager.fileExists(atPath: personal.path) {
            try? manager.createDirectory(at: personal, withIntermediateDirectories: true)
        }
        guard manager.isWritableFile(atPath: personal.path) else {
            throw InstallError.noWritableLocation
        }
        return personal.appendingPathComponent("Ollama.app")
    }

    // MARK: - Werkzeuge

    struct ShellResult {
        let status: Int32
        /// stdout und stderr zusammen – `codesign` benutzt beides.
        let output: String
    }

    @discardableResult
    static func shell(_ tool: String, _ arguments: [String]) -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, output: error.localizedDescription)
        }
        // Erst lesen, dann warten: ein voller Pipe-Puffer würde sonst beide
        // Seiten blockieren.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ShellResult(
            status: process.terminationStatus,
            output: String(decoding: data, as: UTF8.self)
        )
    }

    // MARK: - Platz

    /// Was die Installation an Platz braucht.
    ///
    /// Gemessen am installierten Bündel auf dem Entwicklungsrechner:
    /// `/Applications/Ollama.app` sind 708 MB. Gleichzeitig liegen im
    /// Temp-Ordner das Archiv (komprimiert, gut 400 MB) **und** das entpackte
    /// Bündel – das Verschieben nach `/Applications` ist danach ein reines
    /// Umbenennen auf demselben Volume und kostet nichts mehr. Macht in der
    /// Spitze rund 1,2 GB; 2 GB lassen Luft für eine gewachsene Fassung und
    /// dafür, dass macOS auf einem randvollen Volume selbst nicht mehr
    /// arbeitsfähig ist.
    public static let requiredInstallBytes: Int64 = 2 * 1_000_000_000

    /// Freier Platz auf dem Volume, auf dem `url` liegt – oder liegen würde.
    ///
    /// `volumeAvailableCapacityForImportantUsageKey` statt
    /// `volumeAvailableCapacityKey`: der schlichte Wert zählt den Platz nicht
    /// mit, den macOS durch das Wegräumen löschbarer Zwischenstände noch
    /// freimachen würde, und meldet damit Mangel, wo keiner ist. Der Pfad muss
    /// existieren, deshalb wird bis zum ersten vorhandenen Elternordner
    /// hochgelaufen.
    static func availableBytes(at url: URL) -> Int64? {
        let manager = FileManager.default
        var probe = url.standardizedFileURL
        while !manager.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            guard parent.path != probe.path else { return nil }
            probe = parent
        }
        guard let capacity = try? probe.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage else { return nil }
        return Int64(capacity)
    }

    /// Wirft, wenn der Platz vorne und hinten nicht reicht.
    ///
    /// Bewusst *vor* dem Download: eine volle Platte lässt den Download sonst
    /// erst nach Minuten mit einer Meldung sterben, die dem Nutzer nichts sagt
    /// („Die Datei konnte nicht geschrieben werden"). Lässt sich die Kapazität
    /// nicht lesen, wird nicht blockiert – eine unbeantwortbare Frage ist kein
    /// Grund, die Einrichtung zu verweigern.
    static func checkSpace(
        needed: Int64,
        at url: URL,
        purpose: String,
        available: (URL) -> Int64? = availableBytes
    ) throws {
        guard let free = available(url) else { return }
        guard free >= needed else {
            throw InstallError.notEnoughSpace(
                needed: needed, available: free, purpose: purpose
            )
        }
    }

    static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    // MARK: - Download mit Fortschritt

    private static func download(
        _ url: URL,
        to destination: URL,
        waiting: @escaping @Sendable () -> Void,
        progress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        // Vorher eine Stunde. Das ist keine Frist, sondern eine Ewigkeit: Wer
        // ohne Netz startet, sah bis zu sechzig Minuten einen Balken bei null,
        // ohne Fehlermeldung. Eine Viertelstunde reicht für das Archiv (gut
        // 400 MB) selbst bei 0,5 MB/s und ist eine Zeit, in der ein Mensch
        // noch wartet statt die App für kaputt zu halten.
        configuration.timeoutIntervalForResource = 900
        // Bleibt an – aber nur, weil der Nutzer jetzt sieht, worauf gewartet
        // wird (siehe `waiting`). Ohne diese Meldung wäre `false` richtiger.
        configuration.waitsForConnectivity = true

        let delegate = DownloadDelegate(
            destination: destination, waiting: waiting, progress: progress
        )
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Anhängen vor `resume()` – danach kann kein Abschluss mehr ins
                // Leere laufen.
                delegate.attach(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Meldet den Fortschritt eines Downloads und legt die fertige Datei ab.
///
/// `URLSession` ruft die Delegate-Methoden auf einer eigenen Queue auf, deshalb
/// `@unchecked Sendable` mit Sperre statt Aktor: die Fortsetzung darf genau
/// einmal fortgesetzt werden, egal welcher Rückruf zuerst kommt.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {

    private let destination: URL
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let onWaiting: @Sendable () -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var pending: Result<Void, Error>?
    private var settled = false

    init(
        destination: URL,
        waiting: @escaping @Sendable () -> Void,
        progress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) {
        self.destination = destination
        self.onWaiting = waiting
        self.onProgress = progress
    }

    /// `URLSession` meldet hierüber, dass sie wegen `waitsForConnectivity` auf
    /// ein Netz wartet, statt den Versuch aufzugeben.
    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        onWaiting()
    }

    func attach(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if let pending {
            lock.unlock()
            continuation.resume(with: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    private func settle(_ result: Result<Void, Error>) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        let waiting = continuation
        continuation = nil
        if waiting == nil { pending = result }
        lock.unlock()
        waiting?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : -1
        onProgress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Die temporäre Datei verschwindet, sobald diese Methode zurückkehrt –
        // das Verschieben muss deshalb hier drin passieren.
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            settle(.failure(OllamaInstaller.InstallError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            settle(.success(()))
        } catch {
            settle(.failure(OllamaInstaller.InstallError.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            settle(.failure(OllamaInstaller.InstallError.downloadFailed(error.localizedDescription)))
        } else {
            // Erfolg wurde bereits in `didFinishDownloadingTo` gemeldet.
            settle(.success(()))
        }
    }
}
