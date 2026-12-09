import Foundation
import os
import CoreAudio
import AudioToolbox
import AVFoundation

/// Captures **everything the Mac plays back**, regardless of which application
/// produced it, using a Core Audio process tap.
///
/// Why a process tap and not ScreenCaptureKit: the tap needs no screen
/// recording permission, carries no video pipeline, adds well under a
/// millisecond of latency and costs a fraction of the CPU. The tap is created
/// unmuted, so the user keeps hearing their call normally.
///
/// ## The part that is not in the usual recipe
///
/// The aggregate device carrying the tap only starts when the real output
/// device's audio engine is already running. Measured on this machine's USB DAC
/// with `--audio-diagnose`: building the aggregate while nothing plays makes
/// Core Audio tear the I/O workloop down again ~95 ms after `AudioDeviceStart`
/// returned `noErr`, and it never recovers on its own — not even once playback
/// starts later. Building the identical aggregate *while* audio plays captures
/// immediately (peak 0.86 on a test tone).
///
/// A tap-only aggregate without the output device is not the answer either: it
/// runs reliably but delivers pure silence.
///
/// So this class does not build once and hope. It watches
/// `kAudioDevicePropertyDeviceIsRunningSomewhere` on the output device and
/// (re)builds whenever playback is live but capture is not. All of that happens
/// on a private serial queue — rebuilding aggregate devices from the main thread
/// deadlocks the HAL.
/// Die Zähler, die der Audio-Thread fortschreibt.
///
/// Eigene Sperre, nicht das `NSLock` der Klasse: dasselbe Lock nehmen
/// `build()`, `teardown()` und `ensureCapturing()` auf `controlQueue` sowie der
/// `diagnostics`-Getter aus der Oberfläche, und `NSLock` ist ein
/// `pthread_mutex` OHNE Prioritätsvererbung. Der SDK-Header zu
/// `AudioDeviceCreateIOProcIDWithBlock` sagt ausdrücklich: „All IOBlocks are
/// dispatched **synchronously**." Der Echtzeit-Thread der HAL wartet also, bis
/// der Block fertig ist; `ioQueue` entschärft das nicht, sie verlagert die
/// Arbeit nur auf einen Thread ohne Echtzeitpriorität, auf den der
/// Echtzeitthread blockierend wartet. Jedes Lock ohne Prioritätsvererbung ist
/// dort eine Prioritätsumkehr in Reichweite.
///
/// `OSAllocatedUnfairLock` kennt Prioritätsvererbung, und sie wird nur von
/// genau diesen drei Zahlen genommen.
final class TapCounters: Sendable {
    struct Snapshot: Sendable, Equatable {
        var callbacks = 0
        var frames = 0
        var lastFrameAt: Double = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    func noteCallback() {
        state.withLock { $0.callbacks += 1 }
    }

    func note(frames count: Int, at timestamp: Double) {
        state.withLock {
            $0.frames += count
            $0.lastFrameAt = timestamp
        }
    }

    /// Setzt nur den Zeitstempel. `ensureCapturing()` gibt einem frischen
    /// Aufbau damit Zeit zum Anlaufen, bevor er als stumm gilt.
    func touch(at timestamp: Double) {
        state.withLock { $0.lastFrameAt = timestamp }
    }

    func reset() {
        state.withLock { $0 = Snapshot() }
    }

    var snapshot: Snapshot { state.withLock { $0 } }
}

/// Alles, was der IO-Block braucht: beim Aufbau festgelegt, danach nur gelesen.
///
/// Vorher las der Block Format und Abnehmer bei JEDEM Puffer unter dem `NSLock`
/// der Klasse (50 Callbacks/s). Jetzt fängt er diese Box ein – so macht es
/// `SessionCoordinator.bringUp()` beim Erkenner schon – und nimmt von der
/// Klasse keine Sperre mehr, auch kein `self` mehr.
///
/// `@unchecked Sendable` wegen `AVAudioFormat`: nicht als `Sendable` erklärt,
/// hier aber nach dem Aufbau unveränderlich – dieselbe Zusicherung wie bei
/// `AudioChunk`.
final class TapDelivery: @unchecked Sendable {
    private let format: AVAudioFormat
    private let callback: @Sendable (AudioChunk) -> Void
    private let counters: TapCounters

    init(
        format: AVAudioFormat,
        counters: TapCounters,
        callback: @escaping @Sendable (AudioChunk) -> Void
    ) {
        self.format = format
        self.counters = counters
        self.callback = callback
    }

    /// Läuft auf dem IO-Block, also faktisch auf dem Echtzeitpfad.
    ///
    /// Was hier NICHT aufgelöst ist: `AVAudioPCMBuffer(pcmFormat:frameCapacity:)`
    /// in `AudioMixdown.mixToMono` legt pro Puffer ein Objekt an, also `malloc`
    /// (gemessen 2,963 µs für 1024 Rahmen, 3,955 µs für 4800 – der Durchschnitt
    /// ist harmlos, es fehlt die obere Schranke), und `callback` nimmt
    /// anschließend über `SourceTranscriber.feed` und
    /// `SessionCoordinator.noteLevel` weiter Sperren. Das aufzulösen heißt
    /// Ringpuffer, also Pufferverwaltung, Zeitstempelbildung und
    /// Überlastbehandlung verschieben – zu viel Risiko für einen Pfad, der auf
    /// diesem Rechner ohnehin nicht die Vorgabe ist.
    func handle(
        _ bufferList: UnsafePointer<AudioBufferList>,
        timestamp: UnsafePointer<AudioTimeStamp>
    ) {
        counters.noteCallback()

        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard list.count > 0 else { return }

        // Die Zusammenführung steht in `AudioMixdown` – dieselbe Rechnung
        // benutzt `ScreenCaptureAudio`.
        guard let output = AudioMixdown.mixToMono(list, into: format) else { return }
        counters.note(frames: Int(output.frameLength), at: Clock.now())

        let time = AVAudioTime(
            hostTime: timestamp.pointee.mHostTime,
            sampleTime: AVAudioFramePosition(timestamp.pointee.mSampleTime),
            atRate: format.sampleRate
        )
        callback(AudioChunk(source: .system, buffer: output, time: time, peak: output.peakAmplitude))
    }
}

public final class SystemAudioTap: SystemAudioCapturing, @unchecked Sendable {

    public let source: AudioSourceKind = .system

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "de.alfredhelp.systemtap.io", qos: .userInitiated)
    private let controlQueue = DispatchQueue(label: "de.alfredhelp.systemtap.control")

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var tapFormat: AVAudioFormat?
    private var monoFormat: AVAudioFormat?
    private var handler: (@Sendable (AudioChunk) -> Void)?
    private var isRunning = false

    private var defaultDeviceListener: AudioPropertyListener?
    private var engineListener: AudioPropertyListener?
    private var watchdog: DispatchSourceTimer?
    private var observedOutputDevice = AudioObjectID(kAudioObjectUnknown)
    private var lastBuildAttempt: Double = 0
    private var buildCount = 0
    /// Zählt nur echte Aufbaufehler – nicht die bewussten Nichtaufbauten bei
    /// Stille. Sonst würde aus „niemand spricht" eine abgebrochene Sitzung.
    private var failedBuildAttempts = 0
    /// Stand der gelieferten Rahmen beim letzten Aufbau. `lastFrameAt` allein
    /// taugt nicht als Erfolgsnachweis: `ensureCapturing()` setzt es nach einem
    /// Aufbau vorsorglich auf jetzt, damit ein frischer Tap Zeit zum Anlaufen
    /// bekommt.
    private var framesAtLastBuild = 0
    /// Letzter abgeschickter Hinweistext, gegen Wiederholungen.
    private var lastStatusMessage: String?

    /// Unveränderliche Referenz, damit der IO-Block und der
    /// `diagnostics`-Getter sie ohne das `NSLock` der Klasse erreichen.
    private let counters = TapCounters()

    /// Called when capture came up or had to be rebuilt. Never on the audio thread.
    public var onStatusChange: (@Sendable (String) -> Void)?
    /// Der Wiederaufbau ist erschöpft; die Sitzung muss enden.
    public var onCaptureFailure: (@Sendable (String) -> Void)?

    /// Wie viele Aufbauversuche in Folge scheitern dürfen, bevor aufgegeben
    /// wird. Mit der Abkühlung von 3 s sind das rund 9 s Versuchen – lang
    /// genug für ein Gerät, das gerade umgesteckt wird, kurz genug, dass eine
    /// verweigerte Freigabe nicht in einen Dauerlauf mündet.
    private static let maximumBuildAttempts = 3

    public init() {}

    public var captureFormat: AVAudioFormat? {
        lock.withLock { monoFormat }
    }

    /// Name of the output device currently being tapped, for the UI.
    public var tappedDeviceName: String {
        guard let deviceID = try? AudioObject.defaultOutputDeviceID,
              deviceID != AudioObjectID(kAudioObjectUnknown) else { return "—" }
        return AudioObject.deviceName(deviceID)
    }

    /// Snapshot of what the audio callback has actually seen so far.
    public struct Diagnostics: Sendable {
        public var callbacks: Int
        public var deliveredFrames: Int
        public var inputChannels: Int
        public var sampleRate: Double
        /// Whether Core Audio reports our aggregate as actually running.
        public var deviceIsRunning: Bool
        /// Whether any process is currently playing through the output device.
        public var outputEngineRunning: Bool
        /// How often the capture chain had to be built.
        public var buildCount: Int
    }

    /// Direkt aus den Zählern, nicht über `diagnostics`: dort hängen drei
    /// HAL-Abfragen dran, und der Freigabe-Wächter braucht nur diese Zahl.
    public var deliveredFrameCount: Int { counters.snapshot.frames }

    /// Dasselbe, was `ensureCapturing()` als Aufbaubedingung benutzt – und
    /// damit das Einzige, was „keine Rahmen" hier überhaupt deutbar macht.
    public var outputIsPlaying: Bool { Self.outputEngineIsRunning() }

    public var diagnostics: Diagnostics {
        let seen = counters.snapshot
        let (rate, aggregate, builds) = lock.withLock {
            (monoFormat?.sampleRate ?? 0, aggregateID, buildCount)
        }
        let channels = aggregate == AudioObjectID(kAudioObjectUnknown)
            ? 0
            : AudioObject.channelCount(aggregate, scope: kAudioObjectPropertyScopeInput)
        return Diagnostics(
            callbacks: seen.callbacks,
            deliveredFrames: seen.frames,
            inputChannels: channels,
            sampleRate: rate,
            deviceIsRunning: Self.isRunning(device: aggregate),
            outputEngineRunning: Self.outputEngineIsRunning(),
            buildCount: builds
        )
    }

    // MARK: - Lifecycle

    public func start(onChunk: @escaping @Sendable (AudioChunk) -> Void) throws {
        let alreadyRunning: Bool = lock.withLock {
            if isRunning { return true }
            handler = onChunk
            isRunning = true
            buildCount = 0
            failedBuildAttempts = 0
            framesAtLastBuild = 0
            lastStatusMessage = nil
            return false
        }
        guard !alreadyRunning else { return }
        counters.reset()

        installDefaultDeviceListener()
        controlQueue.async { [weak self] in
            guard let self else { return }
            observeOutputEngine()
            ensureCapturing()
        }
        startWatchdog()
    }

    public func stop() {
        let staleWatchdog: DispatchSourceTimer? = lock.withLock {
            isRunning = false
            handler = nil
            defaultDeviceListener = nil
            engineListener = nil
            let timer = watchdog
            watchdog = nil
            return timer
        }
        // `cancel()` bewusst AUSSERHALB der Sperre: der Handler des Zeitgebers
        // läuft auf `controlQueue` und nimmt dort über `ensureCapturing()`
        // dasselbe `lock`. Ein Abbruch unter der Sperre könnte genau darauf
        // treffen.
        staleWatchdog?.cancel()
        controlQueue.sync { teardown() }
    }

    // MARK: - Supervision

    /// Rebuilds capture whenever playback is live but no samples are arriving.
    /// Runs on `controlQueue` only.
    ///
    /// Supervision keys off actually delivered frames, not off
    /// `kAudioDevicePropertyDeviceIsRunning`. That flag stays `0` for a moment
    /// after a successful `AudioDeviceStart`, and tearing the aggregate down on
    /// it produces an endless rebuild loop that never captures anything.
    private func ensureCapturing() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        let seen = counters.snapshot
        let (running, aggregate, framesAtBuild) = lock.withLock {
            (isRunning, aggregateID, framesAtLastBuild)
        }
        guard running else { return }

        let now = Clock.now()
        let framesSeen = seen.lastFrameAt
        let haveAggregate = aggregate != AudioObjectID(kAudioObjectUnknown)

        // Samples arrived recently – nothing to do.
        if haveAggregate && now - framesSeen < Self.staleAfterSeconds {
            // Ein Aufbau, der wirklich Rahmen geliefert hat, löscht die
            // Fehlversuche. Nur so zählt der Zähler eine Folge von
            // Fehlschlägen und nicht die Summe aller Aufbauten einer langen
            // Sitzung.
            if seen.frames > framesAtBuild { lock.withLock { failedBuildAttempts = 0 } }
            return
        }

        guard Self.outputEngineIsRunning() else {
            // Nothing is playing, so there is nothing to capture. Release the
            // aggregate and let the audio hardware idle down.
            if haveAggregate { teardown() }
            return
        }

        // Give a fresh build time to spin up before judging it.
        guard now - lastBuildAttempt > Self.rebuildCooldownSeconds else { return }
        lastBuildAttempt = now

        teardown()
        do {
            try build()
            counters.touch(at: Clock.now())
            let builds = lock.withLock { buildCount }
            Log.audio.info("System tap built (attempt \(builds, privacy: .public))")
            if builds > 1 {
                report(status: "Systemton erkannt – Aufnahme läuft auf „\(tappedDeviceName)“.")
            }
        } catch {
            Log.audio.error("Tap build failed: \(String(describing: error), privacy: .public)")
            let attempts = lock.withLock { () -> Int in
                failedBuildAttempts += 1
                return failedBuildAttempts
            }
            guard attempts >= Self.maximumBuildAttempts else {
                report(status: "Systemaudio konnte nicht gestartet werden: \(statusMessage(for: error))")
                return
            }
            giveUp(after: error, attempts: attempts)
        }
    }

    /// Beendet die Erfassung endgültig, nachdem der Wiederaufbau erschöpft ist.
    ///
    /// `stop()` darf hier NICHT aufgerufen werden: es nimmt
    /// `controlQueue.sync`, und diese Methode läuft schon auf `controlQueue` –
    /// das wäre ein Selbstblock. Stattdessen derselbe Abbau von Hand.
    private func giveUp(after error: Error, attempts: Int) {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        Log.audio.error(
            "Tap build failed \(attempts, privacy: .public) times in a row – giving up"
        )
        let staleWatchdog: DispatchSourceTimer? = lock.withLock {
            isRunning = false
            handler = nil
            defaultDeviceListener = nil
            engineListener = nil
            let timer = watchdog
            watchdog = nil
            return timer
        }
        staleWatchdog?.cancel()
        teardown()
        let message = "Systemton-Erfassung wurde beendet. Bitte Sitzung neu starten. "
            + statusMessage(for: error)
        report(status: message)
        onCaptureFailure?(message)
    }

    /// Schickt einen Hinweis nur, wenn er nicht schon der letzte war.
    ///
    /// Der Wachhund tickt jede Sekunde, die Abkühlung erlaubt alle 3 s einen
    /// Versuch, und `SessionCoordinator.makeSystemCapture` verdrahtet
    /// `onStatusChange` ungefiltert auf `emit(.notice(…))`: ohne diesen
    /// Vergleich stand derselbe Satz 20-mal pro Minute in der Oberfläche.
    private func report(status message: String) {
        let changed = lock.withLock { () -> Bool in
            guard lastStatusMessage != message else { return false }
            lastStatusMessage = message
            return true
        }
        guard changed else { return }
        onStatusChange?(message)
    }

    /// `kAudioHardwareIllegalOperationError` also covers HAL/configuration
    /// failures. It does not prove that AudioCapture permission was denied.
    /// Keep that generic failure from being shown as a privacy denial.
    private func statusMessage(for error: Error) -> String {
        guard let captureError = error as? AudioCaptureError,
              case .tapCreationFailed(let status) = captureError,
              status == kAudioHardwareIllegalOperationError else {
            return error.localizedDescription
        }
        return "Core Audio konnte den Systemaudio-Tap nicht erstellen (\(AudioObject.Error.describe(status)))."
    }

    /// How long capture may go quiet before it counts as broken. Comfortably
    /// above the time a fresh aggregate needs to produce its first buffer.
    private static let staleAfterSeconds = 2.0
    private static let rebuildCooldownSeconds = 3.0

    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + 1.5, repeating: 1.0)
        timer.setEventHandler { [weak self] in self?.ensureCapturing() }
        timer.resume()
        // `watchdog` steht unter derselben Sperre wie jedes andere geteilte
        // Feld. Ohne sie gaben überlappende `start()`/`stop()` denselben
        // `DispatchSourceTimer` zweimal frei; ein `stop()`, das zwischen
        // Anlage und Einhängen fiel, hätte ihn gar nicht abgebrochen.
        let (staleWatchdog, accepted): (DispatchSourceTimer?, Bool) = lock.withLock {
            guard isRunning else { return (nil, false) }
            let previous = watchdog
            watchdog = timer
            return (previous, true)
        }
        staleWatchdog?.cancel()
        if !accepted { timer.cancel() }
    }

    /// Listens for the output device starting or stopping playback.
    private func observeOutputEngine() {
        dispatchPrecondition(condition: .onQueue(controlQueue))
        guard let deviceID = try? AudioObject.defaultOutputDeviceID,
              deviceID != AudioObjectID(kAudioObjectUnknown) else { return }
        let hasListener = lock.withLock { engineListener != nil }
        guard deviceID != observedOutputDevice || !hasListener else { return }
        observedOutputDevice = deviceID

        let listener = try? AudioPropertyListener(
            objectID: deviceID,
            address: AudioObject.address(kAudioDevicePropertyDeviceIsRunningSomewhere),
            queue: controlQueue
        ) { [weak self] in
            self?.ensureCapturing()
        }
        lock.withLock { engineListener = listener }
    }

    private func installDefaultDeviceListener() {
        let listener = try? AudioPropertyListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            address: AudioObject.address(kAudioHardwarePropertyDefaultOutputDevice),
            queue: controlQueue
        ) { [weak self] in
            guard let self else { return }
            // The aggregate references the old device by UID – it has to go.
            teardown()
            observeOutputEngine()
            ensureCapturing()
        }
        lock.withLock { defaultDeviceListener = listener }
    }

    private static func isRunning(device: AudioObjectID) -> Bool {
        guard device != AudioObjectID(kAudioObjectUnknown) else { return false }
        let value: UInt32 = (try? AudioObject.value(
            device,
            AudioObject.address(kAudioDevicePropertyDeviceIsRunning),
            defaultValue: UInt32(0),
            operation: "read device running"
        )) ?? 0
        return value != 0
    }

    private static func outputEngineIsRunning() -> Bool {
        guard let deviceID = try? AudioObject.defaultOutputDeviceID,
              deviceID != AudioObjectID(kAudioObjectUnknown) else { return false }
        let value: UInt32 = (try? AudioObject.value(
            deviceID,
            AudioObject.address(kAudioDevicePropertyDeviceIsRunningSomewhere),
            defaultValue: UInt32(0),
            operation: "read device running somewhere"
        )) ?? 0
        return value != 0
    }

    // MARK: - Build / teardown

    private func build() throws {
        dispatchPrecondition(condition: .onQueue(controlQueue))

        let outputDeviceID = (try? AudioObject.defaultOutputDeviceID) ?? AudioObjectID(kAudioObjectUnknown)
        guard outputDeviceID != AudioObjectID(kAudioObjectUnknown),
              let outputUID = try? AudioObject.deviceUID(outputDeviceID) else {
            throw AudioCaptureError.aggregateDeviceFailed(kAudioHardwareBadDeviceError)
        }

        // A mono mixdown of every process. Speech recognition wants mono anyway,
        // so mixing down here halves everything downstream.
        //
        // Der eigene Prozess wird ausgenommen – das Gegenstück zu
        // `excludesCurrentProcessAudio` in `ScreenCaptureAudio`: sobald
        // AlfredHelp Antworten vorliest, nähme ein globaler Tap die eigene
        // Ausgabe wieder auf und schickte die Erkennung in eine Rückkopplung.
        // Core Audio kennt Prozesse nur als `AudioObjectID`; existiert für uns
        // noch keine (der Prozess hat nie Ton ausgegeben), bleibt die Liste
        // leer – auszunehmen ist dann ohnehin nichts.
        let ownProcess = (try? AudioObject.processObject(forPID: getpid()))
            ?? AudioObjectID(kAudioObjectUnknown)
        let excludedProcesses = ownProcess == AudioObjectID(kAudioObjectUnknown)
            ? []
            : [ownProcess]
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: excludedProcesses)
        description.name = "AlfredHelp Systemaudio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw AudioCaptureError.tapCreationFailed(tapStatus)
        }

        let tapUID: String
        let asbd: AudioStreamBasicDescription
        do {
            tapUID = try AudioObject.string(
                newTapID, AudioObject.address(kAudioTapPropertyUID), operation: "read tap UID"
            )
            asbd = try AudioObject.value(
                newTapID,
                AudioObject.address(kAudioTapPropertyFormat),
                defaultValue: AudioStreamBasicDescription(),
                operation: "read tap format"
            )
        } catch {
            AudioHardwareDestroyProcessTap(newTapID)
            throw error
        }

        var mutableASBD = asbd
        // The mixdown maths below reads the buffers as 32-bit float, so verify
        // rather than assume.
        guard let format = AVAudioFormat(streamDescription: &mutableASBD),
              format.sampleRate > 0,
              format.commonFormat == .pcmFormatFloat32,
              let mono = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: format.sampleRate,
                channels: 1,
                interleaved: false
              ) else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw AudioCaptureError.unsupportedTapFormat
        }

        // The output device has to be part of the aggregate; a tap-only
        // aggregate starts happily but delivers pure silence.
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AlfredHelp Aufnahme",
            kAudioAggregateDeviceUIDKey: "de.alfredhelp.aggregate.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]
            ]
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary, &newAggregateID
        )
        guard aggregateStatus == noErr, newAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw AudioCaptureError.aggregateDeviceFailed(aggregateStatus)
        }

        // Format und Abnehmer EINMAL beim Aufbau festlegen und dem Block fest
        // mitgeben, statt sie im Block pro Puffer unter Sperre zu lesen.
        let currentHandler = lock.withLock { handler }
        guard let currentHandler else {
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw AudioCaptureError.ioProcFailed(kAudioHardwareBadObjectError)
        }
        let delivery = TapDelivery(format: mono, counters: counters, callback: currentHandler)

        var newProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(
            &newProcID, newAggregateID, ioQueue
        ) { _, inputData, inputTime, _, _ in
            delivery.handle(inputData, timestamp: inputTime)
        }
        guard procStatus == noErr, let newProcID else {
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw AudioCaptureError.ioProcFailed(procStatus)
        }

        let startStatus = AudioDeviceStart(newAggregateID, newProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(newAggregateID, newProcID)
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw AudioCaptureError.ioProcFailed(startStatus)
        }

        lock.withLock {
            tapID = newTapID
            aggregateID = newAggregateID
            ioProcID = newProcID
            tapFormat = format
            monoFormat = mono
            buildCount += 1
            framesAtLastBuild = counters.snapshot.frames
        }
    }

    private func teardown() {
        let (currentAggregate, currentProc, currentTap) = lock.withLock {
            let values = (aggregateID, ioProcID, tapID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            ioProcID = nil
            tapID = AudioObjectID(kAudioObjectUnknown)
            return values
        }

        if currentAggregate != AudioObjectID(kAudioObjectUnknown), let currentProc {
            AudioDeviceStop(currentAggregate, currentProc)
            AudioDeviceDestroyIOProcID(currentAggregate, currentProc)
        }
        if currentAggregate != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(currentAggregate)
        }
        if currentTap != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(currentTap)
        }
    }

    deinit {
        let staleWatchdog: DispatchSourceTimer? = lock.withLock {
            let timer = watchdog
            watchdog = nil
            return timer
        }
        staleWatchdog?.cancel()
        teardown()
    }
}
