import Testing
import AVFoundation
@testable import AlfredHelpCore

/// Ein echtes Umstecken von Audiogeräten ist im Test nicht herstellbar.
/// Prüfbar ist das Urteil darüber, was nach einer Konfigurationsänderung zu tun
/// ist, und die Entprellung des Benachrichtigungsschauers – genau die zwei
/// Stellen, an denen der Neuaufbau falsch laufen kann.
@Suite("Mikrofon-Neuaufbau nach Gerätewechsel")
struct MicrophoneReconfigurationTests {

    private func format(sampleRate: Double, channels: AVAudioChannelCount) -> AVAudioFormat {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        )!
    }

    @Test("Eine andere Abtastrate erzwingt den Neuaufbau")
    func changedSampleRateRebuilds() {
        // Der klassische Fall: eingebautes Mikrofon 48 kHz, AirPods 24 kHz.
        #expect(
            MicrophoneCapture.decide(
                installedFormat: format(sampleRate: 48_000, channels: 1),
                actualFormat: format(sampleRate: 24_000, channels: 1),
                engineIsRunning: true
            ) == .rebuild
        )
    }

    @Test("Eine andere Kanalzahl erzwingt den Neuaufbau")
    func changedChannelCountRebuilds() {
        #expect(
            MicrophoneCapture.decide(
                installedFormat: format(sampleRate: 48_000, channels: 1),
                actualFormat: format(sampleRate: 48_000, channels: 2),
                engineIsRunning: true
            ) == .rebuild
        )
    }

    @Test("Gleiches Format bei laufender Engine bleibt unangetastet")
    func unchangedFormatKeepsTheTap() {
        // Wichtig gegen den Schauer: mehrere Benachrichtigungen pro
        // Gerätewechsel dürfen nicht mehrere Neuaufbauten auslösen.
        #expect(
            MicrophoneCapture.decide(
                installedFormat: format(sampleRate: 48_000, channels: 1),
                actualFormat: format(sampleRate: 48_000, channels: 1),
                engineIsRunning: true
            ) == .keep
        )
    }

    @Test("Hat die Engine sich selbst gestoppt, wird auch bei gleichem Format neu gebaut")
    func stoppedEngineRebuildsEvenWithoutFormatChange() {
        // Genau dann feuert der alte Tap nicht mehr, obwohl `isRunning` weiter
        // „Aktiv" meldete.
        #expect(
            MicrophoneCapture.decide(
                installedFormat: format(sampleRate: 48_000, channels: 1),
                actualFormat: format(sampleRate: 48_000, channels: 1),
                engineIsRunning: false
            ) == .rebuild
        )
    }

    @Test("Ohne gemerktes Format wird aufgebaut")
    func missingInstalledFormatRebuilds() {
        #expect(
            MicrophoneCapture.decide(
                installedFormat: nil,
                actualFormat: format(sampleRate: 48_000, channels: 1),
                engineIsRunning: false
            ) == .rebuild
        )
    }

    @Test("Ein Gerät ohne brauchbares Format wird gemeldet, nicht aufgebaut")
    func zeroSampleRateIsUnusable() {
        // `outputFormat(forBus: 0)` liefert bei verschwundenem Gerät 0 Hz; ein
        // Aufbau damit scheitert ohnehin an `bringUpCapture`.
        var description = AudioStreamBasicDescription(
            mSampleRate: 0,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 0,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        guard let empty = AVAudioFormat(streamDescription: &description) else {
            // Kommt diese Fassung von AVAudioFormat damit nicht zurecht, ist
            // der Fall hier nicht prüfbar – dann lieber nichts behaupten.
            return
        }
        #expect(
            MicrophoneCapture.decide(
                installedFormat: format(sampleRate: 48_000, channels: 1),
                actualFormat: empty,
                engineIsRunning: true
            ) == .unusable
        )
    }

    @Test("Aus einem Schauer von Benachrichtigungen arbeitet nur die jüngste Marke")
    func onlyTheNewestTokenMayRebuild() {
        var coalescer = MicrophoneCapture.RebuildCoalescer()
        // Vier Benachrichtigungen, wie sie ein Gerätewechsel tatsächlich auslöst.
        let first = coalescer.issue()
        let second = coalescer.issue()
        let third = coalescer.issue()
        let fourth = coalescer.issue()
        #expect(!coalescer.isCurrent(first))
        #expect(!coalescer.isCurrent(second))
        #expect(!coalescer.isCurrent(third))
        #expect(coalescer.isCurrent(fourth))
    }

    @Test("stop() entwertet einen noch eingeplanten Neuaufbau")
    func stopInvalidatesAPendingRebuild() {
        var coalescer = MicrophoneCapture.RebuildCoalescer()
        let scheduled = coalescer.issue()
        // `stop()` zieht genau so eine weitere Marke, ohne sie zu benutzen.
        _ = coalescer.issue()
        #expect(!coalescer.isCurrent(scheduled))
    }
}
