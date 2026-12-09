import SwiftUI
import AlfredHelpCore

struct OverlayView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        VStack(spacing: 0) {
            WindowDragHandle()
            OverlayHeader(model: model)
            Divider().opacity(0.5)
            AdaptiveOverlayContent(model: model)
            if let status = model.pullStatus {
                ProgressView(status, value: model.pullFraction)
                    .progressViewStyle(.linear)
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            if model.needsAudioPermission {
                PermissionBanner(model: model)
            }
            NoticeBar(model: model)
        }
        // An opaque base under the material: a live transcript has to stay
        // readable over whatever the meeting window is showing.
        .background {
            if reduceTransparency {
                Rectangle().fill(Color(nsColor: .windowBackgroundColor))
            } else {
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.80))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.corner)
                .strokeBorder(
                    Color(nsColor: .separatorColor),
                    lineWidth: colorSchemeContrast == .increased ? 1.5 : 1
                )
        )
        // Ganz oben, damit sie den Klick vor allen Knöpfen bekommt – aber nur
        // bei gedrückter Befehlstaste. Ohne sie ist diese Fläche für die Maus
        // nicht vorhanden.
        .overlay { WindowDragAnywhere() }
        .frame(minWidth: 380, minHeight: 280)
    }
}

private enum OverlayPane: String, CaseIterable, Identifiable {
    case transcript = "Gespräch"
    case answers = "Antworten"

    var id: Self { self }
}

/// At meeting-friendly widths both streams stay visible. As a narrow side
/// panel the overlay switches to one focused pane instead of squeezing both
/// until neither transcript nor answer remains readable.
private struct AdaptiveOverlayContent: View {
    @Bindable var model: AppModel
    @State private var selectedPane: OverlayPane = .answers
    @State private var hasUnseenAnswer = false
    @State private var transcriptFollowsLive = true
    @State private var transcriptHasUnseenContent = false
    @State private var answerBrowsingHistory = false
    @State private var answerPaneHasUnseenContent = false
    @State private var transcriptScrollPosition: TranscriptScrollTarget?
    @State private var answerScrollPosition: UUID?

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 700 {
                HSplitView {
                    PaneSection(
                        title: "Gespräch",
                        count: model.rows.count,
                        status: model.sessionState.isRunning ? "Live" : nil
                    ) {
                        TranscriptPane(
                            model: model,
                            isFollowingLive: $transcriptFollowsLive,
                            hasUnseenContent: $transcriptHasUnseenContent,
                            scrollPosition: $transcriptScrollPosition
                        )
                    }
                    .frame(minWidth: 300)

                    PaneSection(
                        title: "Antwortvorschläge",
                        count: model.answers.count,
                        status: model.answers.first.map { $0.isComplete ? nil : "Wird erstellt" } ?? nil
                    ) {
                        AnswerPane(
                            model: model,
                            isBrowsingHistory: $answerBrowsingHistory,
                            hasUnseenAnswer: $answerPaneHasUnseenContent,
                            scrollPosition: $answerScrollPosition
                        )
                    }
                    .frame(minWidth: 320)
                }
            } else {
                VStack(spacing: 0) {
                    Picker("Ansicht", selection: $selectedPane) {
                        Text("Gespräch (\(model.rows.count))").tag(OverlayPane.transcript)
                        Text(answerTabTitle).tag(OverlayPane.answers)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)

                    Divider().opacity(0.5)
                    if selectedPane == .transcript {
                        TranscriptPane(
                            model: model,
                            isFollowingLive: $transcriptFollowsLive,
                            hasUnseenContent: $transcriptHasUnseenContent,
                            scrollPosition: $transcriptScrollPosition
                        )
                    } else {
                        AnswerPane(
                            model: model,
                            isBrowsingHistory: $answerBrowsingHistory,
                            hasUnseenAnswer: $answerPaneHasUnseenContent,
                            scrollPosition: $answerScrollPosition
                        )
                    }
                }
            }
        }
        .onChange(of: model.answers.first?.id) { _, newValue in
            guard newValue != nil else {
                hasUnseenAnswer = false
                return
            }
            hasUnseenAnswer = selectedPane != .answers
        }
        .onChange(of: selectedPane) { _, pane in
            if pane == .answers { hasUnseenAnswer = false }
        }
    }

    private var answerTabTitle: String {
        let marker = hasUnseenAnswer ? " •" : ""
        return "Antworten (\(model.answers.count))\(marker)"
    }
}

private struct PaneSection<Content: View>: View {
    let title: String
    let count: Int
    let status: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.headline)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if let status {
                    Label(status, systemImage: "circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.hierarchical)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.bar.opacity(0.55))
            // Die Überschrift einer Spalte trägt nichts Anklickbares – also
            // darf sie ziehen.
            .background { WindowDragArea() }
            Divider().opacity(0.35)
            content
        }
    }
}

private struct OverlayHeader: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.toggleSession()
            } label: {
                Label(
                    isStarting ? "Abbrechen" : (model.sessionState.isRunning ? "Stopp" : "Start"),
                    systemImage: isActive ? "stop.fill" : "play.fill"
                )
                .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(isActive ? .red : .accentColor)
            .disabled(model.isBusy && !isStarting)
            // Der Knopf gibt keine Breite her. Er ist das Einzige in dieser
            // Zeile, was man drücken muss; eher soll rechts Platz fehlen als
            // dass hier „Abbrechen" zu „Abbre…" wird.
            .fixedSize()

            // Genau ein Statusfeld, immer an derselben Stelle: beim Start die
            // Wartemeldung, danach der Pegel. Die Sitzungspille davor sagte
            // dasselbe wie der Knopf daneben – „Stopp" und „läuft" zugleich.
            // Der Pegel beantwortet dagegen die einzige Frage, die mitten im
            // Gespräch wirklich aufkommt: hört er mich überhaupt?
            if isStarting {
                Pill(tint: .orange) {
                    Image(systemName: "hourglass")
                    Text("Startet …")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Sitzungsstatus")
                .accessibilityValue("Startet")
            } else if hasLevels {
                // Früher erst ab 820 pt Breite – also gerade im schmalen
                // Seitenstreifen nicht zu sehen, wo er am meisten zählt.
                //
                // Die Pille hat absichtlich keine Obergrenze, weil sie bei der
                // engsten erlaubten Breite nachgerechnet passt. Gemessen (SF
                // Pro, 11 pt medium bzw. 12 pt semibold):
                //   Rand der Kopfzeile            12 + 12   =  24 pt
                //   Knopf „Stopp"   13,0 + 8 + 35,1 + 2×14  ≈  86 pt
                //   Abstand Knopf → Pille                   =  10 pt
                //   Pille, beide Quellen:
                //     Rand 8 + 8                            =  16 pt
                //     Lautsprecher 16,0 + Balken 46         =  62 pt
                //     Mikrofon     12,0 + Balken 46         =  58 pt
                //     3 Abstände × 5                        =  15 pt
                //                                      Pille = 151 pt
                //                                      Summe = 271 pt
                // `panel.minSize` ist 380 pt breit (OverlayWindowController)
                // und AppKit lässt nichts darunter zu – es bleiben über 100 pt
                // Luft, die der Spacer schluckt. Die Symbole müssen also nicht
                // weichen. Eine `maxWidth` wäre hier sogar schädlich: die
                // Balken haben eine feste Breite, zu wenig Platz würde sie
                // abschneiden statt stauchen. Darum `fixedSize`: die Pille
                // behält ihre 151 pt oder gar keine.
                Pill(tint: .secondary) {
                    if model.sessionState.systemAudioActive {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(Theme.sourceColor(.system))
                        LevelMeter(level: model.sessionState.systemLevel,
                                   tint: Theme.sourceColor(.system), width: 46)
                    }
                    if model.sessionState.microphoneActive {
                        Image(systemName: "mic.fill")
                            .foregroundStyle(Theme.sourceColor(.microphone))
                        LevelMeter(level: model.sessionState.microphoneLevel,
                                   tint: Theme.sourceColor(.microphone), width: 46)
                    }
                }
                .fixedSize()
                .help(levelHelp)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Eingangspegel")
                .accessibilityValue(levelValue)
            }

            // Alles übrige ist aus der Kopfzeile verschwunden und hat genau
            // einen Ort: Antwortlatenz in der Menüleiste, Modellname in
            // Menüleiste und Einstellungen, das Wasserzeichen in
            // Einstellungen › Datenschutz. „Letzte Äußerung beantworten",
            // Zurücksetzen, Protokoll kopieren, Overlay ausblenden und
            // Einstellungen liegen in der Menüleiste; ein nicht erreichbares
            // Antwortmodell meldet die Hinweiszeile am unteren Rand samt
            // Knopf „Erneut verbinden". Die gewonnene Fläche gehört dem
            // Ziehen – die Kopfzeile ist jetzt fast vollständig Griff.
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(height: 42)
        // Hinter den Bedienelementen, nicht davor: ein Klick auf einen Knopf
        // bleibt ein Knopfdruck, jede freie Stelle der Kopfzeile zieht.
        .background { WindowDragArea() }
    }

    private var isStarting: Bool {
        model.sessionState.isStarting || model.isStartPending
    }

    private var isActive: Bool {
        model.sessionState.isRunning || isStarting
    }

    private var hasLevels: Bool {
        model.sessionState.systemAudioActive || model.sessionState.microphoneActive
    }

    private var levelHelp: String {
        var parts: [String] = []
        if model.sessionState.systemAudioActive {
            parts.append("Systemton von „\(model.sessionState.tappedDevice)“")
        }
        if model.sessionState.microphoneActive { parts.append("Mikrofon") }
        return parts.joined(separator: " · ")
    }

    /// VoiceOver bekommt beide Pegel in einem Wert – die Pille ist ein
    /// einziges Element, damit der Fokus nicht durch zwei Balken wandert.
    private var levelValue: String {
        var parts: [String] = []
        if model.sessionState.systemAudioActive {
            parts.append("Systemton \(Int(model.sessionState.systemLevel * 100)) Prozent")
        }
        if model.sessionState.microphoneActive {
            parts.append("Mikrofon \(Int(model.sessionState.microphoneLevel * 100)) Prozent")
        }
        return parts.joined(separator: ", ")
    }
}

/// Erscheint, wenn der Tap läuft, aber stumm bleibt – der einzige Fall, in dem
/// der Nutzer selbst etwas tun muss.
private struct PermissionBanner: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.slash")
            VStack(alignment: .leading, spacing: 1) {
                Text("Kein Systemton")
                    .font(.system(size: 12, weight: .semibold))
                Text(model.settings.systemAudioBackend == .processTap
                     ? "Spiele Systemton ab und prüfe die Freigabe unter Datenschutz & Sicherheit › Bildschirm- & Systemaudioaufnahme."
                     : "„AlfredHelp“ unter Datenschutz & Sicherheit › Bildschirm- & Systemaudioaufnahme aktivieren, danach neu starten.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Einrichten") { model.showOnboarding() }
                .controlSize(.small)
            Button("Erneut versuchen") { model.restartCapture() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
    }
}

private struct NoticeBar: View {
    @Bindable var model: AppModel

    /// Was angezeigt wird, wenn mehreres ansteht.
    ///
    /// Nicht einfach das Jüngste: ein ungelöstes Problem – „Kein Systemton,
    /// Freigabe prüfen" – verschwand sonst, sobald irgendeine belanglose
    /// Meldung nachrückte. Der Nutzer saß dann im Gespräch vor einer stummen
    /// App ohne jeden Hinweis. Probleme haben deshalb Vorrang, solange sie
    /// stehen; unter gleichrangigen gewinnt weiterhin das Jüngste.
    private var current: Notice? {
        model.notices.last { $0.kind == .problem } ?? model.notices.last
    }

    var body: some View {
        if let notice = current {
            HStack(spacing: 6) {
                Image(systemName: notice.kind == .problem
                      ? "exclamationmark.triangle.fill" : "info.circle")
                Text(notice.text)
                    .lineLimit(2)
                Spacer()
                if notice.kind == .problem,
                   notice.text.localizedCaseInsensitiveContains("Ollama")
                    || notice.text.localizedCaseInsensitiveContains("Antwortmodell") {
                    Button("Erneut verbinden", action: model.retryModelConnection)
                        .controlSize(.small)
                        .disabled(model.isRecoveringModel)
                }
                Button {
                    model.dismissNotice(id: notice.id)
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hinweis schließen")
            }
            .font(.system(size: 11))
            .foregroundStyle(notice.kind == .problem ? Color.orange : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(notice.kind == .problem ? Color.orange.opacity(0.1) : Color.clear)
            .transition(.opacity)
        }
    }
}
