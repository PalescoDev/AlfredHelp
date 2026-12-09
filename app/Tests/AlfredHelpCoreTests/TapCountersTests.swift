import Testing
import Foundation
@testable import AlfredHelpCore

/// Die Zähler des Core-Audio-Taps liegen jetzt unter einer eigenen
/// `OSAllocatedUnfairLock` statt unter dem `NSLock` der Klasse, damit der
/// IO-Block – laut SDK-Header synchron vom Echtzeitthread abgearbeitet – keine
/// Sperre ohne Prioritätsvererbung mehr nimmt. Geprüft wird hier, dass dabei
/// nichts verlorengeht.
@Suite("Zähler des Systemaudio-Taps")
struct TapCountersTests {

    @Test("Rahmen summieren sich, der Zeitstempel ist der letzte")
    func framesAccumulateAndTimestampIsTheLatest() {
        let counters = TapCounters()
        counters.note(frames: 960, at: 10)
        counters.note(frames: 960, at: 11)
        let seen = counters.snapshot
        #expect(seen.frames == 1920)
        #expect(seen.lastFrameAt == 11)
        #expect(seen.callbacks == 0)
    }

    @Test("Callbacks werden getrennt von den Rahmen gezählt")
    func callbacksAreCountedSeparately() {
        // Ein Callback ohne brauchbare Puffer liefert keine Rahmen – genau
        // diese Differenz macht die Diagnose lesbar.
        let counters = TapCounters()
        counters.noteCallback()
        counters.noteCallback()
        counters.note(frames: 480, at: 5)
        let seen = counters.snapshot
        #expect(seen.callbacks == 2)
        #expect(seen.frames == 480)
    }

    @Test("touch verschiebt nur den Zeitstempel")
    func touchLeavesTheFrameCountAlone() {
        // `ensureCapturing()` benutzt das, um einem frischen Aufbau Zeit zum
        // Anlaufen zu geben; als Erfolgsnachweis darf es nicht taugen.
        let counters = TapCounters()
        counters.note(frames: 960, at: 1)
        counters.touch(at: 42)
        let seen = counters.snapshot
        #expect(seen.frames == 960)
        #expect(seen.lastFrameAt == 42)
    }

    @Test("reset setzt jede Zahl zurück")
    func resetClearsEverything() {
        let counters = TapCounters()
        counters.noteCallback()
        counters.note(frames: 960, at: 7)
        counters.reset()
        #expect(counters.snapshot == TapCounters.Snapshot())
    }

    @Test("Gleichzeitige Schreibzugriffe verlieren keinen Rahmen")
    func concurrentWritesLoseNothing() {
        let counters = TapCounters()
        // 8 × 500 Callbacks mit je 960 Rahmen – so viele wie zehn Sekunden
        // ScreenCaptureKit auf diesem Mac (50 Callbacks/s).
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for _ in 0..<500 {
                counters.noteCallback()
                counters.note(frames: 960, at: 1)
            }
        }
        let seen = counters.snapshot
        #expect(seen.callbacks == 4000)
        #expect(seen.frames == 4000 * 960)
    }
}
