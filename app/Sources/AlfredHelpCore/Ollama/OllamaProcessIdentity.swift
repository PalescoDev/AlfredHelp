import Darwin
import Foundation

/// Identität eines Prozesses – PID **und** Startzeitpunkt.
///
/// Warum nicht die PID allein: PIDs werden wiederverwendet. Ein Vermerk „ich
/// habe Prozess 4711 gestartet" ist nach einem Absturz von AlfredHelp wertlos,
/// weil 4711 beim nächsten Start irgendein fremdes Programm sein kann – und
/// ein Signal an diesen Prozess wäre dann ein Abschuss, den niemand verlangt
/// hat. Der Startzeitpunkt macht aus der PID eine eindeutige Kennung: der
/// Kernel führt ihn mikrosekundengenau, und zwei Prozesse mit derselben PID
/// können nicht zur selben Mikrosekunde gestartet sein.
///
/// Der Vergleich ist deshalb **Pflicht**, nicht Kür.
struct ProcessIdentity: Sendable, Equatable, Codable {
    var pid: pid_t
    /// Startzeitpunkt, wie der Kernel ihn führt: Sekunden und Mikrosekunden.
    /// Ganzzahlig gespeichert, damit der Vergleich exakt ist und nicht an
    /// einer Fließkommarundung scheitert.
    var startSeconds: Int64
    var startMicroseconds: Int32

    /// Liest die Identität eines laufenden Prozesses, oder `nil`, wenn es ihn
    /// nicht (mehr) gibt.
    ///
    /// `sysctl(KERN_PROC_PID)` statt `proc_pidinfo`: Es braucht keine
    /// besonderen Rechte, liegt in libSystem und liefert `kinfo_proc` mit
    /// `p_starttime` in einem Aufruf. Besonderheit, über die man leicht
    /// stolpert: existiert die PID nicht, gibt `sysctl` **0** zurück und setzt
    /// nur `size` auf 0 – der Rückgabewert allein ist also keine Antwort.
    static func current(pid: pid_t) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let status = mib.withUnsafeMutableBufferPointer { pointer in
            sysctl(pointer.baseAddress, u_int(pointer.count), &info, &size, nil, 0)
        }
        guard status == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_starttime
        return ProcessIdentity(
            pid: pid,
            startSeconds: Int64(start.tv_sec),
            startMicroseconds: Int32(start.tv_usec)
        )
    }

    /// Lebt genau dieser Prozess noch – nicht bloß irgendeiner mit dieser PID?
    var isStillAlive: Bool { ProcessIdentity.current(pid: pid) == self }

    /// Startzeitpunkt als Zeitstempel, vergleichbar mit
    /// `Date().timeIntervalSince1970`.
    ///
    /// Beide Werte kommen aus derselben Uhr (`gettimeofday`), deshalb ist der
    /// Vergleich zulässig. Er ist allerdings eine *Wanduhr*: wird die
    /// Systemzeit in genau dem Sekundenbruchteil zwischen Bezugspunkt und
    /// Prozessstart gestellt, kann er irren. Die Richtung des Irrtums ist
    /// bewusst die harmlose – siehe `shouldOwnLaunchedApplication`.
    var startedAt: TimeInterval {
        TimeInterval(startSeconds) + TimeInterval(startMicroseconds) / 1_000_000
    }
}

/// Merkt sich über Programmstarts hinweg, welchen `ollama serve` AlfredHelp
/// selbst gestartet hat.
///
/// Der Grund: Geht AlfredHelp nicht geordnet (SIGKILL, Absturz, „Sofort
/// beenden"), läuft `applicationWillTerminate` nicht, und ein über
/// `runAndReplaceServe` gestarteter Kindprozess läuft unbegrenzt weiter. Beim
/// nächsten Start sah AlfredHelp auf Port 11434 einen erreichbaren Dienst,
/// hielt ihn für fremdes Eigentum – und der Zustand war von keiner Seite mehr
/// aufräumbar. Dieser Vermerk ist der fehlende Faden zur eigenen Waise.
struct ManagedServeRecord: Sendable, Equatable, Codable {
    var identity: ProcessIdentity

    /// Liegt im eigenen Application-Support-Ordner, nicht in den
    /// Einstellungen: es ist ein flüchtiger Laufzeitzustand, der beim
    /// Zurücksetzen der App nicht mitgesichert werden soll.
    static func fileURL(
        containerName: String = "AlfredHelp",
        manager: FileManager = .default
    ) -> URL? {
        guard let support = try? manager.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ) else { return nil }
        let directory = support.appendingPathComponent(containerName, isDirectory: true)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("ollama-serve.json")
    }

    static func write(_ identity: ProcessIdentity, to url: URL?) {
        guard let url else { return }
        guard let data = try? JSONEncoder().encode(ManagedServeRecord(identity: identity)) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    static func clear(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Liest den Vermerk und gibt die Identität nur zurück, wenn der
    /// vermerkte Prozess **noch derselbe** ist.
    ///
    /// Ein veralteter Vermerk (Prozess beendet, oder PID inzwischen von einem
    /// fremden Programm belegt) liefert `nil` – und wird gleich mit
    /// aufgeräumt, damit die Frage nicht bei jedem Start neu gestellt wird.
    static func readLiving(from url: URL?) -> ProcessIdentity? {
        guard let url, let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(ManagedServeRecord.self, from: data)
        else { return nil }
        guard record.identity.isStillAlive else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return record.identity
    }
}
