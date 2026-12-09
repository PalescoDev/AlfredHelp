import AppKit
import SwiftUI

/// Flächen, mit denen sich das Overlay verschieben lässt.
///
/// Warum es das überhaupt braucht: `isMovableByWindowBackground` greift nur,
/// wenn ein Mausklick überhaupt bis zum Fensterhintergrund durchkommt. In
/// diesem Fenster ist der Hintergrund aber fast überall von SwiftUI verdeckt –
/// Knöpfe, Pillen mit Hilfetexten, Rollbereiche und Textzeilen verschlucken den
/// Klick. Übrig blieb allein die Lücke neben dem `Spacer` in der Kopfzeile, und
/// genau das war die Beschwerde: das Fenster ließ sich nur an einer einzigen
/// Stelle anfassen.
///
/// Zwei Bausteine beheben das. `WindowDragArea` ist eine Fläche, die das
/// Fenster zieht, wenn man sie anfasst; sie liegt hinter der Kopfzeile und
/// unter dem Griff. `WindowDragAnywhere` liegt über allem und lässt sich nur
/// anfassen, solange die Befehlstaste gedrückt ist – damit ist jede Stelle des
/// Fensters ein Griff, ohne dass ein einziger Knopf seinen Klick verliert.

// MARK: - Ziehfläche

/// Eine Fläche, deren Anfassen das Fenster verschiebt.
///
/// Sie wird als Hintergrund eingesetzt. Dadurch bekommt sie den Klick nur
/// dann, wenn nichts darüber ihn für sich beansprucht – ein Knopf darüber
/// bleibt also ein Knopf.
struct WindowDragArea: NSViewRepresentable {

    func makeNSView(context: Context) -> NSView { DragSurface() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragSurface: NSView {
        /// Das ist die eigentliche Aussage: AppKit darf einen Klick auf diese
        /// Fläche als Fenstergriff behandeln. `performDrag` im `mouseDown`
        /// unten erledigt denselben Zug auch dort, wo AppKit nicht von selbst
        /// übernimmt – etwa weil die Fläche in einem gehosteten SwiftUI-Baum
        /// hängt.
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else {
                super.mouseDown(with: event)
                return
            }
            window.performDrag(with: event)
        }
    }
}

// MARK: - Befehlstaste plus Ziehen, überall

/// Liegt über dem ganzen Fensterinhalt und ist nur anfassbar, solange die
/// Befehlstaste gedrückt ist.
///
/// `hitTest` ist hier der ganze Trick: gibt es `nil` zurück, existiert die
/// Fläche für die Maus nicht und jeder Klick landet wie gewohnt beim Knopf
/// darunter. Nur bei gedrückter Befehlstaste meldet sie sich zuständig und
/// zieht das Fenster. Geprüft wird der Tastenzustand am Ereignis selbst, nicht
/// an einem gemerkten Wert – ein gemerkter wäre schon falsch, wenn die Taste
/// gedrückt wird, während das Fenster nicht vorne liegt.
struct WindowDragAnywhere: NSViewRepresentable {

    func makeNSView(context: Context) -> NSView { CommandDragSurface() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class CommandDragSurface: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            NSEvent.modifierFlags.contains(.command) ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else {
                super.mouseDown(with: event)
                return
            }
            window.performDrag(with: event)
        }

        // Absichtlich KEIN `resetCursorRects`: Ein Cursor-Rahmen gilt
        // unabhängig von `hitTest` und läge damit über dem ganzen Fenster –
        // der Zeiger wäre überall eine offene Hand, auch ohne Befehlstaste.
        // Auf diesem System sind NSCursor-Rückkopplungen in Menüleisten-Apps
        // außerdem schon einmal als Dauerlast aufgefallen.
    }
}

// MARK: - Sichtbarer Griff

/// Ein schmaler Streifen am oberen Rand, der aussieht wie ein Griff und einer
/// ist. Er ist die verlässliche Stelle, die man ohne Nachdenken findet – die
/// Befehlstaste darüber ist die Abkürzung für alle, die sie kennen.
struct WindowDragHandle: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Capsule()
            .fill(Color(nsColor: .tertiaryLabelColor))
            .frame(width: 38, height: 4)
            .frame(maxWidth: .infinity)
            .padding(.top, 5)
            .padding(.bottom, 3)
            .background { WindowDragArea() }
            .help("Zum Verschieben ziehen – oder mit gedrückter Befehlstaste an jeder Stelle")
            .accessibilityElement()
            .accessibilityLabel("Fenster verschieben")
            .accessibilityHint("Ziehen verschiebt das Fenster. Mit gedrückter Befehlstaste geht das an jeder Stelle des Fensters.")
    }
}
