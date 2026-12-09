import Testing
import Foundation
@testable import AlfredHelpCore

/// Der Installer greift als einziger Teil der App außerhalb des eigenen
/// Sandkastens zu: er lädt ein fremdes Programm herunter und legt es in
/// `/Programme`. Was ihn davon abhält, das mit irgendeiner Datei zu tun, ist
/// allein die Signaturprüfung – die wird hier gegen echte Bündel gefahren.
@Suite("Ollama-Installer")
struct OllamaInstallerTests {

    // MARK: - Herkunftsprüfung

    @Test("Ein echtes Ollama besteht die Prüfung")
    func acceptsGenuineOllama() throws {
        guard let bundle = OllamaSupervisor.applicationURL else {
            // Auf einem Rechner ohne Ollama ist nichts zu prüfen.
            return
        }
        #expect(throws: Never.self) { try OllamaInstaller.verify(bundle) }
        #expect(throws: Never.self) { try OllamaInstaller.verifyNotarization(bundle) }
    }

    /// Dieser Test ist der eigentliche Wächter: er läuft auf **jedem** Rechner
    /// und beweist, dass der Weg ohne Xcode genügt. Der Test oben kann das
    /// nicht – er kehrt auf einem Rechner ohne Ollama stillschweigend zurück
    /// und hing außerdem am real vorhandenen Bündel.
    @Test("Die Notarisierungsprüfung benutzt kein Xcode-Werkzeug")
    func notarizationNeedsNoDeveloperInstallation() throws {
        let bundle = URL(fileURLWithPath: "/tmp/Ollama.app")
        let invoked = Recorder()

        #expect(throws: Never.self) {
            try OllamaInstaller.verifyNotarization(bundle) { tool, arguments in
                invoked.record(tool: tool, arguments: arguments)
                return .init(status: 0, output: "accepted")
            }
        }

        // `/usr/bin/stapler` ist kein Systemwerkzeug, sondern ein
        // `libxcselect`-Platzhalter: ohne vollständiges Xcode antwortet er mit
        // „tool 'stapler' requires Xcode". Taucht er hier wieder auf, ist die
        // Ersteinrichtung auf jedem fremden Mac wieder kaputt.
        #expect(!invoked.tools.contains("/usr/bin/stapler"))
        #expect(invoked.tools == ["/usr/sbin/spctl", "/usr/bin/codesign"])
        // Und der Ticketnachweis muss wirklich die Anforderung `notarized`
        // benutzen – ein reines `codesign --verify` wäre keiner.
        #expect(invoked.arguments.contains(OllamaInstaller.notarizationRequirement))
        #expect(OllamaInstaller.notarizationRequirement.contains("notarized"))
        // Das führende `=` ist Pflicht: ohne es liest `codesign` das Argument
        // von `-R` als Dateipfad und lehnt jedes Bündel ab.
        #expect(OllamaInstaller.notarizationRequirement.hasPrefix("="))
    }

    @Test("Ein fehlendes Notarisierungsticket wird nach erfolgreichem Gatekeeper-Test abgelehnt")
    func rejectsMissingNotarizationTicket() {
        let bundle = URL(fileURLWithPath: "/tmp/Ollama.app")
        let invoked = Recorder()
        // `spctl` sagt ja – es kann lokale Ausnahmen berücksichtigen –, der
        // unabhängige Ticketnachweis sagt nein. Das muss scheitern.
        #expect(throws: OllamaInstaller.InstallError.self) {
            try OllamaInstaller.verifyNotarization(bundle) { tool, arguments in
                invoked.record(tool: tool, arguments: arguments)
                return .init(
                    status: tool == "/usr/sbin/spctl" ? 0 : 3,
                    output: tool == "/usr/sbin/spctl"
                        ? "accepted"
                        : "code failed to satisfy specified code requirement(s)"
                )
            }
        }
        #expect(invoked.tools == ["/usr/sbin/spctl", "/usr/bin/codesign"])
    }

    @Test("Ein abgelehntes Gatekeeper-Urteil bricht vor dem Ticket ab")
    func gatekeeperRejectionStopsEarly() {
        let invoked = Recorder()
        #expect(throws: OllamaInstaller.InstallError.self) {
            try OllamaInstaller.verifyNotarization(URL(fileURLWithPath: "/tmp/Ollama.app")) {
                tool, arguments in
                invoked.record(tool: tool, arguments: arguments)
                return .init(status: 1, output: "rejected")
            }
        }
        #expect(invoked.tools == ["/usr/sbin/spctl"])
    }

    /// Hält fest, was aufgerufen wurde. Eine `var` aus der Closure heraus zu
    /// beschreiben geht unter strikter Nebenläufigkeit nicht.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var invokedTools: [String] = []
        private var invokedArguments: [String] = []

        var tools: [String] { lock.withLock { invokedTools } }
        var arguments: [String] { lock.withLock { invokedArguments } }

        func record(tool: String, arguments: [String]) {
            lock.withLock {
                invokedTools.append(tool)
                invokedArguments.append(contentsOf: arguments)
            }
        }
    }

    @Test("Ein fremdes, gültig signiertes Programm wird abgelehnt")
    func rejectsForeignPublisher() throws {
        // Systemprogramme sind einwandfrei signiert – nur eben von Apple.
        // Genau das ist der Fall, den eine reine `codesign --verify`-Prüfung
        // durchwinken würde und der hier scheitern muss.
        let apple = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        try #require(FileManager.default.fileExists(atPath: apple.path))

        #expect(throws: OllamaInstaller.InstallError.self) {
            try OllamaInstaller.verify(apple)
        }
    }

    @Test("Unsigniertes wird abgelehnt")
    func rejectsUnsigned() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-\(UUID().uuidString)/Ollama.app/Contents/MacOS",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(
                at: directory.deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent()
            )
        }
        try Data("nicht wirklich Ollama".utf8)
            .write(to: directory.appendingPathComponent("Ollama"))

        let bundle = directory.deletingLastPathComponent().deletingLastPathComponent()
        #expect(throws: OllamaInstaller.InstallError.self) {
            try OllamaInstaller.verify(bundle)
        }
    }

    // MARK: - Fund im Archiv

    @Test("Das Bündel wird auch eine Ebene tiefer gefunden")
    func findsNestedBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-\(UUID().uuidString)", isDirectory: true)
        let nested = root.appendingPathComponent("irgendein Ordner/Ollama.app", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(OllamaInstaller.findBundle(in: root)?.lastPathComponent == "Ollama.app")
    }

    @Test("Ein Archiv ohne Ollama liefert nichts")
    func findsNothingWithoutBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-\(UUID().uuidString)/leer", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        #expect(OllamaInstaller.findBundle(in: root) == nil)
    }

    // MARK: - Ablageort

    @Test("Der Zielort ist beschreibbar und heißt Ollama.app")
    func picksWritableLocation() throws {
        let location = try OllamaInstaller.installLocation()
        #expect(location.lastPathComponent == "Ollama.app")
        // Der übergeordnete Ordner muss beschreibbar sein – sonst wäre er nicht
        // gewählt worden.
        #expect(FileManager.default.isWritableFile(
            atPath: location.deletingLastPathComponent().path
        ))
    }

    @Test("Der Supervisor kennt jeden Ort, an den installiert werden kann")
    func supervisorKnowsInstallLocation() throws {
        let location = try OllamaInstaller.installLocation()
        #expect(OllamaSupervisor.applicationPaths.contains(location.path))
    }
}

@Suite("Einrichtungsplan")
struct DependencySetupTests {

    @Test("Standardplan lädt das kleine Modell")
    func defaultPlanPullsHelper() {
        let plan = DependencySetup.Plan()
        #expect(plan.installsOllama)
        #expect(plan.pullsModel == ModelCatalog.preferredHelper.name)
    }

    @Test("Fortschritt weiß, ob er sich beziffern lässt")
    func progressKnowsWhetherItCanCount() {
        #expect(!SetupProgress(step: 1, stepCount: 3, title: "x").hasFraction)
        #expect(SetupProgress(step: 1, stepCount: 3, title: "x", fraction: 0).hasFraction)
    }

    @Test("Abgeschaltet wird nichts nachinstalliert")
    func disabledPlanInstallsNothing() async {
        let plan = DependencySetup.Plan(installsOllama: false, pullsModel: nil, speechLocales: [])
        #expect(!plan.installsOllama)
        #expect(plan.pullsModel == nil)
    }

    @Test("Byteangaben sind lesbar")
    func formatsBytes() {
        #expect(OllamaInstaller.byteText(1_500_000_000).contains("GB"))
        #expect(OllamaInstaller.byteText(12_000_000).contains("MB"))
    }
}

/// Das Verdrängen eines vorhandenen Ollama ist der einzige Schritt der App,
/// der fremde Daten zerstören kann. Die Zusage lautet „Vorhandenes wird nie
/// angefasst" – hier wird sie festgenagelt.
@Suite("Verdrängtes Ollama")
struct DisplacedBundleTests {

    /// Baut ein Ordnergerüst mit `Ollama.app` und/oder dem festen
    /// Zwischennamen und gibt den Elternordner zurück.
    private func scratch(
        bundle: Bool,
        aside: Bool
    ) throws -> (parent: URL, destination: URL, aside: URL) {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let destination = parent.appendingPathComponent("Ollama.app", isDirectory: true)
        let asideURL = OllamaInstaller.displacedLocation(for: destination)
        if bundle {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        if aside {
            try FileManager.default.createDirectory(at: asideURL, withIntermediateDirectories: true)
            try Data("beiseitegelegt".utf8)
                .write(to: asideURL.appendingPathComponent("kennzeichen"))
        }
        return (parent, destination, asideURL)
    }

    @Test("Der Zwischenname ist fest, nicht zufällig")
    func intermediateNameIsFixed() {
        let first = OllamaInstaller.displacedLocation(
            for: URL(fileURLWithPath: "/Applications/Ollama.app")
        )
        let second = OllamaInstaller.displacedLocation(
            for: URL(fileURLWithPath: "/Applications/Ollama.app")
        )
        // Nur ein Name, der sich beim nächsten Start wieder bilden lässt, ist
        // nach einem Absturz wiederfindbar.
        #expect(first == second)
        #expect(first.lastPathComponent == OllamaInstaller.displacedBundleName)
        #expect(first.deletingLastPathComponent().path == "/Applications")
    }

    @Test("Ein Rest wird zurückgeschoben, statt neu zu laden")
    func leftoverIsRestoredInsteadOfDownloading() throws {
        let places = try scratch(bundle: false, aside: true)
        defer { try? FileManager.default.removeItem(at: places.parent) }

        let recovered = OllamaInstaller.recoverDisplacedBundle(
            candidates: [places.destination.path],
            verifier: { _ in }   // Herkunft gilt hier als bewiesen
        )

        #expect(recovered?.path == places.destination.path)
        #expect(FileManager.default.fileExists(
            atPath: places.destination.appendingPathComponent("kennzeichen").path
        ))
        #expect(!FileManager.default.fileExists(atPath: places.aside.path))
    }

    @Test("Liegt am Ziel schon etwas, wird der Rest nicht darübergeschoben")
    func leftoverNeverOverwritesALiveBundle() throws {
        let places = try scratch(bundle: true, aside: true)
        defer { try? FileManager.default.removeItem(at: places.parent) }

        let recovered = OllamaInstaller.recoverDisplacedBundle(
            candidates: [places.destination.path],
            verifier: { _ in }
        )

        #expect(recovered == nil)
        // Beide bleiben, wo sie sind – nichts wird überschrieben.
        #expect(FileManager.default.fileExists(atPath: places.destination.path))
        #expect(FileManager.default.fileExists(atPath: places.aside.path))
    }

    @Test("Ein kaputter Rest gilt nicht als Erfolg")
    func brokenLeftoverIsNoSuccess() throws {
        let places = try scratch(bundle: false, aside: true)
        defer { try? FileManager.default.removeItem(at: places.parent) }

        struct Nope: Error {}
        let recovered = OllamaInstaller.recoverDisplacedBundle(
            candidates: [places.destination.path],
            verifier: { _ in throw Nope() }
        )

        // Kein Erfolg gemeldet: der normale Lauf lädt und prüft neu.
        #expect(recovered == nil)
    }

    @Test("Ohne Rest passiert nichts")
    func nothingToRecover() throws {
        let places = try scratch(bundle: false, aside: false)
        defer { try? FileManager.default.removeItem(at: places.parent) }

        #expect(OllamaInstaller.recoverDisplacedBundle(
            candidates: [places.destination.path], verifier: { _ in }
        ) == nil)
    }

    @Test("Das Ergebnis unterscheidet frisch installiert von schon vorhanden")
    func outcomeDistinguishesFreshFromExisting() {
        let location = URL(fileURLWithPath: "/Applications/Ollama.app")
        let fresh = OllamaInstaller.Outcome(location: location)
        let existing = OllamaInstaller.Outcome(location: location, wasAlreadyInstalled: true)
        // `report.installedOllama` hängt daran: ein zurückgeschobener Rest ist
        // keine Neuinstallation.
        #expect(!fresh.wasAlreadyInstalled)
        #expect(existing.wasAlreadyInstalled)
        #expect(fresh.keptDisplaced == nil)
    }
}

/// Auf einer vollen Platte starb die Einrichtung früher mitten im Download –
/// mit einer Meldung, aus der niemand „Platte voll" liest. Geprüft wird
/// deshalb vorher.
@Suite("Platz vor dem Laden")
struct SetupDiskSpaceTests {

    @Test("Zu wenig Platz verhindert den Download, bevor er beginnt")
    func refusesToStartWithoutSpace() {
        let target = URL(fileURLWithPath: "/tmp")
        #expect(throws: OllamaInstaller.InstallError.self) {
            try OllamaInstaller.checkSpace(
                needed: OllamaInstaller.requiredInstallBytes,
                at: target,
                purpose: "die Installation von Ollama",
                available: { _ in 500_000_000 }
            )
        }
        #expect(throws: Never.self) {
            try OllamaInstaller.checkSpace(
                needed: OllamaInstaller.requiredInstallBytes,
                at: target,
                purpose: "die Installation von Ollama",
                available: { _ in OllamaInstaller.requiredInstallBytes }
            )
        }
    }

    @Test("Eine unlesbare Kapazität blockiert nicht")
    func unknownCapacityDoesNotBlock() {
        // Eine unbeantwortbare Frage ist kein Grund, die Einrichtung zu
        // verweigern – sonst wäre jedes exotische Dateisystem eine Sackgasse.
        #expect(throws: Never.self) {
            try OllamaInstaller.checkSpace(
                needed: 10_000_000_000,
                at: URL(fileURLWithPath: "/tmp"),
                purpose: "x",
                available: { _ in nil }
            )
        }
    }

    @Test("Die Meldung nennt beide Zahlen und sagt, was zu tun ist")
    func messageNamesBothNumbers() {
        let error = OllamaInstaller.InstallError.notEnoughSpace(
            needed: 3_960_000_000, available: 120_000_000,
            purpose: "das Sprachmodell gemma3:4b"
        )
        let text = error.errorDescription ?? ""
        #expect(text.contains("gemma3:4b"))
        #expect(text.contains("Machen Sie Platz"))
        #expect(text.contains(OllamaInstaller.byteText(120_000_000)))
        #expect(text.contains(OllamaInstaller.byteText(3_960_000_000)))
    }

    @Test("Der Platzbedarf richtet sich am echten Modell aus")
    func requirementFollowsTheActualModel() {
        let small = DependencySetup.requiredPullBytes(for: "gemma3:4b")
        let large = DependencySetup.requiredPullBytes(for: "qwen3:14b")
        // 3,3 GB gegen 9,3 GB laut Katalog – eine Pauschale wäre für das eine
        // zu streng und für das andere zu lax.
        #expect(small < large)
        #expect(small > 3_300_000_000)
        #expect(small < 2 * 3_300_000_000)
        // Unbekanntes Modell: mit dem Standardmodell rechnen, nichts erfinden.
        #expect(
            DependencySetup.requiredPullBytes(for: "gibtesnicht:1b")
            == DependencySetup.requiredPullBytes(for: ModelCatalog.preferredHelper.name)
        )
    }

    @Test("Gefragt wird das Volume, auf dem die Modelle liegen")
    func asksTheVolumeThatHoldsTheModels() {
        if let custom = ProcessInfo.processInfo.environment["OLLAMA_MODELS"], !custom.isEmpty {
            #expect(DependencySetup.modelStoreLocation.path == URL(fileURLWithPath: custom).path)
        } else {
            #expect(DependencySetup.modelStoreLocation.path.hasSuffix(".ollama/models"))
        }
        // Der echte Platz auf diesem Volume muss sich lesen lassen – sonst
        // wäre die ganze Prüfung in der Praxis ein No-op.
        let free = OllamaInstaller.availableBytes(at: DependencySetup.modelStoreLocation)
        #expect(free != nil)
        #expect((free ?? 0) > 0)
    }
}

/// Der teuerste Fehler der Einrichtung ist ein Download, den niemand wollte:
/// `gemma3:4b` sind 3,3 GB. Deshalb wird hier festgehalten, dass eine
/// *gescheiterte* Bestandsabfrage niemals als „keine Modelle vorhanden"
/// durchgeht – nur eine Antwort, die wirklich leer ist, rechtfertigt den Zug.
@Suite("Modellbestand")
struct ModelInventoryTests {

    private func model(_ name: String) -> OllamaModel {
        OllamaModel(
            name: name, sizeBytes: 1, parameterSize: "4B",
            quantization: "Q4_K_M", family: "gemma3", modifiedAt: nil
        )
    }

    private struct Unreachable: Error, LocalizedError {
        var errorDescription: String? { "Verbindung abgelehnt" }
    }

    @Test("Eine dauerhaft gescheiterte Abfrage lädt nichts")
    func failedProbeNeverReportsEmpty() async {
        let attempts = Counter()
        let inventory = await DependencySetup.modelInventory(
            attempts: 3, pause: .milliseconds(1)
        ) {
            attempts.increment()
            throw Unreachable()
        }

        // Entscheidend: NICHT `.empty`. `.empty` wäre der Download.
        #expect(inventory == .unavailable("Verbindung abgelehnt"))
        #expect(inventory.usableModels.isEmpty)
        #expect(attempts.value == 3)
    }

    @Test("Der Dienst darf ein paar Momente brauchen")
    func retriesBridgeAStartingService() async {
        let attempts = Counter()
        let inventory = await DependencySetup.modelInventory(
            attempts: 3, pause: .milliseconds(1)
        ) { [attempts] in
            attempts.increment()
            // Schritt 2 hat den Dienst gerade gestartet: die ersten beiden
            // Abfragen laufen ins Leere, die dritte antwortet.
            if attempts.value < 3 { throw Unreachable() }
            return [self.model("gemma3:12b")]
        }

        #expect(inventory == .usable([model("gemma3:12b")]))
        #expect(attempts.value == 3)
    }

    @Test("Nur eine wirklich leere Antwort rechtfertigt den Download")
    func emptyAnswerIsTheOnlyReasonToPull() async {
        let empty = await DependencySetup.modelInventory(attempts: 1) { [] }
        #expect(empty == .empty)

        // Ein reines Code-Modell zählt nicht als brauchbar – auch das ist ein
        // echtes Leer-Ergebnis und darf laden.
        let onlyUnsuitable = await DependencySetup.modelInventory(attempts: 1) {
            [self.model("qwen2.5-coder:7b")]
        }
        #expect(onlyUnsuitable == .empty)

        let usable = await DependencySetup.modelInventory(attempts: 1) {
            [self.model("qwen2.5-coder:7b"), self.model("gemma3:4b")]
        }
        #expect(usable == .usable([model("gemma3:4b")]))
    }

    /// Zählt Versuche über Aufrufgrenzen hinweg; `inout` geht in einer
    /// `async`-Closure nicht.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }
}
