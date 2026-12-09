import Testing
import AVFoundation
@testable import AlfredHelpCore

/// Die Zusammenführung bestimmt `frameLength` und damit über
/// `SourceTranscriber.process` die ganze Zeitachse. Deshalb wird sie hier gegen
/// gefälschte `AudioBufferList`s geprüft, ohne echte Audiohardware.
@Suite("Audio-Kanalzusammenführung")
struct AudioMixdownTests {

    private static let monoFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false
    )!

    /// Baut eine Pufferliste aus rohen Float-Werten, gibt sie an `body` und
    /// räumt sie danach wieder ab.
    private func withBufferList(
        _ entries: [(channels: UInt32, samples: [Float])],
        _ body: (UnsafeMutableAudioBufferListPointer) -> Void
    ) {
        let list = AudioBufferList.allocate(maximumBuffers: entries.count)
        var storage: [UnsafeMutablePointer<Float>] = []
        for (index, entry) in entries.enumerated() {
            let memory = UnsafeMutablePointer<Float>.allocate(capacity: max(1, entry.samples.count))
            entry.samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress {
                    memory.update(from: base, count: source.count)
                }
            }
            storage.append(memory)
            list[index] = AudioBuffer(
                mNumberChannels: entry.channels,
                mDataByteSize: UInt32(entry.samples.count * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(memory)
            )
        }
        body(list)
        for pointer in storage { pointer.deallocate() }
        free(list.unsafeMutablePointer)
    }

    private func channel(of buffer: AVAudioPCMBuffer) -> [Float] {
        guard let data = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }

    @Test("Die Rahmenzahl rechnet mNumberChannels heraus")
    func frameCountDividesByChannels() {
        let mono = AudioBuffer(mNumberChannels: 1, mDataByteSize: 3840, mData: nil)
        #expect(AudioMixdown.frameCount(of: mono) == 960)
        // Dieselben 3840 Bytes tragen verschachtelt nur halb so viele Rahmen.
        let stereo = AudioBuffer(mNumberChannels: 2, mDataByteSize: 3840, mData: nil)
        #expect(AudioMixdown.frameCount(of: stereo) == 480)
        let broken = AudioBuffer(mNumberChannels: 0, mDataByteSize: 3840, mData: nil)
        #expect(AudioMixdown.frameCount(of: broken) == 0)
    }

    @Test("Zwei entschachtelte Monopuffer werden gemittelt – der heutige Fall")
    func deinterleavedBuffersAreAveraged() {
        // So liefert ScreenCaptureKit auf diesem Mac: zwei Monopuffer je
        // Callback (Probe-Bericht: „Puffer: 2 | [0] ch=1 | [1] ch=1").
        withBufferList([
            (channels: 1, samples: [1, 1, 1, 1]),
            (channels: 1, samples: [3, 3, 3, 3])
        ]) { list in
            let mixed = AudioMixdown.mixToMono(list, into: Self.monoFormat)
            #expect(mixed?.frameLength == 4)
            #expect(channel(of: mixed!) == [2, 2, 2, 2])
        }
    }

    @Test("Ein verschachtelter Stereopuffer ergibt halb so viele Rahmen")
    func interleavedStereoHalvesTheFrameCount() {
        // L = 1,2,3,4 / R = 3,4,5,6, verschachtelt abgelegt. Die alte Rechnung
        // in ScreenCaptureAudio hätte hier acht Rahmen gemeldet und L/R
        // hintereinander als Mono ausgegeben – Ton in doppelter Geschwindigkeit.
        withBufferList([(channels: 2, samples: [1, 3, 2, 4, 3, 5, 4, 6])]) { list in
            let mixed = AudioMixdown.mixToMono(list, into: Self.monoFormat)
            #expect(mixed?.frameLength == 4)
            #expect(channel(of: mixed!) == [2, 3, 4, 5])
        }
    }

    @Test("Ein kürzerer Zweitpuffer liest nicht über sein Ende hinaus")
    func shorterBufferContributesOnlyItsOwnFrames() {
        withBufferList([
            (channels: 1, samples: [4, 4, 4, 4]),
            (channels: 1, samples: [2, 2])
        ]) { list in
            let mixed = AudioMixdown.mixToMono(list, into: Self.monoFormat)
            #expect(mixed?.frameLength == 4)
            // Zwei Puffer, also am Ende halbiert: (4+2)/2 bzw. (4+0)/2.
            #expect(channel(of: mixed!) == [3, 3, 2, 2])
        }
    }

    @Test("Ein leerer oder kanalloser erster Puffer liefert nichts")
    func emptyListYieldsNothing() {
        withBufferList([(channels: 1, samples: [])]) { list in
            #expect(AudioMixdown.mixToMono(list, into: Self.monoFormat) == nil)
        }
        withBufferList([(channels: 0, samples: [1, 2, 3, 4])]) { list in
            #expect(AudioMixdown.mixToMono(list, into: Self.monoFormat) == nil)
        }
    }
}
