import Foundation
import AVFoundation
import Accelerate

/// Mischt eine Core-Audio-Pufferliste auf einen Monokanal herunter.
///
/// Bewusst an genau einer Stelle und frei von ScreenCaptureKit: beide
/// Systemton-Verfahren brauchen dieselbe Rechnung, und solange sie zweimal
/// nebeneinander stand, war genau eine davon falsch. `ScreenCaptureAudio`
/// leitete die Rahmenzahl allein aus der Bytelänge ab und ignorierte
/// `mNumberChannels`; bei einem verschachtelten Stereopuffer wäre sie doppelt so
/// groß geworden, L/R-Werte wären als aufeinanderfolgende Monorahmen gelandet –
/// Ton in doppelter Geschwindigkeit, Erkennung tot, und zwar ohne jede
/// Fehlermeldung: `peakAmplitude` bleibt plausibel, Rahmen kommen an, beide
/// Wächter schweigen. Dazu lief `framePosition` doppelt so schnell, womit jeder
/// Transkriptzeitstempel verrutscht wäre.
///
/// Auf diesem Mac tritt der Fall heute nicht ein – der Probe-Bericht vom
/// 8. August zeigt zwei ENTSCHACHTELTE Monopuffer je Callback
/// (`ch=1 bytes=3840`, also 960 Rahmen, 50 Callbacks/s bei 48 kHz). Die
/// Behandlung ist eine Absturzsicherung für eine künftige macOS-Fassung.
///
/// Alles hier läuft auf dem Audio-Thread, deshalb durchgehend vektorisiert.
enum AudioMixdown {

    /// Wie viele Rahmen in einem Puffer stecken.
    ///
    /// `mDataByteSize` zählt ALLE Kanäle des Puffers. Erst die Division durch
    /// `MemoryLayout<Float>.size * mNumberChannels` ergibt Rahmen; die Klammer
    /// ist nicht kosmetisch, sie bestimmt über `output.frameLength` die ganze
    /// Zeitachse der Transkription.
    static func frameCount(of buffer: AudioBuffer) -> AVAudioFrameCount {
        let channels = buffer.mNumberChannels
        guard channels > 0 else { return 0 }
        let bytesPerChannelFrame = UInt32(MemoryLayout<Float>.size)
        return AVAudioFrameCount(buffer.mDataByteSize / (bytesPerChannelFrame * channels))
    }

    /// Mischt jeden Puffer der Liste – entschachtelt wie verschachtelt – in
    /// einen frisch angelegten Monopuffer im angegebenen Format.
    ///
    /// Die Rahmenzahl kommt aus dem ersten Puffer; kürzere Puffer tragen nur
    /// ihren eigenen Teil bei, statt über das Ziel hinaus zu lesen.
    static func mixToMono(
        _ list: UnsafeMutableAudioBufferListPointer,
        into format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard let first = list.first, first.mDataByteSize > 0, first.mNumberChannels > 0 else {
            return nil
        }
        let frames = frameCount(of: first)
        guard frames > 0,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let destination = output.floatChannelData?[0] else { return nil }
        output.frameLength = frames

        var buffersMixed: UInt32 = 0
        vDSP_vclr(destination, 1, vDSP_Length(frames))

        for buffer in list {
            guard let raw = buffer.mData else { continue }
            let channels = buffer.mNumberChannels
            guard channels > 0 else { continue }
            let samples = raw.assumingMemoryBound(to: Float.self)
            let usable = vDSP_Length(min(frameCount(of: buffer), frames))
            guard usable > 0 else { continue }
            if channels == 1 {
                vDSP_vadd(destination, 1, samples, 1, destination, 1, usable)
            } else {
                // Verschachtelt: jede Spur mit ihrem Schritt lesen und bereits
                // geteilt aufaddieren. `vDSP_vsma` rechnet D = A·b + C, der
                // Faktor trifft also nur den neuen Beitrag – ein Skalieren des
                // Ziels am Ende würde auch die Puffer davor mit erwischen.
                let step = vDSP_Stride(channels)
                var inverse = 1 / Float(channels)
                for channel in 0..<Int(channels) {
                    vDSP_vsma(
                        samples.advanced(by: channel), step,
                        &inverse,
                        destination, 1,
                        destination, 1,
                        usable
                    )
                }
            }
            buffersMixed += 1
        }

        if buffersMixed > 1 {
            var scale = 1 / Float(buffersMixed)
            vDSP_vsmul(destination, 1, &scale, destination, 1, vDSP_Length(frames))
        }
        return output
    }
}
