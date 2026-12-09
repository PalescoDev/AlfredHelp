import Foundation
import AVFoundation

/// Captures the user's own voice. Optional, but having both sides of the
/// conversation transcribed is what makes the answers actually fit the thread –
/// and it keeps the assistant from reacting to questions the user asked
/// themselves.
///
/// ## Warum hier ein Beobachter auf Konfigurationsänderungen hängt
///
/// Das Eingabeformat wurde früher genau einmal gelesen und der Tap mit genau
/// diesem Format installiert. Steckt der Nutzer AirPods ein oder aus, wechselt
/// das Eingabegerät in den Systemeinstellungen oder klappt den Deckel zu, dann
/// stoppt die `AVAudioEngine` sich selbst und baut ihren Graphen neu auf – der
/// alte Tap feuert danach nie wieder. `isRunning` blieb `true`,
/// `state.microphoneActive` blieb `true`, die Oberfläche zeigte weiter „Aktiv",
/// und das Mikrofon war endgültig stumm. Auffangen konnte das niemand: die
/// beiden Wächter in `SessionCoordinator.startPermissionWatchdog()` prüfen
/// ausschließlich den Systemton, für das Mikrofon gibt es keinen.
public final class MicrophoneCapture: AudioCapturing, @unchecked Sendable {

    public let source: AudioSourceKind = .microphone

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    /// Serialisiert Aufbau, Abbau und Neuaufbau.
    ///
    /// Nicht nur Bequemlichkeit: mit dem Neuaufbau aus der Benachrichtigung
    /// gibt es einen zweiten Einstiegspunkt in die Aufbaustrecke. Früher gab
    /// `start()` sein Lock direkt nach dem Lesen von `isRunning` wieder frei
    /// und baute ungeschützt weiter – zwei überlappende Aufbauten hinterlassen
    /// zwei Taps auf Bus 0. Die serielle Queue ist zugleich der
    /// Wiedereintrittsschutz.
    private let setupQueue = DispatchQueue(label: "de.alfredhelp.microphone.setup")
    private var monoFormat: AVAudioFormat?
    /// Format, mit dem der aktuell hängende Tap installiert wurde.
    private var installedFormat: AVAudioFormat?
    private var chunkHandler: (@Sendable (AudioChunk) -> Void)?
    private var configurationObserver: NSObjectProtocol?
    private var coalescer = RebuildCoalescer()
    private var isRunning = false

    /// Meldet, dass das Mikrofon nach einem Gerätewechsel nicht wieder
    /// hochkam – statt still zu verstummen. Analog zu `SystemAudioCapturing`.
    public var onStatusChange: (@Sendable (String) -> Void)?

    public init() {}

    public var captureFormat: AVAudioFormat? {
        lock.withLock { monoFormat }
    }

    public var deviceName: String {
        AVCaptureDevice.default(for: .audio)?.localizedName ?? "Standardmikrofon"
    }

    /// Asks for microphone access; returns the granted state.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public static var hasAccess: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    // MARK: - Lifecycle

    public func start(onChunk: @escaping @Sendable (AudioChunk) -> Void) throws {
        guard Self.hasAccess else { throw AudioCaptureError.microphonePermissionDenied }

        try setupQueue.sync {
            let accepted = lock.withLock { () -> Bool in
                guard !isRunning else { return false }
                chunkHandler = onChunk
                return true
            }
            guard accepted else { return }
            do {
                try bringUpCapture()
            } catch {
                lock.withLock { chunkHandler = nil }
                throw error
            }
            lock.withLock { isRunning = true }
            observeConfigurationChanges()
        }
    }

    public func stop() {
        let observer = lock.withLock { () -> NSObjectProtocol? in
            let value = configurationObserver
            configurationObserver = nil
            return value
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }

        setupQueue.sync {
            let wasRunning = lock.withLock { () -> Bool in
                guard isRunning else { return false }
                isRunning = false
                chunkHandler = nil
                // Entwertet jeden noch eingeplanten Neuaufbau.
                _ = coalescer.issue()
                return true
            }
            guard wasRunning else { return }
            tearDownCapture()
        }
    }

    // MARK: - Aufbau / Abbau (nur auf `setupQueue`)

    private func bringUpCapture() throws {
        dispatchPrecondition(condition: .onQueue(setupQueue))

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.microphoneUnavailable("kein gültiges Eingabeformat")
        }

        guard let mono = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioCaptureError.microphoneUnavailable("Mono-Format nicht erstellbar")
        }

        let needsConversion = inputFormat.channelCount != 1
            || inputFormat.commonFormat != .pcmFormatFloat32
        let localConverter = needsConversion ? AVAudioConverter(from: inputFormat, to: mono) : nil
        if needsConversion && localConverter == nil {
            throw AudioCaptureError.microphoneUnavailable("Konverter nicht erstellbar")
        }

        let handler = lock.withLock { () -> (@Sendable (AudioChunk) -> Void)? in
            monoFormat = mono
            installedFormat = inputFormat
            return chunkHandler
        }
        guard let handler else { throw AudioCaptureError.microphoneUnavailable("kein Abnehmer") }

        // ~100 ms of audio per callback keeps wakeups rare without adding
        // meaningful latency – the analyzer buffers internally anyway.
        let bufferSize = AVAudioFrameCount(max(1024, inputFormat.sampleRate / 10))
        // Konverter, Zielformat und Abnehmer werden **ins Closure gefasst**
        // statt im Callback aus den Feldern gelesen: der Callback läuft auf dem
        // Audio-Thread, und jeder Feldzugriff dort wäre eine Sperre, die
        // nebenher der Neuaufbau nimmt. Jeder Tap bekommt beim Aufbau genau
        // die Werte, mit denen er installiert wurde.
        input.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { buffer, time in
            guard let converted = Self.convert(buffer, to: mono, using: localConverter) else {
                return
            }
            handler(AudioChunk(
                source: .microphone,
                buffer: converted,
                time: time,
                peak: converted.peakAmplitude
            ))
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            // Beides zurücknehmen: `captureFormat` darf nach einem
            // gescheiterten Aufbau kein Format mehr melden, das nirgends hängt.
            lock.withLock {
                installedFormat = nil
                monoFormat = nil
            }
            throw AudioCaptureError.microphoneUnavailable(error.localizedDescription)
        }

        Log.audio.info("Microphone running at \(inputFormat.sampleRate, privacy: .public) Hz")
    }

    private func tearDownCapture() {
        dispatchPrecondition(condition: .onQueue(setupQueue))
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.withLock {
            monoFormat = nil
            installedFormat = nil
        }
    }

    // MARK: - Gerätewechsel

    /// Wie lange ein Schauer von Benachrichtigungen abklingen darf, bevor neu
    /// aufgebaut wird. Ein Gerätewechsel feuert mehrere Benachrichtigungen, und
    /// die `AVAudioEngine` hat ihren neuen Graphen unmittelbar nach der ersten
    /// noch nicht fertig.
    private static let rebuildDelaySeconds = 0.25

    private func observeConfigurationChanges() {
        dispatchPrecondition(condition: .onQueue(setupQueue))
        let existing = lock.withLock { configurationObserver != nil }
        guard !existing else { return }
        // `queue: nil` heißt: Zustellung auf dem postenden Thread, also auf
        // einem beliebigen. Deshalb wird hier nur eingeplant, nicht gearbeitet.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleReconfiguration()
        }
        lock.withLock { configurationObserver = observer }
    }

    private func scheduleReconfiguration() {
        let token: UInt64? = lock.withLock {
            guard isRunning else { return nil }
            return coalescer.issue()
        }
        guard let token else { return }
        setupQueue.asyncAfter(deadline: .now() + Self.rebuildDelaySeconds) { [weak self] in
            self?.reconfigure(token: token)
        }
    }

    private func reconfigure(token: UInt64) {
        dispatchPrecondition(condition: .onQueue(setupQueue))
        let (running, isCurrent, installed) = lock.withLock {
            (isRunning, coalescer.isCurrent(token), installedFormat)
        }
        // Nur der jüngste Eintrag arbeitet; die übrigen des Schauers fallen
        // hier heraus.
        guard running, isCurrent else { return }

        let actual = engine.inputNode.outputFormat(forBus: 0)
        switch Self.decide(
            installedFormat: installed,
            actualFormat: actual,
            engineIsRunning: engine.isRunning
        ) {
        case .keep:
            return
        case .unusable:
            Log.audio.error("Input node reports no usable format after a device change")
            onStatusChange?(
                "Das Mikrofon ist nach dem Gerätewechsel nicht verfügbar. "
                + "Bitte Eingabegerät prüfen und die Sitzung neu starten."
            )
        case .rebuild:
            Log.audio.info(
                """
                Rebuilding microphone tap: \
                \(installed?.sampleRate ?? 0, privacy: .public) Hz/\
                \(installed?.channelCount ?? 0, privacy: .public) ch → \
                \(actual.sampleRate, privacy: .public) Hz/\
                \(actual.channelCount, privacy: .public) ch
                """
            )
            tearDownCapture()
            do {
                try bringUpCapture()
            } catch {
                // Still zu verstummen ist die eine Antwort, die hier nicht
                // zulässig ist: die Oberfläche zeigte sonst weiter „Aktiv".
                Log.audio.error(
                    "Microphone rebuild failed: \(String(describing: error), privacy: .public)"
                )
                onStatusChange?(
                    "Das Mikrofon kam nach dem Gerätewechsel nicht wieder hoch: "
                    + error.localizedDescription
                )
            }
        }
        // `SourceTranscriber.process()` baut seinen Resampler bei geändertem
        // `chunk.buffer.format` von selbst neu – die Transkriptionsseite braucht
        // hier nichts.
    }

    /// Was nach einer Konfigurationsänderung zu tun ist.
    ///
    /// Herausgezogen, weil das Urteil ohne Audiohardware prüfbar sein muss: ein
    /// echtes Umstecken lässt sich im Test nicht herstellen.
    enum Reconfiguration: Equatable {
        /// Format unverändert und Engine läuft – nichts zu tun.
        case keep
        /// Tap entfernen, Konverter und Monoformat neu bauen, Engine starten.
        case rebuild
        /// Das Gerät meldet kein brauchbares Format; ein Aufbau würde nur
        /// wieder scheitern.
        case unusable
    }

    static func decide(
        installedFormat: AVAudioFormat?,
        actualFormat: AVAudioFormat,
        engineIsRunning: Bool
    ) -> Reconfiguration {
        guard actualFormat.sampleRate > 0, actualFormat.channelCount > 0 else { return .unusable }
        guard let installedFormat else { return .rebuild }
        // Auch bei gleichem Format neu aufbauen, wenn die Engine sich beim
        // Gerätewechsel selbst gestoppt hat – genau dann feuert der alte Tap
        // nicht mehr.
        guard installedFormat == actualFormat, engineIsRunning else { return .rebuild }
        return .keep
    }

    /// Entprellt einen Schauer von Benachrichtigungen auf genau einen
    /// Neuaufbau: nur die jüngste Marke darf arbeiten.
    struct RebuildCoalescer: Equatable {
        private var issued: UInt64 = 0

        mutating func issue() -> UInt64 {
            issued &+= 1
            return issued
        }

        func isCurrent(_ token: UInt64) -> Bool { token == issued }
    }

    // MARK: - Konvertierung (Audio-Thread)

    private static func convert(
        _ buffer: AVAudioPCMBuffer,
        to format: AVAudioFormat,
        using converter: AVAudioConverter?
    ) -> AVAudioPCMBuffer? {
        guard let converter else {
            // Already mono float32 – hand out a private copy so the engine can
            // recycle its buffer immediately.
            guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
                  let destination = copy.floatChannelData?[0],
                  let sourceData = buffer.floatChannelData?[0] else { return nil }
            copy.frameLength = buffer.frameLength
            destination.update(from: sourceData, count: Int(buffer.frameLength))
            return copy
        }

        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameCapacity) else {
            return nil
        }
        let input = ConverterInput(buffer)
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, statusPointer in
            input.next(statusPointer)
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    deinit {
        // Bewusst NICHT über `stop()`: das nimmt `setupQueue.sync`, und diese
        // Freigabe kann selbst auf `setupQueue` stattfinden – der eingeplante
        // Neuaufbau hält `self` nur schwach, die letzte starke Referenz fällt
        // dann am Ende jenes Blocks. Das wäre ein Selbstblock. Zum Zeitpunkt
        // der Freigabe greift ohnehin niemand mehr auf die Felder zu, also
        // reicht der Abbau von Hand.
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
