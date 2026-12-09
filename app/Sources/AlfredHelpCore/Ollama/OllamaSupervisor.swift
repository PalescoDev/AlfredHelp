import AppKit
import Foundation

/// Starts a local Ollama server and retains only process instances started here.
public struct OllamaSupervisor: Sendable {
    public struct StopResult: Sendable, Equatable {
        public var signalledServe = false
        public var signalledApplication = false
        /// Eine Waise aus einem früheren, nicht geordnet beendeten Lauf wurde
        /// signalisiert.
        public var signalledOrphan = false
        public var stoppedAnything: Bool {
            signalledServe || signalledApplication || signalledOrphan
        }
    }

    public static var applicationPaths: [String] {
        [
            "/Applications/Ollama.app",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/Ollama.app").path
        ]
    }

    private static var searchPaths: [String] {
        applicationPaths.map { "\($0)/Contents/Resources/ollama" } + [
            "/usr/local/bin/ollama", "/opt/homebrew/bin/ollama", "/usr/bin/ollama"
        ]
    }

    private static let handles = ManagedOllamaHandles()
    private static let lifecycle = OllamaLifecycle(handles: handles)

    public static func executableURL() -> URL? {
        resolveExecutableURL(
            knownPaths: searchPaths,
            pathEnvironment: ProcessInfo.processInfo.environment["PATH"]
        ) { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static var isInstalled: Bool { executableURL() != nil }

    public static var applicationURL: URL? {
        applicationPaths
            .first { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    public static var hasApplication: Bool { applicationURL != nil }

    /// Concurrent callers share one launch attempt. A server that answers this
    /// initial probe is considered user-owned and is never adopted.
    @discardableResult
    public static func ensureRunning(
        client: OllamaClient,
        timeout: Duration = .seconds(30)
    ) async -> Bool {
        await lifecycle.ensureRunning(client: client, timeout: timeout)
    }

    /// Gracefully stops only exact app/process handles launched by this process.
    ///
    /// Fünf Sekunden statt zwei. Zwei waren für Ollama.app zu knapp: das
    /// Programm hält Gigabyte im Speicher und muss seine `llama-server`-Kinder
    /// abräumen – dass diese Prozesskette real ist, zeigt ein laufender
    /// `llama-server` als Kind von `/Applications/Ollama.app/Contents/Resources/`.
    /// Wer dort zu früh nachsetzt, zerreißt den Prozessbaum und hinterlässt
    /// einen Serverprozess als Waise, die Port 11434 weiter hält. Der Wert
    /// deckt sich mit dem Spielraum, den der geordnete Abbau in
    /// `main.swift` gewährt.
    @discardableResult
    public static func stopManagedOllama(
        timeout: Duration = .seconds(5)
    ) async -> StopResult {
        await lifecycle.stopManaged(timeout: timeout)
    }

    /// Sucht die eigene Waise aus einem früheren Lauf und nimmt sie in die
    /// Verwaltung, damit der nächste geordnete Abbau sie mitnimmt.
    ///
    /// Beendet wird hier **nichts**: der Dienst läuft, ist erreichbar und wird
    /// gleich gebraucht; ihn abzuschießen, um sofort einen neuen zu starten,
    /// wäre Unruhe ohne Gewinn. Erkannt wird sie über PID **und**
    /// Startzeitpunkt – die PID allein kann längst einem fremden Programm
    /// gehören.
    @discardableResult
    public static func reclaimOrphanedServe() -> Bool {
        handles.reclaimOrphan()
    }

    /// Synchronous, non-waiting rescue path for `applicationWillTerminate`.
    /// Taking the retained handles makes repeated calls idempotent.
    public static func signalManagedOllamaNow() {
        handles.signalAndDiscard()
    }

    public static var isInstalledAnywhere: Bool { hasApplication || isInstalled }

    // MARK: Internal test seams

    static func resolveExecutableURL(
        knownPaths: [String],
        pathEnvironment: String?,
        isExecutable: (String) -> Bool
    ) -> URL? {
        let pathCandidates = (pathEnvironment ?? "")
            .split(separator: ":", omittingEmptySubsequences: true)
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("ollama").path }
        var visited = Set<String>()
        for path in knownPaths + pathCandidates {
            let normalizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
            guard visited.insert(normalizedPath).inserted,
                  isExecutable(normalizedPath) else { continue }
            return URL(fileURLWithPath: normalizedPath)
        }
        return nil
    }

    /// Gehört diese Instanz von Ollama.app wirklich uns?
    ///
    /// „Eigen" hieß hier früher nur „neue PID": War die PID nach
    /// `openApplication` nicht in der Vorab-Aufnahme, galt die Instanz als
    /// selbst gestartet, wurde registriert und beim Beenden von AlfredHelp
    /// terminiert. Einen Beweis, dass der eigene Aufruf den Start *verursacht*
    /// hat, gab es nicht – und zwei Lücken: `runningApplications(withBundleIdentifier:)`
    /// listet eine Anwendung nicht, die gerade startet aber noch nicht
    /// registriert ist, und das Fenster ist so lang, wie `openApplication`
    /// braucht, also Sekunden. Aktualisiert Ollama sich in dieser Zeit selbst
    /// (es beendet sich und startet neu), wurde die vom Updater gestartete
    /// Instanz adoptiert und beim Beenden von AlfredHelp mitgenommen – ein
    /// Programm des Nutzers, das AlfredHelp nichts angeht.
    ///
    /// Drei Bedingungen, alle notwendig:
    ///
    /// 1. **Die Vorab-Aufnahme war leer.** Lief vorher irgendeine Instanz,
    ///    gehört das Programm dem Nutzer – auch wenn die gefundene PID eine
    ///    andere ist.
    /// 2. **Das Bündel ist das angeforderte.**
    /// 3. **Der Prozess ist jünger als der eigene Aufruf.** Das ist der
    ///    Zeitbeweis, der vorher fehlte: der Startzeitpunkt kommt aus
    ///    `sysctl(KERN_PROC_PID)` und muss nach dem Bezugspunkt liegen, der
    ///    unmittelbar vor `openApplication` genommen wurde.
    ///
    /// RICHTUNG DES FEHLERS, bewusst gewählt: Ein strengeres Kriterium
    /// erkennt eher einen eigenen Start *nicht* als eigen. Dann bleibt ein von
    /// AlfredHelp gestartetes Ollama.app nach dem Beenden stehen. Das ist die
    /// harmlosere Richtung – ein stehengelassenes Programm kostet Speicher,
    /// ein fälschlich beendetes fremdes Programm kostet dem Nutzer seine
    /// Arbeit. Lässt sich der Startzeitpunkt nicht lesen, wird deshalb
    /// *nicht* adoptiert.
    static func shouldOwnLaunchedApplication(
        previousPIDs: Set<pid_t>,
        launchedPID: pid_t,
        requestedBundleURL: URL,
        launchedBundleURL: URL?,
        launchReference: TimeInterval,
        launchedStartTime: TimeInterval?
    ) -> Bool {
        guard previousPIDs.isEmpty, !previousPIDs.contains(launchedPID) else { return false }
        guard let launchedBundleURL,
              canonical(requestedBundleURL) == canonical(launchedBundleURL) else { return false }
        guard let launchedStartTime, launchedStartTime >= launchReference else { return false }
        return true
    }

    static func registerManagedServeForTesting(_ process: Process) {
        handles.replaceServe(process)
    }

    static func discardManagedHandlesForTesting() { handles.resetForTesting() }

    private static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}

private actor OllamaLifecycle {
    private let handles: ManagedOllamaHandles
    private var launchTask: Task<Bool, Never>?
    private var launchToken: UUID?

    init(handles: ManagedOllamaHandles) { self.handles = handles }

    func ensureRunning(client: OllamaClient, timeout: Duration) async -> Bool {
        guard handles.mayLaunch else {
            guard let requestTimeout = Self.timeoutSeconds(timeout) else { return false }
            return await client.isReachable(timeout: requestTimeout)
        }
        if let launchTask {
            switch await OllamaSupervisorWait.wait(for: launchTask, timeout: timeout) {
            case .completed(let result): return result
            case .timedOut: return false
            case .cancelled: return false
            }
        }
        let token = UUID()
        let task = Task { [handles] in
            await Self.performEnsureRunning(client: client, timeout: timeout, handles: handles)
        }
        launchTask = task
        launchToken = token
        Task.detached { [weak self] in
            _ = await task.value
            await self?.finishLaunch(token: token)
        }
        switch await OllamaSupervisorWait.wait(for: task, timeout: timeout) {
        case .completed(let result):
            finishLaunch(token: token)
            return result
        case .timedOut:
            task.cancel()
            return false
        case .cancelled:
            task.cancel()
            return false
        }
    }

    private func finishLaunch(token: UUID) {
        guard launchToken == token else { return }
        launchTask = nil
        launchToken = nil
    }

    func stopManaged(timeout: Duration) async -> OllamaSupervisor.StopResult {
        // Close the ownership gate before cancelling the launch. AppKit's open
        // completion itself is not cancellable; should it arrive late, the
        // registry rejects and immediately terminates that exact instance.
        let owned = handles.beginShutdownAndTake()
        launchTask?.cancel()
        launchTask = nil
        launchToken = nil
        var result = OllamaSupervisor.StopResult()
        if let serve = owned.serve, serve.isRunning {
            serve.terminate()
            result.signalledServe = true
        }
        if let application = owned.application, !application.isTerminated {
            application.terminate()
            result.signalledApplication = true
        }

        // Eine Waise aus einem früheren Lauf: SIGTERM über die PID, aber erst
        // nachdem die Identität (PID *und* Startzeitpunkt) unmittelbar davor
        // noch einmal bestätigt wurde. Ohne diese Bestätigung wäre das ein
        // Schuss auf eine wiederverwendete PID.
        if let orphan = owned.orphan, orphan.isStillAlive {
            if kill(orphan.pid, SIGTERM) == 0 {
                result.signalledOrphan = true
                Log.ollama.info("Verwaister eigener ollama serve (pid \(orphan.pid, privacy: .public)) beendet")
            }
        }
        handles.clearOrphanRecord()

        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            let serveDone = owned.serve.map { !$0.isRunning } ?? true
            let appDone = owned.application?.isTerminated ?? true
            if serveDone && appDone { return result }
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Kein `forceTerminate()` mehr. Es stand hier als Nachsetzen nach zwei
        // Sekunden und war die gefährlichere Hälfte des Abbaus: ein hart
        // abgeschossenes Ollama.app lässt seinen Serverprozess als Waise
        // zurück, die Port 11434 weiter hält – beim nächsten Start sieht
        // AlfredHelp dort einen erreichbaren Dienst, hält ihn für fremdes
        // Eigentum, und der Zustand ist von keiner Seite mehr aufräumbar. Ein
        // Ollama, das nach fünf Sekunden noch aufräumt, ist das kleinere Übel
        // als ein zerrissener Prozessbaum; es geht von selbst, nur später.
        // Auch kein `kill(pid)` auf den eigenen Kindprozess: dort gibt es
        // keine Identitätsprüfung wie bei der Waise oben, und zwischen
        // `isRunning` und dem Signal könnte das Kind enden und macOS die PID
        // neu vergeben. SIGTERM ist die stärkste sichere Maßnahme.
        return result
    }

    private static func performEnsureRunning(
        client: OllamaClient,
        timeout: Duration,
        handles: ManagedOllamaHandles
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        guard handles.mayLaunch, !Task.isCancelled else { return false }
        guard let initialTimeout = timeoutSeconds(until: deadline) else { return false }
        if await client.isReachable(timeout: initialTimeout) { return true }

        var launchedApplication = false
        if let application = OllamaSupervisor.applicationURL {
            guard let launchTimeout = duration(until: deadline) else { return false }
            let applicationTask = Task {
                await launchApplication(application, handles: handles)
            }
            switch await OllamaSupervisorWait.wait(for: applicationTask, timeout: launchTimeout) {
            case .completed(let result): launchedApplication = result
            case .timedOut:
                applicationTask.cancel()
                return false
            case .cancelled:
                applicationTask.cancel()
                return false
            }
        }
        guard handles.mayLaunch, !Task.isCancelled else { return false }
        if launchedApplication,
           await waitForServer(
                client: client,
                until: min(deadline, ContinuousClock.now.advanced(by: .seconds(10)))
           ) {
            return true
        }

        guard handles.mayLaunch, !Task.isCancelled else { return false }
        guard let probeTimeout = timeoutSeconds(until: deadline) else { return false }
        if let executable = OllamaSupervisor.executableURL(),
           await !client.isReachable(timeout: probeTimeout) {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["serve"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                guard try handles.runAndReplaceServe(process) else {
                    // Either shutdown won the race, or an earlier managed serve
                    // is still alive. Never overwrite and lose that exact handle.
                    return await waitForServer(client: client, until: deadline)
                }
                Log.ollama.info("Started managed ollama serve (pid \(process.processIdentifier, privacy: .public))")
            } catch {
                Log.ollama.error("Could not start server: \(String(describing: error), privacy: .public)")
                return launchedApplication
                    ? await waitForServer(client: client, until: deadline)
                    : false
            }
        } else if !launchedApplication {
            return false
        }
        return await waitForServer(client: client, until: deadline)
    }

    @MainActor
    private static func openApplication(
        _ application: URL,
        previousPIDs: Set<pid_t>,
        launchReference: TimeInterval
    ) async -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        let race = ApplicationOpenRace()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.install(continuation)
                guard !Task.isCancelled else {
                    race.finish(nil)
                    return
                }
                NSWorkspace.shared.openApplication(at: application, configuration: configuration) { app, error in
                    if let error {
                        Log.ollama.error("Could not launch Ollama.app: \(error.localizedDescription, privacy: .public)")
                    }
                    let accepted = race.finish(app)
                    if !accepted, let app,
                       OllamaSupervisor.shouldOwnLaunchedApplication(
                           previousPIDs: previousPIDs,
                           launchedPID: app.processIdentifier,
                           requestedBundleURL: application,
                           launchedBundleURL: app.bundleURL,
                           launchReference: launchReference,
                           launchedStartTime: ProcessIdentity
                               .current(pid: app.processIdentifier)?.startedAt
                       ), !app.isTerminated {
                        // The caller timed out or was cancelled while LaunchServices
                        // was opening the app. Do not leave behind an instance this
                        // launch attempt would otherwise have registered as managed.
                        app.terminate()
                    }
                }
            }
        } onCancel: {
            race.finish(nil)
        }
    }

    private static func launchApplication(
        _ application: URL,
        handles: ManagedOllamaHandles
    ) async -> Bool {
        guard let identifier = Bundle(url: application)?.bundleIdentifier else {
            Log.ollama.error("Ollama.app has no bundle identifier")
            return false
        }
        let previousApplications = await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        }
        let previousPIDs = Set(previousApplications.map(\.processIdentifier))
        // Bezugspunkt für den Zeitbeweis, unmittelbar vor dem Start genommen:
        // was vorher schon lief, kann dieser Aufruf nicht verursacht haben.
        let launchReference = Date().timeIntervalSince1970
        guard let running = await openApplication(
            application, previousPIDs: previousPIDs, launchReference: launchReference
        ) else { return false }
        let owns = OllamaSupervisor.shouldOwnLaunchedApplication(
            previousPIDs: previousPIDs,
            launchedPID: running.processIdentifier,
            requestedBundleURL: application,
            launchedBundleURL: running.bundleURL,
            launchReference: launchReference,
            launchedStartTime: ProcessIdentity
                .current(pid: running.processIdentifier)?.startedAt
        )
        guard !Task.isCancelled else {
            if owns, !running.isTerminated { running.terminate() }
            return false
        }
        if owns {
            if handles.replaceApplication(running) {
                Log.ollama.info("Launched managed Ollama.app (pid \(running.processIdentifier, privacy: .public))")
            } else {
                Log.ollama.info("Terminated Ollama.app that completed launch during shutdown")
            }
        } else {
            Log.ollama.info("Opened an existing Ollama.app without adopting it")
        }
        return true
    }

    private static func waitForServer(
        client: OllamaClient,
        until deadline: ContinuousClock.Instant
    ) async -> Bool {
        while ContinuousClock.now < deadline {
            guard !Task.isCancelled else { return false }
            guard let remaining = timeoutSeconds(until: deadline) else { return false }
            if await client.isReachable(timeout: remaining) { return true }
            do {
                try await Task.sleep(for: .milliseconds(400))
            } catch {
                return false
            }
        }
        return false
    }

    private static func timeoutSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval? {
        timeoutSeconds(ContinuousClock.now.duration(to: deadline))
    }

    private static func duration(until deadline: ContinuousClock.Instant) -> Duration? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        return remaining > .zero ? remaining : nil
    }

    private static func timeoutSeconds(_ duration: Duration) -> TimeInterval? {
        let components = duration.components
        let seconds = Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
        guard seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

}

enum OllamaLaunchWaitResult: Sendable, Equatable {
    case completed(Bool)
    case timedOut
    case cancelled
}

enum OllamaSupervisorWait {
    static func wait(
        for task: Task<Bool, Never>,
        timeout: Duration
    ) async -> OllamaLaunchWaitResult {
        guard timeout > .zero else { return .timedOut }
        let race = LaunchWaitRace()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.install(continuation)
                guard !Task.isCancelled else {
                    race.finish(.cancelled)
                    return
                }
                Task.detached {
                    race.finish(.completed(await task.value))
                }
                let timer = Task.detached {
                    do {
                        try await Task.sleep(for: timeout)
                        race.finish(.timedOut)
                    } catch {
                        // The launch completed or the waiter was cancelled first.
                    }
                }
                race.setTimer(timer)
            }
        } onCancel: {
            race.finish(.cancelled)
        }
    }
}

private final class LaunchWaitRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<OllamaLaunchWaitResult, Never>?
    private var timer: Task<Void, Never>?
    private var pendingResult: OllamaLaunchWaitResult?
    private var isFinished = false

    func install(_ continuation: CheckedContinuation<OllamaLaunchWaitResult, Never>) {
        let pending = lock.withLock { () -> OllamaLaunchWaitResult? in
            if isFinished {
                let result = pendingResult ?? .cancelled
                pendingResult = nil
                return result
            }
            if let pendingResult {
                self.pendingResult = nil
                isFinished = true
                return pendingResult
            }
            self.continuation = continuation
            return nil
        }
        if let pending { continuation.resume(returning: pending) }
    }

    func setTimer(_ timer: Task<Void, Never>) {
        let cancelImmediately = lock.withLock { () -> Bool in
            guard !isFinished else { return true }
            self.timer = timer
            return false
        }
        if cancelImmediately { timer.cancel() }
    }

    func finish(_ result: OllamaLaunchWaitResult) {
        let (pending, timer) = lock.withLock {
            () -> (CheckedContinuation<OllamaLaunchWaitResult, Never>?, Task<Void, Never>?) in
            guard !isFinished else { return (nil, nil) }
            let pending = continuation
            isFinished = true
            if pending == nil {
                pendingResult = result
            } else {
                continuation = nil
            }
            let timer = self.timer
            self.timer = nil
            return (pending, timer)
        }
        timer?.cancel()
        pending?.resume(returning: result)
    }
}

/// Makes the non-cancellable LaunchServices callback return promptly when its
/// caller is cancelled. A late callback can still clean up a newly opened app.
private final class ApplicationOpenRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NSRunningApplication?, Never>?
    private var pendingApplication: NSRunningApplication?
    private var isFinished = false

    func install(_ continuation: CheckedContinuation<NSRunningApplication?, Never>) {
        let result = lock.withLock { () -> (Bool, NSRunningApplication?) in
            guard !isFinished else { return (true, pendingApplication) }
            self.continuation = continuation
            return (false, nil)
        }
        if result.0 { continuation.resume(returning: result.1) }
    }

    @discardableResult
    func finish(_ application: NSRunningApplication?) -> Bool {
        let (continuation, accepted) = lock.withLock {
            () -> (CheckedContinuation<NSRunningApplication?, Never>?, Bool) in
            guard !isFinished else { return (nil, false) }
            isFinished = true
            guard let continuation else {
                pendingApplication = application
                return (nil, true)
            }
            self.continuation = nil
            return (continuation, true)
        }
        continuation?.resume(returning: application)
        return accepted
    }
}

private final class ManagedOllamaHandles: @unchecked Sendable {
    struct Snapshot {
        var serve: Process?
        var application: NSRunningApplication?
        /// Eigener `ollama serve` aus einem früheren, nicht geordnet
        /// beendeten Lauf. Kein `Process`-Handle – dieser Prozess ist nicht
        /// unser Kind –, sondern nur seine nachgeprüfte Identität.
        var orphan: ProcessIdentity?
    }

    private let lock = NSLock()
    private var serve: Process?
    private var application: NSRunningApplication?
    private var orphan: ProcessIdentity?
    private var isShuttingDown = false
    private var didReclaim = false

    /// Wo der Vermerk über den eigenen Serverprozess liegt.
    private let recordURL = ManagedServeRecord.fileURL()

    var mayLaunch: Bool { lock.withLock { !isShuttingDown } }

    /// Testing seam for an already-running process. Production starts use
    /// `runAndReplaceServe`, which closes the run/register gap atomically.
    func replaceServe(_ process: Process) {
        let accepted = lock.withLock {
            guard !isShuttingDown else { return false }
            serve = process
            return true
        }
        if !accepted, process.isRunning { process.terminate() }
    }

    /// Holds the lock across `run()`: shutdown can observe either no process at
    /// all or a retained running process, never the unsafe state in between.
    func runAndReplaceServe(_ process: Process) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isShuttingDown else { return false }
        if let serve, serve.isRunning { return false }
        serve = nil
        try process.run()
        serve = process
        // Der Vermerk entsteht, solange die Sperre noch gehalten wird: nur so
        // kann ein später gestarteter Lauf nicht einen Vermerk sehen, zu dem
        // es noch keinen laufenden Prozess gibt. Geht AlfredHelp danach
        // ungeordnet (SIGKILL, Absturz), ist er die einzige Spur zur eigenen
        // Waise.
        if let identity = ProcessIdentity.current(pid: process.processIdentifier) {
            ManagedServeRecord.write(identity, to: recordURL)
        }
        return true
    }

    /// Nimmt die eigene Waise aus einem früheren Lauf in die Verwaltung.
    func reclaimOrphan() -> Bool {
        let identity = lock.withLock { () -> ProcessIdentity? in
            guard !isShuttingDown, !didReclaim else { return nil }
            didReclaim = true
            // Liegt ein eigener, lebender Serve-Prozess vor, ist nichts zu
            // adoptieren – der Vermerk gehört dann zu ihm.
            if let serve, serve.isRunning { return nil }
            guard let identity = ManagedServeRecord.readLiving(from: recordURL) else {
                return nil
            }
            orphan = identity
            return identity
        }
        guard let identity else { return false }
        Log.ollama.info("Eigener ollama serve aus einem früheren Lauf wiedererkannt (pid \(identity.pid, privacy: .public))")
        return true
    }

    func clearOrphanRecord() {
        ManagedServeRecord.clear(at: recordURL)
    }

    @discardableResult
    func replaceApplication(_ app: NSRunningApplication) -> Bool {
        let accepted = lock.withLock {
            guard !isShuttingDown else { return false }
            application = app
            return true
        }
        if !accepted, !app.isTerminated { app.terminate() }
        return accepted
    }

    func take() -> Snapshot {
        lock.withLock {
            let snapshot = Snapshot(serve: serve, application: application, orphan: orphan)
            serve = nil
            application = nil
            orphan = nil
            return snapshot
        }
    }

    func signalAndDiscard() {
        let owned = beginShutdownAndTake()
        if let serve = owned.serve, serve.isRunning { serve.terminate() }
        if let application = owned.application, !application.isTerminated { application.terminate() }
        // Auch auf dem Rettungsweg: Identität erst bestätigen, dann signalisieren.
        if let orphan = owned.orphan, orphan.isStillAlive { _ = kill(orphan.pid, SIGTERM) }
        // Der Vermerk geht zuletzt – hat dieser Weg nicht mehr gegriffen,
        // findet der nächste Start die Waise über ihn wieder.
        ManagedServeRecord.clear(at: recordURL)
    }

    func beginShutdownAndTake() -> Snapshot {
        lock.withLock {
            isShuttingDown = true
            let snapshot = Snapshot(serve: serve, application: application, orphan: orphan)
            serve = nil
            application = nil
            orphan = nil
            return snapshot
        }
    }

    func resetForTesting() {
        lock.withLock {
            serve = nil
            application = nil
            orphan = nil
            isShuttingDown = false
            didReclaim = false
        }
    }
}
