import Foundation

/// Ein Schritt der Ersteinrichtung, so wie ihn der Nutzer sieht.
public struct SetupProgress: Sendable, Equatable {
    public var step: Int
    public var stepCount: Int
    public var title: String
    public var detail: String
    /// 0…1. Negativ, solange sich der Fortschritt nicht beziffern lässt.
    public var fraction: Double

    public init(step: Int, stepCount: Int, title: String, detail: String = "", fraction: Double = -1) {
        self.step = step
        self.stepCount = stepCount
        self.title = title
        self.detail = detail
        self.fraction = fraction
    }

    public var hasFraction: Bool { fraction >= 0 }
}

/// Beschafft alles, was AlfredHelp zum Laufen braucht – ohne Rückfrage.
///
/// Der Hintergrund: Die App wird weitergegeben, indem jemand ein
/// Programmbündel bekommt. Auf dem fremden Mac ist üblicherweise **nichts**
/// davon vorhanden: kein Ollama, kein Sprachmodell, keine Erkennungsdaten. Wer
/// die App bekommt, soll sie starten und benutzen können – nicht erst eine
/// Installationsanleitung abarbeiten.
///
/// Deshalb prüft diese Einrichtung der Reihe nach jede Voraussetzung und holt
/// nach, was fehlt. Vorhandenes wird nie angefasst: Wer Ollama schon hat oder
/// eigene Modelle liegen hat, bekommt keinen einzigen Download.
public enum DependencySetup {

    public struct Report: Sendable {
        /// Der Dienst antwortet.
        public var ollamaRunning = false
        /// Ollama wurde in diesem Durchlauf frisch installiert.
        public var installedOllama = false
        /// Modell, das dieser Durchlauf geladen hat – sofern eines nötig war.
        public var pulledModel: String?
        /// Was schiefging. Leer heißt: alles steht.
        public var problems: [String] = []
    }

    /// Was die Einrichtung besorgen darf.
    public struct Plan: Sendable {
        /// Fehlendes Ollama nachinstallieren.
        public var installsOllama: Bool
        /// Ein Modell laden, wenn gar keines vorhanden ist.
        public var pullsModel: String?
        /// Erkennungsdaten für diese Sprachen vorbereiten.
        public var speechLocales: [String]

        public init(
            installsOllama: Bool = true,
            pullsModel: String? = ModelCatalog.preferredHelper.name,
            speechLocales: [String] = []
        ) {
            self.installsOllama = installsOllama
            self.pullsModel = pullsModel
            self.speechLocales = speechLocales
        }
    }

    /// Arbeitet den Plan ab. Meldet `nil`, sobald nichts mehr zu tun ist.
    public static func run(
        client: OllamaClient,
        plan: Plan,
        onProgress: @escaping @Sendable (SetupProgress?) -> Void
    ) async -> Report {
        var report = Report()
        let steps = 3 + (plan.speechLocales.isEmpty ? 0 : 1)
        defer { onProgress(nil) }

        // MARK: 1 – Ollama

        if !OllamaSupervisor.isInstalledAnywhere {
            guard plan.installsOllama else {
                report.problems.append(
                    "Ollama fehlt und die automatische Installation ist abgeschaltet."
                )
                return report
            }
            onProgress(SetupProgress(
                step: 1, stepCount: steps,
                title: "Ollama wird eingerichtet",
                detail: "Einmalig, danach nie wieder."
            ))
            do {
                let outcome = try await OllamaInstaller.install { progress in
                    onProgress(SetupProgress(
                        step: 1, stepCount: steps,
                        title: "Ollama wird eingerichtet",
                        detail: progress.text,
                        fraction: progress.fraction
                    ))
                }
                report.installedOllama = !outcome.wasAlreadyInstalled
                if let kept = outcome.keptDisplaced {
                    // Es lag ein gültiges, fremdes Ollama am Zielort. Gelöscht
                    // wird so etwas nicht – es kann Daten enthalten –, aber
                    // stillschweigend liegen bleiben darf es auch nicht:
                    // mehrere Hundert MB, von denen der Nutzer nichts weiß.
                    report.problems.append(
                        "Am Installationsort lag bereits ein Ollama. Es wurde nicht gelöscht, "
                        + "sondern liegt unter „\(kept.lastPathComponent)“ neben dem neuen. "
                        + "Wenn Sie es nicht brauchen, können Sie es in den Papierkorb legen."
                    )
                }
            } catch {
                report.problems.append(error.localizedDescription)
                return report
            }
        }

        // MARK: 2 – Dienst

        // Läuft er schon, wird auch nichts gemeldet: ein Balken, der sofort
        // wieder verschwindet, ist nur Unruhe.
        if await client.isReachable() {
            report.ollamaRunning = true
        } else {
            onProgress(SetupProgress(
                step: 2, stepCount: steps,
                title: "Ollama wird gestartet",
                detail: "Der Dienst läuft nur auf diesem Mac."
            ))
            report.ollamaRunning = await OllamaSupervisor.ensureRunning(client: client)
        }
        guard report.ollamaRunning else {
            report.problems.append("Ollama ließ sich nicht starten.")
            return report
        }

        // MARK: 3 – Modell

        let inventory = await modelInventory { try await client.installedModels() }
        if case .unavailable(let detail) = inventory {
            // Nicht laden. Der Unterschied zwischen „keine Modelle da" und
            // „konnte nicht nachfragen" ist hier 3,3 GB: `pullsModel` zeigt
            // standardmäßig auf gemma3:4b. Wer eigene Modelle liegen hat,
            // bekäme sie ungefragt doppelt – genau das, was die Zusage oben
            // ausschließt.
            report.problems.append(
                "Die vorhandenen Sprachmodelle ließen sich nicht abfragen (\(detail)). "
                + "Es wurde vorsichtshalber keines geladen. Prüfen Sie, ob Ollama läuft, "
                + "und starten Sie die Einrichtung in den Einstellungen erneut."
            )
            return report
        }
        let usable = inventory.usableModels
        if usable.isEmpty, let wanted = plan.pullsModel {
            // Platz vor dem Zug prüfen. Ein `pull`, dem mitten in den
            // Gigabytes die Platte ausgeht, endet in
            // `OllamaPullError.incomplete` – einer Meldung ohne Ursache, aus
            // der niemand „Platte voll" liest.
            do {
                try OllamaInstaller.checkSpace(
                    needed: requiredPullBytes(for: wanted),
                    at: modelStoreLocation,
                    purpose: "das Sprachmodell \(wanted)"
                )
            } catch {
                report.problems.append(error.localizedDescription)
                return report
            }
            onProgress(SetupProgress(
                step: 3, stepCount: steps,
                title: "Sprachmodell wird geladen",
                detail: wanted
            ))
            do {
                for try await progress in client.pull(model: wanted) {
                    onProgress(SetupProgress(
                        step: 3, stepCount: steps,
                        title: "Sprachmodell wird geladen",
                        detail: detailText(for: progress, model: wanted),
                        fraction: progress.totalBytes > 0 ? progress.fraction : -1
                    ))
                }
                report.pulledModel = wanted
            } catch {
                report.problems.append(
                    "Das Sprachmodell \(wanted) ließ sich nicht laden: \(error.localizedDescription)"
                )
            }
        }

        // MARK: 4 – Spracherkennung

        guard !plan.speechLocales.isEmpty else { return report }
        guard SpeechAssets.isAvailable else {
            report.problems.append("Die lokale Spracherkennung ist auf diesem Mac nicht verfügbar.")
            return report
        }

        for identifier in plan.speechLocales {
            let locale = Locale(identifier: identifier)
            let name = Locale(identifier: "de_DE")
                .localizedString(forIdentifier: identifier) ?? identifier
            onProgress(SetupProgress(
                step: steps, stepCount: steps,
                title: "Spracherkennung wird vorbereitet",
                detail: name
            ))
            do {
                try await SpeechAssets.ensureModel(for: locale) { fraction in
                    onProgress(SetupProgress(
                        step: steps, stepCount: steps,
                        title: "Spracherkennung wird vorbereitet",
                        detail: name,
                        fraction: fraction
                    ))
                }
                // Der reservierte Platz wird beim Zuhören neu belegt; die
                // Einrichtung hält keinen davon fest.
                await SpeechAssets.release(locale)
            } catch {
                // Kein Abbruch: eine fehlende Zweitsprache soll die Einrichtung
                // nicht scheitern lassen.
                Log.speech.error("Erkennungsdaten für \(identifier, privacy: .public) fehlen: \(String(describing: error), privacy: .public)")
                report.problems.append(
                    "Die Spracherkennung für \(name) ließ sich nicht vorbereiten: \(error.localizedDescription)"
                )
            }
        }

        return report
    }

    // MARK: - Platz für das Modell

    /// Wohin Ollama seine Modelle legt. Der Ort bestimmt, welches Volume
    /// gefragt wird; `OLLAMA_MODELS` kann ihn verschieben.
    static var modelStoreLocation: URL {
        if let custom = ProcessInfo.processInfo.environment["OLLAMA_MODELS"],
           !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ollama/models", isDirectory: true)
    }

    /// Platzbedarf für genau dieses Modell, nicht pauschal.
    ///
    /// Die Zahl steht im Katalog – sie ist gemessen, nicht geschätzt
    /// (`ModelCatalog.profile(for:)`, sonst der Eintrag in `fastRanking`).
    /// Dazu ein Fünftel Reserve: `pull` schreibt die Schichten einzeln und
    /// braucht kurzzeitig mehr als das fertige Modell am Ende belegt. Ist das
    /// Modell im Katalog unbekannt, wird mit dem kleinen Standardmodell
    /// gerechnet statt mit einer erfundenen Zahl.
    static func requiredPullBytes(for model: String) -> Int64 {
        let gigabytes = ModelCatalog.profile(for: model)?.approximateGigabytes
            ?? ModelCatalog.fastRanking.first { $0.name == model }?.approximateGigabytes
            ?? ModelCatalog.preferredHelper.approximateGigabytes
        return Int64(gigabytes * 1.2 * 1_000_000_000)
    }

    // MARK: - Modellbestand

    /// Was die Abfrage von `/api/tags` wirklich ergeben hat.
    ///
    /// Drei Fälle, nicht zwei: ein `try?` würde den dritten mit dem zweiten
    /// verschmelzen, und nur der zweite rechtfertigt einen Download.
    enum ModelInventory: Sendable, Equatable {
        /// Antwort kam und nennt mindestens ein brauchbares Modell.
        case usable([OllamaModel])
        /// Antwort kam, nennt aber kein brauchbares Modell. Nur hier wird geladen.
        case empty
        /// Es ließ sich nicht fragen. Hier wird *nicht* geladen.
        case unavailable(String)

        var usableModels: [OllamaModel] {
            if case .usable(let models) = self { return models }
            return []
        }
    }

    /// Fragt den Modellbestand ab und wiederholt es bei einem Fehler.
    ///
    /// Die Wiederholung ist kein Zierrat: Schritt 2 hat den Dienst unter
    /// Umständen gerade erst gestartet, und in den ersten Momenten antwortet
    /// `/api/tags` nicht zuverlässig – `installedModels()` wirft dann auf dem
    /// HTTP-Fehler oder auf `OllamaError.decoding("tags")`. Drei Versuche mit
    /// 400 ms Pause überbrücken dieses Fenster; bleibt es dabei, wird der
    /// Schritt übersprungen statt blind geladen.
    static func modelInventory(
        attempts: Int = 3,
        pause: Duration = .milliseconds(400),
        probe: () async throws -> [OllamaModel]
    ) async -> ModelInventory {
        var lastError: Error?
        for attempt in 1...max(1, attempts) {
            do {
                let installed = try await probe()
                let usable = installed.filter { !ModelCatalog.isKnownUnsuitable($0.name) }
                return usable.isEmpty ? .empty : .usable(usable)
            } catch {
                lastError = error
                guard attempt < max(1, attempts) else { break }
                do {
                    try await Task.sleep(for: pause)
                } catch {
                    // Abgebrochen: nicht weiter versuchen, aber auch nicht
                    // behaupten, es sei nichts installiert.
                    break
                }
            }
        }
        return .unavailable(lastError?.localizedDescription ?? "keine Antwort")
    }

    private static func detailText(for progress: OllamaClient.PullProgress, model: String) -> String {
        guard progress.totalBytes > 0 else {
            return progress.status.isEmpty ? model : progress.status
        }
        return "\(model) – \(OllamaInstaller.byteText(progress.completedBytes))"
            + " von \(OllamaInstaller.byteText(progress.totalBytes))"
    }
}
