import Foundation
import Testing
@testable import AlfredHelpCore

@Suite("Ollama-Prozesslebenszyklus", .serialized)
struct OllamaLifecycleTests {
    @Test("Ein bereits erreichbarer Server wird nie übernommen")
    func reachableServerIsNotOwned() async {
        OllamaSupervisor.discardManagedHandlesForTesting()
        ReachableOllamaTransport.reset()
        let client = OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [ReachableOllamaTransport.self]
        )

        #expect(await OllamaSupervisor.ensureRunning(client: client, timeout: .seconds(1)))
        let stopped = await OllamaSupervisor.stopManagedOllama(timeout: .milliseconds(10))
        #expect(!stopped.stoppedAnything)
    }

    @Test("Das Zeitlimit begrenzt auch den ersten Supervisor-Aufruf")
    func firstCallerHasHardWaitLimit() async {
        let slowLaunch = Task<Bool, Never> {
            try? await Task.sleep(for: .seconds(30))
            return true
        }

        let result = await OllamaSupervisorWait.wait(for: slowLaunch, timeout: .milliseconds(100))
        slowLaunch.cancel()

        #expect(result == .timedOut)
    }

    @Test("Abbruch löst einen wartenden Continuation-Aufruf sofort")
    func cancelledWaiterReturnsPromptly() async {
        let slowLaunch = Task<Bool, Never> {
            try? await Task.sleep(for: .seconds(30))
            return true
        }
        let waiter = Task<Bool, Never> {
            await OllamaSupervisorWait.wait(for: slowLaunch, timeout: .seconds(30)) == .cancelled
        }
        let observer = Task<Void, Never> { _ = await waiter.value }

        try? await Task.sleep(for: .milliseconds(20))
        waiter.cancel()
        let returnedPromptly = await TaskTimeout.wait(for: observer, timeout: .seconds(1))
        slowLaunch.cancel()

        #expect(returnedPromptly)
        #expect(await waiter.value)
    }

    @Test("Ein Zeitlimit von null startet nach Shutdown keinen Health-Request")
    func zeroTimeoutNeverFallsBackToSessionDefault() async {
        OllamaSupervisor.discardManagedHandlesForTesting()
        _ = await OllamaSupervisor.stopManagedOllama(timeout: .zero)
        ReachableOllamaTransport.reset()
        let client = OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [ReachableOllamaTransport.self]
        )

        let reachable = await OllamaSupervisor.ensureRunning(client: client, timeout: .zero)

        #expect(!reachable)
        #expect(ReachableOllamaTransport.requestCount == 0)
    }

    @Test("Ein ungültiges Request-Timeout startet keinen URLSession-Request")
    func zeroRequestTimeoutNeverUsesSessionDefault() async {
        ReachableOllamaTransport.reset()
        let client = OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [ReachableOllamaTransport.self]
        )

        #expect(!(await client.isReachable(timeout: 0)))
        #expect(ReachableOllamaTransport.requestCount == 0)
    }

    @Test("Der Health-Check übernimmt das Timeout des Supervisors")
    func healthCheckUsesSupervisorTimeout() async {
        OllamaSupervisor.discardManagedHandlesForTesting()
        ReachableOllamaTransport.reset()
        let client = OllamaClient(
            baseURL: URL(string: "http://127.0.0.1:11434")!,
            transport: [ReachableOllamaTransport.self]
        )

        #expect(await OllamaSupervisor.ensureRunning(client: client, timeout: .seconds(2)))

        let requestTimeout = ReachableOllamaTransport.lastTimeout
        #expect(requestTimeout != nil)
        #expect((requestTimeout ?? 120) <= 2)
        #expect((requestTimeout ?? 0) > 0)
        _ = await OllamaSupervisor.stopManagedOllama(timeout: .milliseconds(10))
    }

    @Test("Der geordnete Stop beendet exakt den gehaltenen Serve-Prozess")
    func asyncStopTerminatesRetainedProcess() async throws {
        OllamaSupervisor.discardManagedHandlesForTesting()
        let process = try sleepingProcess()
        OllamaSupervisor.registerManagedServeForTesting(process)

        let result = await OllamaSupervisor.stopManagedOllama(timeout: .seconds(1))

        #expect(result.signalledServe)
        #expect(await eventually { !process.isRunning })
        let repeated = await OllamaSupervisor.stopManagedOllama(timeout: .milliseconds(10))
        #expect(!repeated.stoppedAnything)
    }

    @Test("Der synchrone Rettungsweg ist idempotent")
    func emergencySignalIsIdempotent() async throws {
        OllamaSupervisor.discardManagedHandlesForTesting()
        let process = try sleepingProcess()
        OllamaSupervisor.registerManagedServeForTesting(process)

        OllamaSupervisor.signalManagedOllamaNow()
        OllamaSupervisor.signalManagedOllamaNow()

        #expect(await eventually { !process.isRunning })
        let result = await OllamaSupervisor.stopManagedOllama(timeout: .milliseconds(10))
        #expect(!result.stoppedAnything)
    }

    @Test("Ein nach Shutdown verspätet registrierter Prozess wird sofort abgewiesen")
    func lateRegistrationCannotLeak() async throws {
        OllamaSupervisor.discardManagedHandlesForTesting()
        OllamaSupervisor.signalManagedOllamaNow()
        let process = try sleepingProcess()

        OllamaSupervisor.registerManagedServeForTesting(process)

        #expect(await eventually { !process.isRunning })
        let result = await OllamaSupervisor.stopManagedOllama(timeout: .milliseconds(10))
        #expect(!result.stoppedAnything)
    }

    @Test("Ollama wird direkt über bekannte Pfade und PATH gesucht")
    func executableLookupUsesPathsWithoutStartingAShell() {
        let found = OllamaSupervisor.resolveExecutableURL(
            knownPaths: ["/missing/ollama"],
            pathEnvironment: "/missing:/tools/ollama/bin",
            isExecutable: { $0 == "/tools/ollama/bin/ollama" }
        )

        #expect(found?.path == "/tools/ollama/bin/ollama")
    }

    @Test("Nur eine neu gestartete Instanz aus dem erwarteten Bundle gehört uns")
    func applicationOwnershipRequiresNewMatchingInstance() {
        let expected = URL(fileURLWithPath: "/Applications/Ollama.app")
        let reference: TimeInterval = 1_000_000

        // Der Normalfall: nichts lief vorher, Bündel passt, Prozess ist jünger
        // als der eigene Aufruf.
        #expect(OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: [], launchedPID: 42,
            requestedBundleURL: expected, launchedBundleURL: expected,
            launchReference: reference, launchedStartTime: reference + 0.5
        ))

        // Dieselbe PID war vorher schon da.
        #expect(!OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: [42], launchedPID: 42,
            requestedBundleURL: expected, launchedBundleURL: expected,
            launchReference: reference, launchedStartTime: reference + 0.5
        ))

        // Ein anderes Bündel.
        #expect(!OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: [], launchedPID: 42,
            requestedBundleURL: expected,
            launchedBundleURL: URL(fileURLWithPath: "/tmp/Fremd.app"),
            launchReference: reference, launchedStartTime: reference + 0.5
        ))
    }

    @Test("Eine Instanz, die älter ist als der eigene Aufruf, gehört dem Nutzer")
    func olderInstanceIsNeverAdopted() {
        let expected = URL(fileURLWithPath: "/Applications/Ollama.app")
        let reference: TimeInterval = 1_000_000

        // Das ist die Lücke, die es vorher gab: `openApplication` hängt sich
        // an eine Instanz, die gerade startete, aber noch nicht registriert
        // war – etwa weil Ollama sich selbst aktualisiert. Die PID ist neu,
        // der Prozess aber älter als der eigene Aufruf.
        #expect(!OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: [], launchedPID: 42,
            requestedBundleURL: expected, launchedBundleURL: expected,
            launchReference: reference, launchedStartTime: reference - 0.001
        ))

        // Ein unlesbarer Startzeitpunkt zählt als „nicht eigen". Das ist die
        // bewusst gewählte Richtung: ein stehengelassenes eigenes Ollama.app
        // ist harmloser als ein fälschlich beendetes fremdes.
        #expect(!OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: [], launchedPID: 42,
            requestedBundleURL: expected, launchedBundleURL: expected,
            launchReference: reference, launchedStartTime: nil
        ))
    }

    @Test("Lief vorher irgendeine Instanz, wird nichts übernommen")
    func anyPreexistingInstanceMakesItTheUsers() {
        let expected = URL(fileURLWithPath: "/Applications/Ollama.app")
        let reference: TimeInterval = 1_000_000

        // Entscheidend: die neu gefundene PID (99) steht NICHT in der
        // Vorab-Aufnahme, und der Prozess ist jünger. Nach dem alten
        // Kriterium wäre er damit „eigen" gewesen. Er ist es nicht: lief
        // vorher eine Instanz, ist das Programm Eigentum des Nutzers, und die
        // neue ist aller Wahrscheinlichkeit nach dessen Selbstaktualisierung.
        #expect(!OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: [42], launchedPID: 99,
            requestedBundleURL: expected, launchedBundleURL: expected,
            launchReference: reference, launchedStartTime: reference + 0.5
        ))
    }

    @Test("Der Zeitbeweis arbeitet mit echten Prozesszeiten")
    func timeProofWorksAgainstRealProcesses() throws {
        // Dass der Vergleich nicht nur in der Theorie geht: der eigene Prozess
        // ist älter als ein Bezugspunkt von jetzt, ein gleich gestartetes Kind
        // ist jünger.
        let own = try #require(ProcessIdentity.current(pid: getpid()))
        let reference = Date().timeIntervalSince1970
        #expect(own.startedAt < reference)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }

        let childIdentity = try #require(ProcessIdentity.current(pid: child.processIdentifier))
        #expect(childIdentity.startedAt >= reference)
    }

    private func sleepingProcess() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    private func eventually(_ condition: @escaping @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

/// Die eigene Waise wiederzuerkennen heißt, einem fremden Prozess ein SIGTERM
/// zu schicken, wenn man sich vertut. Deshalb hängt hier alles am
/// Startzeitpunkt: er macht aus einer wiederverwendbaren PID eine eindeutige
/// Kennung.
@Suite("Prozessidentität und eigene Waise")
struct OllamaOrphanTests {

    @Test("Der eigene Prozess ist über PID und Startzeitpunkt lesbar")
    func readsOwnIdentity() throws {
        let own = try #require(ProcessIdentity.current(pid: getpid()))
        #expect(own.pid == getpid())
        #expect(own.startSeconds > 0)
        #expect(own.isStillAlive)
    }

    @Test("Ein beendeter Prozess lebt nicht mehr")
    func terminatedProcessIsNotAlive() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let identity = try #require(ProcessIdentity.current(pid: process.processIdentifier))
        #expect(identity.isStillAlive)

        process.terminate()
        process.waitUntilExit()
        // Der Kernel gibt den Eintrag erst frei, wenn der Zombie eingesammelt
        // ist; `waitUntilExit` erledigt das.
        #expect(!identity.isStillAlive)
    }

    @Test("Eine wiederverwendete PID wird nicht für die eigene Waise gehalten")
    func recycledPIDIsNotMistakenForOurs() throws {
        let own = try #require(ProcessIdentity.current(pid: getpid()))
        // Dieselbe PID, aber ein Startzeitpunkt, der nicht passt: genau die
        // Lage nach einem Neustart, in der eine PID längst ein fremdes
        // Programm bezeichnet. Ein Signal darf hier NICHT fallen.
        var impostor = own
        impostor.startSeconds += 1
        #expect(!impostor.isStillAlive)

        var microsecondOff = own
        microsecondOff.startMicroseconds += 1
        // Auch eine Mikrosekunde Unterschied reicht – der Vergleich ist exakt
        // und ganzzahlig, nicht „etwa gleich".
        #expect(!microsecondOff.isStillAlive)
    }

    @Test("PID 0 und negative Werte werden gar nicht gefragt")
    func rejectsNonsensePIDs() {
        #expect(ProcessIdentity.current(pid: 0) == nil)
        #expect(ProcessIdentity.current(pid: -1) == nil)
    }

    @Test("Der Vermerk überlebt den Programmstart und nennt den lebenden Prozess")
    func recordSurvivesAndNamesTheLivingProcess() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        let own = try #require(ProcessIdentity.current(pid: getpid()))
        ManagedServeRecord.write(own, to: file)

        #expect(ManagedServeRecord.readLiving(from: file) == own)
    }

    @Test("Ein veralteter Vermerk liefert nichts und wird aufgeräumt")
    func staleRecordIsDiscarded() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }

        let own = try #require(ProcessIdentity.current(pid: getpid()))
        var stale = own
        stale.startSeconds -= 10_000
        ManagedServeRecord.write(stale, to: file)

        #expect(ManagedServeRecord.readLiving(from: file) == nil)
        // Und er wird gleich entfernt, damit die Frage nicht bei jedem Start
        // neu gestellt wird.
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Ohne Vermerk passiert nichts")
    func missingRecordIsHarmless() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlfredHelpTest-gibtesnicht-\(UUID().uuidString).json")
        #expect(ManagedServeRecord.readLiving(from: missing) == nil)
        #expect(ManagedServeRecord.readLiving(from: nil) == nil)
        // Kein Absturz, wenn der Ablageort nicht zu ermitteln war.
        ManagedServeRecord.write(ProcessIdentity(pid: 1, startSeconds: 1, startMicroseconds: 1), to: nil)
        ManagedServeRecord.clear(at: nil)
    }

    @Test("Der Abbau räumt auch die Waise aus dem Ergebnis ab")
    func stopResultCountsTheOrphan() async {
        // `stoppedAnything` muss die Waise mitzählen – sonst meldet der Abbau
        // „nichts gestoppt", obwohl er ein SIGTERM geschickt hat.
        var result = OllamaSupervisor.StopResult()
        #expect(!result.stoppedAnything)
        result.signalledOrphan = true
        #expect(result.stoppedAnything)
    }
}

private final class ReachableOllamaTransport: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recordedTimeout: TimeInterval?
    nonisolated(unsafe) private static var recordedRequestCount = 0

    static var lastTimeout: TimeInterval? { lock.withLock { recordedTimeout } }
    static var requestCount: Int { lock.withLock { recordedRequestCount } }

    static func reset() {
        lock.withLock {
            recordedTimeout = nil
            recordedRequestCount = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock {
            Self.recordedTimeout = request.timeoutInterval
            Self.recordedRequestCount += 1
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"version":"test"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
