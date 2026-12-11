import Foundation

/// Lee `ps aux` sin permisos especiales (igual que Lumio: sin Screen Recording).
public enum ProcessMonitor {
    public static func snapshot() -> SystemSnapshot {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        // ppid además de pid: con él se traza la cadena de padres y
        // se sabe si el agente lo lanzó el usuario (ver userLaunched).
        proc.arguments = ["-axo", "pid=,ppid=,pcpu=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            // Leer ANTES de waitUntilExit: si el hijo llena el pipe (ps con
            // cientos de procesos) y nadie lee, hijo y padre se bloquean.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            return parsePsOutput(out)
        } catch { return SystemSnapshot(processes: []) }
    }

    /// Marcas de OTROS agentes/CLIs que no están en los16: si corren y
    /// ningún detector los reclama, se avisan por stderr (auditoría).
    public static let otherAgentBrands = [
        "aider", "goose", "windsurf", "trae", "roo-code", "roo code",
        "continue.dev", "sourcegraph cody", "tabnine", "codeium",
        "amazon q", "devin", "augment", "claude-dev", "factory",
    ]

    /// Procesos con marca conocida que NINGÚN detector reclama.
    /// Devuelve líneas "marca: comando" (dedupe por marca).
    public static func unmappedAgents(in snap: SystemSnapshot) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        let detectors = AllDetectors.all
        for p in snap.processes {
            let cmd = p.command
            guard let brand = otherAgentBrands.first(where: { cmd.contains($0) }) else { continue }
            let claimed = detectors.contains { d in
                !d.processExclusions.contains(where: { cmd.contains($0) })
                    && d.processHints.contains(where: { cmd.contains($0) })
            }
            guard !claimed else { continue }
            guard seen.insert(brand).inserted else { continue }
            out.append("\(brand): \(String(cmd.prefix(140)))")
        }
        return out
    }

    static func parsePsOutput(_ out: String) -> SystemSnapshot {
        var rows: [LiveProcess] = []
        for line in out.split(separator: "\n") {
            // Formato: "  PID PPID %CPU COMMAND" (COMMAND lleva
            // espacios: maxSplits=3 y COMMAND se queda con lo que sobre).
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]) else { continue }
            let ppid = Int32(parts[1]) ?? 0
            // Este Mac usa coma decimal en `ps` (locale es_ES): "5,5".
            let cpu = Double(parts[2].replacingOccurrences(of: ",", with: ".")) ?? 0
            rows.append(LiveProcess(pid: pid, command: String(parts[3]), cpu: cpu, ppid: ppid))
        }
        return SystemSnapshot(processes: rows)
    }

    // MARK: - ¿Quién lo lanzó? (avisos solo al usuario)

    /// Shells y multiplexores: lo que hay debajo de una terminal que
    /// ABRE EL USUARIO. Si un agente cuelga de uno (o de NOTCH), lo
    /// lanzó él; si cuelga de launchd o de otra app, no.
    private static let userShells: Set<String> = [
        "zsh", "bash", "sh", "fish", "tcsh", "csh", "ksh", "dash",
        "nu", "screen", "tmux", "pwsh", "wish",
    ]

    /// ¿Este proceso (o alguno de sus padres) nace de un shell o de
    /// NOTCH? Entonces lo lanzó el usuario y sus avisos SÍ salen.
    /// Un proceso huérfano de launchd, un helper de otra app o un
    /// daemon de fondo: nunca.
    public static func userLaunched(pid: Int32?, in snap: SystemSnapshot) -> Bool {
        guard let pid, pid > 1 else { return false }
        // El índice pid→proceso viene YA construido en el snapshot:
        // reconstruirlo aquí (~700 inserts) por cada candidata costaba
        // unos150 ms de CPU cada2 s.
        let byPid = snap.byPid
        var seen = Set<Int32>()
        var cur = pid
        var hops = 0
        while cur > 1, hops < 32, seen.insert(cur).inserted {
            // Sin dato del ancestro: no se puede DEMOSTRAR que lo
            // lanzó el usuario → se queda sin avisos (conservador).
            guard let p = byPid[cur] else { return false }
            let cmd = p.command // ya en minúsculas (ver LiveProcess)
            let first = cmd.split(separator: " ").first.map(String.init) ?? cmd
            var base = first.split(separator: "/").last.map(String.init) ?? first
            // Shell de login: el argv[0] viene como "-zsh" / "-bash".
            if base.hasPrefix("-") { base.removeFirst() }
            if userShells.contains(base) { return true }
            if cmd.contains("notchapp") { return true }
            guard p.ppid > 0 else { return false }
            cur = p.ppid
            hops += 1
        }
        return false
    }

    /// ¿El USUARIO tiene este agente lanzado en una terminal (o en
    /// NOTCH)? El detector devuelve una sola fila por agente y el pid
    /// que reporta es arbitrario entre instancias (TUI vs. serve
    /// daemon), así que la pregunta se responde mirando TODOS los
    /// procesos del agente: si ALGUNO cuelga de un shell, sus avisos
    /// salen; si todos corren de fondo (launchd, otra app), no.
    public static func userLaunched(agent: AgentID, in snap: SystemSnapshot) -> Bool {
        guard let d = AllDetectors.all.first(where: { $0.agent == agent }) else { return false }
        return snap.processes.contains { p in
            let cmd = p.command // ya en minúsculas (ver LiveProcess)
            guard !d.processExclusions.contains(where: { cmd.contains($0) }) else { return false }
            // `base` viene precalculado en el snapshot: partir el
            // comando aquí costaba dos allocations por proceso y por
            // sesión candidata (≈8.000 por pasada).
            let base = p.base
            let hint = d.processHints.contains { cmd.contains($0) }
                || d.processBasenames.contains { base == $0 }
            guard hint else { return false }
            return userLaunched(pid: p.pid, in: snap)
        }
    }
}

/// Agrega los 16 detectores y publica el estado global.
public final class MonitorEngine: Sendable {
    private let detectors: [any AgentDetector]
    public init(detectors: [any AgentDetector] = AllDetectors.all) {
        self.detectors = detectors
    }

    /// Una pasada: todos los agentes activos ahora mismo.
    public func poll(snapshot: SystemSnapshot? = nil) -> [AgentSession] {
        let snap = snapshot ?? ProcessMonitor.snapshot()
        let perf = ProcessInfo.processInfo.environment["NOTCH_PERF"] != nil
        var out: [AgentSession] = []
        out.reserveCapacity(detectors.count)
        for d in detectors {
            let t = Date()
            out += d.detect(with: snap)
            if perf {
                fputs("NOTCH-DETECT \(d.agent.rawValue) \(Int(Date().timeIntervalSince(t) * 1000))ms\n", stderr)
            }
        }
        return out.sorted { $0.agent.rawValue < $1.agent.rawValue }
    }

    /// Los que necesitan tu "yes" (waiting) primero, como el notch de Lumio.
    public func needsAttention(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.filter { $0.status == .waiting }
    }
}
