import Foundation

/// Contrato que cumple cada uno de los 16 detectores.
public protocol AgentDetector: Sendable {
    var agent: AgentID { get }
    /// Nombres de proceso a buscar en `ps` (minúsculas, match por contains).
    var processHints: [String] { get }
    /// Basenames EXACTOS del binario (minúsculas): para CLIs ambiguos
    /// tipo `pi` donde un contains cascaría con `pip`, `pix`…
    var processBasenames: [String] { get }
    /// Exclusiones (minúsculas): si el comando las contiene, se descarta.
    /// Evita falsos positivos como CursorUIViewService de Apple.
    var processExclusions: [String] { get }
    /// Rutas de sesión/config a vigilar. `~` se expande. Pueden no existir.
    var sessionPaths: [String] { get }
    func detect(with snapshot: SystemSnapshot) -> [AgentSession]
}

public extension AgentDetector {
    var processExclusions: [String] { [] }
    var processBasenames: [String] { [] }

    func detect(with snapshot: SystemSnapshot) -> [AgentSession] {
        // `command` ya llega en minúsculas y `base` viene precalculado
        // en el snapshot (ver LiveProcess): aquí no se convierte ni se
        // divide nada — era el mayor costo de CPU de la pasada
        // (~56.000 allocations cada2 s con16 detectores × ~700 procesos).
        let procs = snapshot.processes.filter { p in
            let cmd = p.command
            guard !processExclusions.contains(where: { cmd.contains($0) }) else { return false }
            if processHints.contains(where: { cmd.contains($0) }) { return true }
            return processBasenames.contains { p.base == $0 }
        }
        let files = sessionPaths.flatMap { expandSessionFiles($0) }

        // Sin proceso ni archivos: no activo.
        if procs.isEmpty && files.isEmpty { return [] }

        let latestMtime = files.map { $0.mtime }.max()
        let latestPath = files.max(by: { $0.mtime < $1.mtime })?.path
        // Prioriza el binario real (basename) sobre procesos que solo contienen
        // el hint en sus argumentos (ej. node corriendo dentro de un worktree).
        func basenameMatches(_ command: String) -> Bool {
            let base = command.split(separator: "/").last.map(String.init)?.lowercased() ?? ""
            return processHints.contains { base.contains($0.trimmingCharacters(in: .whitespaces)) }
        }
        let ranked = procs.sorted { basenameMatches($0.command) && !basenameMatches($1.command) }
        let cpu: Double = procs.map { $0.cpu }.max() ?? 0
        let pid: Int32? = ranked.first?.pid

        let status: AgentStatus
        let detail: String?
        let freshFiles = files.contains { $0.mtime.timeIntervalSinceNow > -60 }
        if let waiting = checkWaitingNeedle(in: files), !procs.isEmpty || freshFiles {
            status = .waiting; detail = waiting
        } else if !procs.isEmpty, (cpu > 5.0 || isRecent(latestMtime, within: 60)) {
            status = .working; detail = latestPath
        } else if !procs.isEmpty {
            status = isRecent(latestMtime, within: 300) ? .done : .idle
            detail = latestPath
        } else if isRecent(latestMtime, within: 60) {
            // Sin proceso reconocido pero el log se está escribiendo
            // AHORA: en uso (agentes de extensión cuyo host no matchea).
            status = .working; detail = latestPath
        } else if isRecent(latestMtime, within: 600) {
            // Había actividad reciente pero el proceso murió.
            status = .crashed; detail = latestPath
        } else {
            return []
        }

        let sid = latestPath ?? "\(agent.rawValue)-proc"

        // Instancias: si hay VARIOS binarios principales del mismo agente
        // (p. ej. tres TUIs de OpenCode en terminales distintas) y está
        // trabajando, cada proceso es SU fila: se ven las conversaciones
        // por separado en lugar de una sola. Se ignoran los de
        // infraestructura (serve/daemon/--service).
        let infra = ["serve", "daemon", "--service"]
        let primary = ranked.first.map { $0.base } ?? ""
        let instances = procs.filter { p in
            !primary.isEmpty && p.base == primary
                && !infra.contains { p.command.contains($0) }
        }
        .sorted { $0.cpu > $1.cpu }
        let split = instances.count > 1 && status == .working
        let targets: [(pid: Int32?, cpu: Double)] = split
            ? instances.map { ($0.pid, $0.cpu) }
            : [(ranked.first?.pid, cpu)]

        return targets.map { t in
            // Cada instancia con su propio CPU: la quieta no se cuelga
            // de la trabajando (va a "inactivo" en recientes).
            let st: AgentStatus = (split && t.cpu <= 0.5) ? .idle : status
            return AgentSession(
                agent: agent,
                sessionID: split ? "\(sid)#\(t.pid ?? 0)" : sid,
                status: st,
                pid: t.pid,
                cpuPercent: procs.isEmpty ? nil : (split ? t.cpu : cpu),
                lastActivity: latestMtime,
                projectPath: nil,
                detail: detail)
        }
    }

    private func isRecent(_ date: Date?, within seconds: TimeInterval) -> Bool {
        guard let d = date else { return false }
        return Date().timeIntervalSince(d) < seconds
    }

    /// Lee SOLO el final del fichero (últimos64 KB) en vez del
    /// fichero entero: la pregunta está al final del log, y
    /// `String(contentsOfFile:)` leía logs de decenas de MB — un
    /// agente activo (OpenCode escribe su log a cada paso) costaba
    /// ~530 ms por pasada de2 s. Los binarios (sqlite de Codex, la
    /// base de OpenCode) se decodifican con pérdidas: sus páginas
    /// contienen el texto de los logs y las agujas deben poder
    /// encontrarlo igual (`questionLine` ya descarta lo no imprimible
    /// al extraer la línea).
    private static func tailOfFile(_ path: String, maxBytes: UInt64 = 65536) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let size = fh.seekToEndOfFile()
        let start = size > maxBytes ? size - maxBytes : 0
        fh.seek(toFileOffset: start)
        let data = fh.readDataToEndOfFile()
        guard !data.isEmpty else { return "" }
        if let s = String(data: data, encoding: .utf8) { return s }
        // Cortado a mitad de un multibyte: se descartan los primeros
        // bytes hasta que decodifique (máx.3 intentos).
        for skip in 1..<min(4, data.count) {
            if let s = String(data: data.dropFirst(skip), encoding: .utf8) { return s }
        }
        // Binario (sqlite/wal): decodificación con pérdidas para que
        // las agujas encuentren el texto embebido en las páginas.
        return String(decoding: data, as: UTF8.self)
    }

    /// Heurística "needs your yes": busca approval/permission en logs recientes.
    /// Devuelve la LÍNEA de la pregunta (no la ruta) para mostrarla tal cual.
    ///
    /// El resultado se cachea por RUTA + mtime (ver `NeedleCache`): el
    /// log solo cambia al escribir, así que releer los mismos8 KB cada
    ///2 s (hasta ~96 ficheros por pasada) era la mayor parte de la
    /// latencia y de la CPU de `poll`.
    ///
    /// OJO: los prompts viven en el TUI, no siempre en fichero (OpenCode
    /// pregunta en el terminal, no en su sqlite). Por eso la lista cubre
    /// las redacciones reales de cada CLI (EN + ES) y no solo "approval".
    private func checkWaitingNeedle(in files: [SessionFile]) -> String? {
        // Lo más nuevo primero EN GLOBAL (las rutas van en orden fijo y
        // la evidencia reciente podría quedar fuera del prefix).
        for f in files.sorted(by: { $0.mtime > $1.mtime }).prefix(12)
            where f.mtime.timeIntervalSinceNow > -300 {
            let cached = NeedleCache.shared.lookup(path: f.path, mtime: f.mtime)
            if cached.found {
                // Mismo contenido: si ya se había encontrado la
                // pregunta se devuelve; si no, al siguiente fichero.
                if let hit = cached.hit { return hit }
                continue
            }
            guard let full = Self.tailOfFile(f.path), !full.isEmpty else {
                NeedleCache.shared.store(path: f.path, mtime: f.mtime, hit: nil)
                continue
            }
            let raw = String(full.suffix(8000)) // la pregunta está al final
            if let r = Self.waitingNeedle(in: raw) {
                let hit = Self.questionLine(around: r.lowerBound, in: raw)
                    ?? Self.questionRun(around: r.lowerBound, in: raw)
                    ?? "waiting: \(f.path)"
                NeedleCache.shared.store(path: f.path, mtime: f.mtime, hit: hit)
                return hit
            }
            NeedleCache.shared.store(path: f.path, mtime: f.mtime, hit: nil)
        }
        return nil
    }

    /// Redacciones reales de "te necesito" en los CLIs (EN + ES).
    /// Pura para poder testearla sin ficheros ni procesos.
    /// Devuelve el rango en `raw` (caso original, para pintar la línea).
    static func waitingNeedle(in raw: String) -> Range<String.Index>? {
        let needles = [
            "needs your", "need your approval", "needs approval",
            "approval required", "permission required", "permission needed",
            "awaiting your", "waiting for your", "waiting on you",
            "action required", "input required", "user input",
            "confirm to proceed", "confirm to continue",
            "do you want to proceed", "do you want to continue",
            "shall i proceed", "shall i continue", "should i proceed",
            "should i continue", "can i proceed",
            "press enter to", "press any key",
            "allow?", "allow this", "always allow",
            "allow once", "allow always", "allow all",
            "approve", "approval", "permission",
            "confirm", "yes/no", "[y/n]", "(y/n)", "(y or n)",
            "are you sure", "is this ok", "is that ok",
            "your approval", "grant access",
            "quieres que", "deseas que", "permiso", "autoriz",
            "confirmar", "continuar?", "continuo?", "procedo?",
            "¿confirmas", "¿continúo", "¿sigo",
        ]
        // Una pasada por aguja sobre el final del log: solo se ejecuta
        // al cambiar el fichero (el resto lo sirve la caché por mtime).
        return needles.compactMap({ raw.range(of: $0, options: .caseInsensitive) })
            .min(by: { $0.lowerBound < $1.lowerBound })
    }

    /// Extrae la línea que contiene la pregunta (caso original), limpia de
    /// ANSI y capada. nil si es binario (sqlite) o vacía → fallback a ruta.
    static func questionLine(around idx: String.Index, in raw: String) -> String? {
        let lineStart = raw[..<idx].lastIndex(of: "\n").map { raw.index(after: $0) } ?? raw.startIndex
        let lineEnd = raw[idx...].firstIndex(of: "\n") ?? raw.endIndex
        let candidate = String(raw[lineStart..<lineEnd])
        // Binario (sqlite): exige mayoría imprimible sobre el original.
        let printable = candidate.unicodeScalars.filter { ($0.isASCII && $0.value >= 32) || $0.value == 9 }.count
        guard !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !candidate.contains("\0"), // binario (sqlite) siempre los trae
              Double(printable) / Double(max(1, candidate.count)) > 0.7 else { return nil }
        // Pela controles/ANSI para pintar limpio en la píldora.
        var line = candidate
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .filter { $0.isASCII && ($0 >= " " || $0 == "\t") }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        if line.count > 160 { line = String(line.prefix(160)) + "…" }
        return line
    }

    /// Segmento legible alrededor del hallazgo para BINARIOS (sqlite):
    /// ahí no hay "líneas" (todo va separado por \0) y `questionLine`
    /// devuelve nil por diseño. Se toma una ventana de ±160 caracteres
    /// cortada por el \0 o salto más cercano a cada lado, se pelan
    /// controles/ANSI y se exige alguna palabra legible (≥3 letras):
    /// sin eso, un id binario cualquiera colaría como "pregunta".
    static func questionRun(around idx: String.Index, in raw: String) -> String? {
        let dist = raw.distance(from: raw.startIndex, to: idx)
        let lo = raw.index(raw.startIndex, offsetBy: max(0, dist - 160))
        let hi = raw.index(raw.startIndex,
                           offsetBy: min(raw.count, dist + 160))
        let window = String(raw[lo..<hi])
        let rel = dist - raw.distance(from: raw.startIndex, to: lo)
        guard let widx = window.index(window.startIndex, offsetBy: rel,
                                      limitedBy: window.endIndex) else { return nil }
        let left = window[..<widx].lastIndex(where: { $0 == "\0" || $0 == "\n" })
            .map { window.index(after: $0) } ?? window.startIndex
        let right = window[widx...].firstIndex(where: { $0 == "\0" || $0 == "\n" })
            ?? window.endIndex
        var piece = String(window[left..<right])
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .filter { $0.isASCII && ($0 >= " " || $0 == "\t") }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard piece.range(of: "[A-Za-zÀ-ÿ]{3,}", options: .regularExpression) != nil,
              !piece.isEmpty else { return nil }
        if piece.count > 160 { piece = String(piece.prefix(160)) + "…" }
        return piece
    }
}

// MARK: - Caché de la heurística "needs your yes"

/// Resultado de la búsqueda en un log, cacheado por RUTA + mtime: si
/// el fichero no se ha tocado, el contenido (y por tanto la respuesta)
/// es el mismo, así que no hace falta releerlo. Compartida por todos
/// los detectores (los caminos de sesión se solapan entre agentes).
private final class NeedleCache {
    static let shared = NeedleCache()
    private struct Entry { let mtime: Date; let hit: String? }
    private let lock = NSLock()
    private var map: [String: Entry] = [:]

    /// `found = false` → no está cacheado (hay que leer el fichero).
    func lookup(path: String, mtime: Date) -> (found: Bool, hit: String?) {
        lock.lock(); defer { lock.unlock() }
        guard let e = map[path], e.mtime == mtime else { return (false, nil) }
        return (true, e.hit)
    }

    func store(path: String, mtime: Date, hit: String?) {
        lock.lock(); defer { lock.unlock() }
        if map.count > 400 { map.removeAll() }
        map[path] = Entry(mtime: mtime, hit: hit)
    }
}

// MARK: - Juez de episodios (anti-spam de avisos)

// Decisiones puras para los avisos de agente: solo al completar episodios
// de verdad (no por parpadeos del detector ni subagentes que van y vienen).
public enum EpisodeJudge {
    /// Trabajo mínimo para que un done avise (igual que antes).
    public static let doneMinWorked: TimeInterval = 20
    /// El done debe mantenerse este tiempo (antes 10 s: los subagentes
    /// largos dejaban el proceso quieto y disparaban avisos falsos).
    public static let donePersistence: TimeInterval = 45
    /// La pregunta debe seguir ahí este tiempo (evita parpadeos).
    public static let waitPersistence: TimeInterval = 5
    /// Enfriamiento por defecto entre avisos de fin del MISMO agente.
    /// Ajustable en Ajustes → Avisos (0 = sin enfriamiento).
    public static let doneCooldown: TimeInterval = 180

    /// ¿Arranca el reloj de done? Solo working/waiting → done con curro.
    public static func shouldStartDoneClock(prev: AgentStatus?, current: AgentStatus, worked: TimeInterval) -> Bool {
        guard current == .done, prev == .working || prev == .waiting else { return false }
        return worked >= doneMinWorked
    }

    /// ¿Avisa el done? Solo si sigue en done y no es el mismo request
    /// ya avisado (sin quietud/idle/crash de por medio).
    public static func shouldToastDone(stillDone: Bool, sameRequestNotified: Bool) -> Bool {
        stillDone && !sameRequestNotified
    }

    /// ¿Arranca el reloj de espera? Solo al ENTRAR en waiting (una vez
    /// por episodio: waiting → waiting no re-dispara).
    public static func shouldStartWaitClock(prev: AgentStatus?, current: AgentStatus) -> Bool {
        current == .waiting && prev != .waiting
    }

    /// ¿Puede salir un aviso de fin para este agente? Con `cooldown` > 0
    /// se exige que la píldora anterior del mismo agente quede atrás:
    /// así uno que encadena peticiones cortas no avisa en cada una.
    /// `last == nil` (nunca avisado) siempre pasa.
    public static func allowsDoneNotice(last: Date?, now: Date,
                                        cooldown: TimeInterval) -> Bool {
        guard cooldown > 0, let last else { return true }
        return now.timeIntervalSince(last) >= cooldown
    }
}

// MARK: - Snapshot del sistema

public struct LiveProcess: Sendable {
    public var pid: Int32
    /// Proceso padre (0 = desconocido): permite trazar QUIÉN lanzó
    /// un agente (shell del usuario vs. app de fondo).
    public var ppid: Int32
    /// Comando del proceso SIEMPRE en minúsculas: los detectores solo
    /// hacen `contains` sobre él, así que se convierte UNA vez al
    /// crear la fila (antes cada detector lo volvía a convertir en los
    /// ~700 procesos: ~11.000 copias por pasada).
    public var command: String
    public var cpu: Double
    /// Basename del binario (primer token → última barra →
    /// minúsculas), precalculado UNA vez por snapshot: `detect` lo
    /// recalculaba con `split` para cada proceso y cada detector
    /// (~56.000 allocations por pasada de2 s).
    public var base: String

    public init(pid: Int32, command: String, cpu: Double, ppid: Int32 = 0, base: String? = nil) {
        let cmd = command.lowercased()
        self.pid = pid
        self.ppid = ppid
        self.command = cmd
        self.cpu = cpu
        self.base = base ?? Self.basename(of: cmd)
    }

    /// Primer token del comando → última componente de ruta →
    /// minúsculas (misma heurística que usaban los detectores).
    public static func basename(of command: String) -> String {
        let first = command.split(separator: " ").first.map(String.init) ?? command
        return (first.split(separator: "/").last.map(String.init) ?? first).lowercased()
    }
}

public struct SessionFile: Sendable {
    public var path: String
    public var mtime: Date
}

public struct SystemSnapshot: Sendable {
    public var processes: [LiveProcess]
    public var now = Date()
    /// Índice pid→proceso, construido UNA vez por snapshot. Lo usa
    /// `userLaunched` para no rehacer el diccionario (unos700
    /// inserts) en cada sesión candidata: eran ~150 ms de CPU cada
    /// dos segundos.
    public var byPid: [Int32: LiveProcess] = [:]

    public init(processes: [LiveProcess]) {
        self.processes = processes
        var d: [Int32: LiveProcess] = [:]
        d.reserveCapacity(processes.count)
        for p in processes { d[p.pid] = p }
        self.byPid = d
    }
    /// Compat: tuplas (command, pid, cpu) como las devuelve `ps`.
    public init(tuples: [(String, Int32, Double)]) {
        self.init(processes: tuples.map { LiveProcess(pid: $0.1, command: $0.0, cpu: $0.2) })
    }
}

/// Flag de diagnóstico de rendimiento: se evalúa UNA vez.
/// (`ProcessInfo.processInfo.environment` reconstruye el diccionario
/// completo en cada acceso: ~0,05 ms × ~220 llamadas por pasada.)
private let notchPerfLog = ProcessInfo.processInfo.environment["NOTCH_PERF"] != nil

func expandSessionFiles(_ pattern: String) -> [SessionFile] {
    guard notchPerfLog else { return expandSessionFilesInner(pattern) }
    let t0 = Date()
    let out = expandSessionFilesInner(pattern)
    fputs("NOTCH-FILES \(Int(Date().timeIntervalSince(t0) * 1000))ms n=\(out.count) \(pattern)\n", stderr)
    return out
}

private func expandSessionFilesInner(_ pattern: String) -> [SessionFile] {
    let expanded = (pattern as NSString).expandingTildeInPath
    let fm = FileManager.default
    var out: [SessionFile] = []
    if let attrs = try? fm.attributesOfItem(atPath: expanded),
       let mtime = attrs[.modificationDate] as? Date {
        // Si es directorio, coge los N más recientes dentro (1 nivel).
        var isDir: ObjCBool = false
        fm.fileExists(atPath: expanded, isDirectory: &isDir)
        if isDir.boolValue {
            // OJO: `contentsOfDirectory` no ordena: hay que pedir la
            // fecha de TODOS antes de recortar. El `prefix(40)` previo
            // se quedaba con 40 arbitrarios y en carpetas grandes
            // (shell/ de OpenCode, con cientos de .out) el más nuevo
            // —el que trae la pregunta— quedaba fuera y el waiting no
            // se detectaba nunca.
            let kids = (try? fm.contentsOfDirectory(atPath: expanded)) ?? []
            var dated: [SessionFile] = []
            dated.reserveCapacity(min(kids.count, 400))
            for k in kids.prefix(400) {
                let p = (expanded as NSString).appendingPathComponent(k)
                if let a = try? fm.attributesOfItem(atPath: p),
                   let m = a[.modificationDate] as? Date {
                    // Para .sqlite con -wal, usa el wal si es más nuevo.
                    dated.append(SessionFile(path: p, mtime: m))
                }
            }
            dated.sort { $0.mtime > $1.mtime }
            return Array(dated.prefix(10))
        }
        return [SessionFile(path: expanded, mtime: mtime)]
    }
    return []
}
