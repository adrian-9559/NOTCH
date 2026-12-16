#if os(macOS)
import AppKit
import Darwin
import SwiftUI

// MARK: - Modelo

/// Un puerto TCP en escucha (o que acaba de dejar de estarlo).
struct ServerEntry: Identifiable, Equatable {
    /// Estado real del puerto, comprobado con una conexión TCP.
    enum Status { case unknown, open, closed }

    var id: Int { port }
    var port: Int
    /// Dirección enlazada según lsof (`*`, `127.0.0.1`, IP LAN…): el
    /// sondeo va A ESA dirección, no siempre a localhost.
    var host: String
    var pid: Int32
    var proc: String
    var cmd: String
    /// Comando completo (`ps -o command`, capado): para deducir QUÉ
    /// sirve el puerto (el nombre de lsof en node/python es solo
    /// «node»). Se rellena en el mismo barrido que `path`.
    var cmdFull: String = ""
    var user: String
    var isWeb: Bool
    var title: String?
    var status: Status = .unknown
    /// ¿Respondió por HTTP(S)? `nil` = aún no se ha intentado. Sirve
    /// para no etiquetar «Web» a un puerto que solo parece web (p. ej.
    /// ControlCenter en 5000/7000).
    var served: Bool? = nil
    /// Ruta del binario (de `ps`): decide si es un servicio que se
    /// puede cerrar desde aquí o algo de sistema/app.
    var path: String = ""
    /// Conexiones ESTABLISHED sobre este puerto (de `lsof`).
    var conns: Int = 0
    /// Código HTTP y latencia de la última sonda (si respondió).
    var httpCode: Int? = nil
    var httpMs: Double? = nil

    var displayTitle: String {
        if let t = title, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return t }
        return proc
    }

    /// Solo se puede cerrar desde la UI un servicio de USUARIO: se
    /// descartan root, PID bajos y binarios de sistema (misma regla
    /// que «Terminar» en la pestaña Mac). Las apps .app SÍ se pueden
    /// cerrar, pero siempre tras el aviso con PID (el usuario confirma).
    var closable: Bool {
        guard pid > 500, user != "root" else { return false }
        guard !path.isEmpty else { return true }
        // macOS monta /usr… en /System/Volumes/Data: se quita el
        // prefijo del firmlink antes de comparar.
        var p = path
        if p.hasPrefix("/System/Volumes/Data/") {
            p = String(p.dropFirst("/System/Volumes/Data".count))
        }
        let systemPaths = ["/System/", "/Library/Apple/", "/usr/sbin/", "/usr/libexec/", "/sbin/", "/bin/"]
        return !systemPaths.contains { p.hasPrefix($0) }
    }

    /// URL para «Abrir»: https en los puertos TLS conocidos. Una IP
    /// v6 literal (`::1`) va entre corchetes, como manda la URL.
    var webURL: String {
        let scheme = (port == 443 || port == 8443) ? "https" : "http"
        var h = (host == "*" || host.isEmpty) ? "127.0.0.1" : host
        if h.contains(":") && !h.hasPrefix("[") { h = "[\(h)]" }
        return "\(scheme)://\(h):\(port)"
    }

    /// Color de estado (punto, raíl y borde de la fila).
    var statusColor: Color {
        switch status {
        case .open: return Color(hex: "2FBF71")
        case .closed: return Color(hex: "E0574B")
        case .unknown: return Color(hex: "8A8A8E")
        }
    }

    /// ¿Solo escucha en este Mac? `*`/0.0.0.0/:: o una IP LAN exponen
    /// el puerto a la red (útil saberlo antes de abrirlo en un café).
    var isLocalOnly: Bool {
        let h = host.lowercased()
        return h == "127.0.0.1" || h == "localhost" || h == "::1" || h == "[::1]"
    }

    /// Qué lo sirve, deducido del comando completo (vite/next/postgres…):
    /// dice DE QUÉ es el puerto de un vistazo cuando aún no hay título
    /// HTTP (o cuando el título es genérico como «Vite + React»).
    var serviceGuess: String? {
        let c = (cmdFull + " " + proc + " " + path).lowercased()
        let table: [(String, [String])] = [
            ("Next.js", ["next-server", "next dev", "next start"]),
            ("Vite", ["vite"]),
            ("Nuxt", ["nuxt"]),
            ("Astro", ["astro"]),
            ("Expo", ["expo", "metro"]),
            ("Node dev", ["tsx watch", "ts-node", "nodemon", "--watch"]),
            ("Django", ["django", "gunicorn", "uvicorn"]),
            ("Flask", ["flask"]),
            ("Rails", ["rails", "puma"]),
            ("PHP dev", ["php -s", "php -S"]),
            ("Postgres", ["postgres"]),
            ("Redis", ["redis-server"]),
            ("Mongo", ["mongod"]),
            ("MySQL", ["mysqld", "mariadb"]),
            ("Ollama", ["ollama"]),
            ("SSH", ["ssh -l", "ssh -r", "ssh -w"]),
            ("nginx", ["nginx"]),
            ("Caddy", ["caddy"]),
            ("Docker", ["docker"]),
        ]
        for (name, hints) in table where hints.contains(where: { c.contains($0) }) {
            return name
        }
        return nil
    }

    /// Chip HTTP: 2xx verde, 3xx/4xx ámbar, otro rojo.
    var httpColor: Color {
        guard let c = httpCode else { return Color.white.opacity(0.4) }
        switch c {
        case 200..<300: return Color(hex: "2FBF71")
        case 300..<500: return Color(hex: "D9A514")
        default: return Color(hex: "E0574B")
        }
    }
}

/// Cambio reciente de la tabla (arrancó / se cayó), para el registro.
struct ServerEvent: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let port: Int
    let name: String
    let up: Bool
}

/// Detalle perezoso de una fila (comando completo + antigüedad).
struct ServerDetail: Equatable {
    var command: String = ""
    var uptime: String = ""
    /// Carpeta de trabajo del proceso (`lsof -d cwd`): dice A QUÉ
    /// proyecto pertenece el puerto cuando hay varios checkouts.
    var cwd: String = ""
}

// MARK: - Store

final class ServersStore: ObservableObject {
    @Published var items: [ServerEntry] = []
    @Published var loading = false
    /// Registro de arranques/caídas de la sesión (los últimos 20).
    @Published var events: [ServerEvent] = []
    /// Comando completo y antigüedad, cargados al desplegar una fila.
    @Published var details: [Int: ServerDetail] = [:]
    /// Pausa el refresco automático (los botones siguen funcionando).
    @Published var paused = false

    private var timer: Timer?
    /// Cachés de la sonda HTTP (solo se tocan en la cola de utilidad,
    /// donde se ejecuta `refresh`; el acceso está serializado por
    /// `loading`).
    private var titleCache: [Int: String] = [:]
    private var servedCache: [Int: Bool] = [:]
    /// Código HTTP y latencia por puerto: sin esto, el refresco de los
    /// 5 s volvía a publicar la lista SIN el chip de latencia (el
    /// escaneo nuevo no lo trae y solo se sondea una vez).
    private var httpCache: [Int: (code: Int, ms: Double)] = [:]
    /// Último avistamiento de cada puerto: si un servicio se cae, su
    /// fila sigue aquí «Cerrado» durante `closedGrace` segundos en vez
    /// de desaparecer sin que el usuario se entere.
    private var lastSeen: [Int: (at: Date, entry: ServerEntry)] = [:]
    private let closedGrace: TimeInterval = 60
    /// Puertos vivos en el refresco anterior (para el registro).
    private var previousLive: Set<Int>? = nil

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, !self.paused else { return }
            self.refresh()
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// Escanea y comprueba cada puerto. Dos pasadas: la PRIMERA
    /// publica ya con estado (abierto/cerrado) para no dejar la pestaña
    /// vacía, y la SEGUNDA añade el título web de los que falten (una
    /// sonda HTTP por puerto, cacheada; `retryHTTP` la repite).
    func refresh(retryHTTP: Bool = false) {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            if retryHTTP {
                self.titleCache.removeAll()
                self.servedCache.removeAll()
                self.httpCache.removeAll()
            }
            var entries = Self.scan()
            for i in entries.indices {
                let e = entries[i]
                entries[i].status = Self.probeTCP(host: e.host, port: e.port) ? .open : .closed
                if let served = self.servedCache[e.port] {
                    entries[i].served = served
                    entries[i].title = self.titleCache[e.port] ?? (e.isWeb ? nil : e.proc)
                } else if !e.isWeb {
                    entries[i].title = e.proc
                }
            }
            let now = Date()
            let live = Set(entries.map(\.port))
            // Registro: lo que aparece y lo que se cae.
            if let prev = self.previousLive {
                for p in live.subtracting(prev) {
                    if let e = entries.first(where: { $0.port == p }) {
                        self.pushEvent(ServerEvent(date: now, port: p, name: e.displayTitle, up: true))
                    }
                }
                for p in prev.subtracting(live) {
                    let name = self.lastSeen[p]?.entry.displayTitle ?? ":\(p)"
                    self.pushEvent(ServerEvent(date: now, port: p, name: name, up: false))
                }
            }
            self.previousLive = live
            // Los que desaparecen del escaneo no se esfuman: quedan
            // «Cerrado» un rato para que se vea qué servicio se cayó.
            for e in entries { self.lastSeen[e.port] = (now, e) }
            for (port, info) in self.lastSeen where !live.contains(port) {
                guard now.timeIntervalSince(info.at) < self.closedGrace else {
                    self.lastSeen.removeValue(forKey: port)
                    continue
                }
                var ghost = info.entry
                ghost.status = .closed
                entries.append(ghost)
            }
            entries.sort { $0.port < $1.port }
            // Conexiones establecidas por puerto (una sola barrida) y
            // latencias ya conocidas (se sondean una sola vez).
            let conns = Self.connectionCounts()
            for i in entries.indices {
                entries[i].conns = conns[entries[i].port] ?? 0
                if let h = self.httpCache[entries[i].port] {
                    entries[i].httpCode = h.code
                    entries[i].httpMs = h.ms
                }
            }
            let first = entries
            // Pinta ya: con el estado real y sin esperar a HTTP. Si nada
            // visible cambió (el caso común cada 5 s), no se republica:
            // republicar re-renderiza la pestaña en mitad del scroll.
            DispatchQueue.main.async {
                if self.items != first { self.items = first }
            }

            var anyNew = false
            for i in entries.indices
            where entries[i].status != .closed && self.servedCache[entries[i].port] == nil {
                let r = Self.probeHTTP(url: entries[i].webURL)
                self.servedCache[entries[i].port] = r.ok
                if let title = r.title { self.titleCache[entries[i].port] = title }
                if r.ok { self.httpCache[entries[i].port] = (r.code, r.ms) }
                entries[i].served = r.ok
                entries[i].httpCode = r.ok ? r.code : nil
                entries[i].httpMs = r.ok ? r.ms : nil
                entries[i].title = r.title ?? (entries[i].isWeb ? nil : entries[i].proc)
                anyNew = true
            }
            let second = entries
            DispatchQueue.main.async {
                if anyNew {
                    // Solo se toca una fila si CAMBIA LO QUE SE VE:
                    // re-renderizar por un campo interno (p. ej. `served`
                    // pasando de nil a true con el mismo badge) duplicaba
                    // la etiqueta de estado en algunas filas.
                    for e in second {
                        guard let idx = self.items.firstIndex(where: { $0.port == e.port }) else { continue }
                        let a = self.items[idx]
                        let changed = a.title != e.title
                            || a.status != e.status
                            || (a.served ?? a.isWeb) != (e.served ?? e.isWeb)
                            || a.conns != e.conns
                            || a.httpCode != e.httpCode
                            || a.httpMs != e.httpMs
                        if changed { self.items[idx] = e }
                    }
                }
                self.loading = false
                let web = second.filter { $0.served == true }.count
                fputs("NOTCH-SRV n=\(second.count) abiertos=\(second.filter { $0.status == .open }.count) web=\(web) caidos=\(second.filter { $0.status == .closed }.count)\n", stderr)
            }
        }
    }

    /// Añade al registro (tope de20, solo desde la cola utilidad).
    private func pushEvent(_ e: ServerEvent) {
        DispatchQueue.main.async {
            self.events.append(e)
            if self.events.count > 20 { self.events.removeFirst(self.events.count - 20) }
        }
    }

    /// Comando completo + antigüedad de un puerto (al desplegarlo).
    func loadDetail(_ entry: ServerEntry) {
        guard details[entry.port] == nil else { return }
        let pid = entry.pid
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var d = ServerDetail()
            if let out = MacPanelReader.run("/bin/ps", ["-p", "\(pid)", "-o", "command="]) {
                d.command = out.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let out = MacPanelReader.run("/bin/ps", ["-p", "\(pid)", "-o", "etime="]) {
                d.uptime = Self.uptimeLabel(out.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            // Carpeta de trabajo: dice a qué proyecto pertenece el
            // puerto cuando hay varios checkouts con el mismo servidor.
            if let out = MacPanelReader.run("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-F", "n"]) {
                let lines = out.split(separator: "\n")
                if let n = lines.first(where: { $0.hasPrefix("n") }) {
                    d.cwd = String(n.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                // Solo si la fila sigue ahí (no se ha cerrado entre tanto).
                if self.items.contains(where: { $0.pid == pid }) {
                    self.details[entry.port] = d
                }
            }
        }
    }

    /// `ps -o etime` devuelve «12:34», «01:23:45» o «27-19:53:44»
    /// (días con guion): se lee «27 d · 19:53:44».
    static func uptimeLabel(_ raw: String) -> String {
        guard let dash = raw.firstIndex(of: "-") else { return raw }
        let days = String(raw[..<dash])
        let rest = String(raw[raw.index(after: dash)...])
        return "\(days) d · \(rest)"
    }

    /// Ruta con `~` en casa: la carpeta del proyecto se lee sin el
    /// prefijo de `/Users/…`.
    static func shortHome(_ raw: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if raw.hasPrefix(home) { return "~" + raw.dropFirst(home.count) }
        return raw
    }

    /// Cierra el proceso que escucha en el puerto (SIGTERM).
    func stop(_ entry: ServerEntry) {
        guard entry.closable else { return }
        fputs("NOTCH-SRV cerrar port=\(entry.port) pid=\(entry.pid) proc=\(entry.proc)\n", stderr)
        MacPanelReader.stopPid(entry.pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
    }

    func open(_ entry: ServerEntry) {
        guard let url = URL(string: entry.webURL) else { return }
        fputs("NOTCH-SRV abrir \(entry.webURL)\n", stderr)
        NSWorkspace.shared.open(url)
    }

    func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - Scan

    static func scan() -> [ServerEntry] {
        guard let lsof = MacPanelReader.run("/usr/sbin/lsof", ["-iTCP", "-sTCP:LISTEN", "-P", "-n"]) else { return [] }
        var seen = Set<Int>()
        var out: [ServerEntry] = []
        for line in lsof.split(separator: "\n").dropFirst() {
            let p = line.split(separator: " ", omittingEmptySubsequences: true)
            guard p.count >= 9, let pid = Int32(p[1]) else { continue }
            let name = String(p[0])
            // El campo NAME puede traer «TCP *:8080 (LISTEN)»: se busca
            // el primero con dos puntos en vez de fijar un índice.
            guard let addr = p.dropFirst(8).first(where: { $0.contains(":") }) else { continue }
            var host = String(addr.split(separator: ":").dropLast().joined(separator: ":"))
            var portStr = String(addr.split(separator: ":").last ?? "")
            if host.hasPrefix("[") { host = String(host.dropFirst(1)) }          // [::1] → ::1
            if host.hasSuffix("]") { host = String(host.dropLast(1)) }
            if portStr.hasSuffix("]") { portStr = String(portStr.dropLast(1)) }  // [::1]:80 → 80]
            if host.isEmpty { host = "*" }
            guard let port = Int(portStr), !seen.contains(port) else { continue }
            seen.insert(port)
            let user = p.count > 2 ? String(p[2]) : ""
            let isWeb = isLikelyWeb(port: port, proc: name)
            out.append(ServerEntry(
                port: port, host: host, pid: pid, proc: MacPanelReader.shortProc(name),
                cmd: name, user: user, isWeb: isWeb, title: nil
            ))
        }
        // Rutas de los binarios en UNA sola llamada a `ps`: con ellas
        // se decide qué filas pueden cerrarse (ver `closable`).
        let pidList = out.map { "\($0.pid)" }.joined(separator: ",")
        var paths: [Int32: String] = [:]
        var fulls: [Int32: String] = [:]
        if !pidList.isEmpty,
           let ps = MacPanelReader.run("/bin/ps", ["-p", pidList, "-o", "pid=,comm="]) {
            for line in ps.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard parts.count == 2,
                      let pid = Int32(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
                paths[pid] = String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        // Comando completo en OTRA sola llamada: con él se deduce QUÉ
        // sirve cada puerto (en node/python el nombre es solo «node»).
        if !pidList.isEmpty,
           let ps = MacPanelReader.run("/bin/ps", ["-p", pidList, "-o", "pid=,command="]) {
            for line in ps.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard parts.count == 2,
                      let pid = Int32(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
                let full = String(parts[1]).trimmingCharacters(in: .whitespaces)
                fulls[pid] = String(full.prefix(300))
            }
        }
        for i in out.indices {
            out[i].path = paths[out[i].pid] ?? ""
            out[i].cmdFull = fulls[out[i].pid] ?? ""
        }
        return out.sorted { $0.port < $1.port }
    }

    /// Conexiones ESTABLISHED por puerto local (una barrida de lsof).
    static func connectionCounts() -> [Int: Int] {
        guard let lsof = MacPanelReader.run("/usr/sbin/lsof", ["-iTCP", "-P", "-n", "-s", "TCP:ESTABLISHED"]) else { return [:] }
        var counts: [Int: Int] = [:]
        for line in lsof.split(separator: "\n").dropFirst() {
            let p = line.split(separator: " ", omittingEmptySubsequences: true)
            guard p.count >= 9 else { continue }
            // El nombre local va DESPUÉS de la IP remota: se recorren
            // los campos con dos puntos y se queda el LOCAL (el primero).
            let addrs = p.dropFirst(8).filter { $0.contains(":") && !$0.hasPrefix("->") }
            guard let local = addrs.first else { continue }
            // «127.0.0.1:3000» → puerto local; «*:8080» también vale.
            let portStr = String(local.split(separator: ":").last ?? "")
            if let port = Int(portStr) { counts[port, default: 0] += 1 }
        }
        return counts
    }

    /// ¿Acepta conexiones en ese puerto? Conexión TCP no bloqueante con
    /// `poll` (350 ms). `*` se sondea en 127.0.0.1; la IP concreta del
    /// socket se sondea a ella.
    static func probeTCP(host: String, port: Int, timeoutMs: Int32 = 350) -> Bool {
        let target = (host == "*" || host.isEmpty) ? "127.0.0.1" : host
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(target, "\(port)", &hints, &res) == 0, let info = res else { return false }
        defer { freeaddrinfo(info) }
        let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let fl = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK)
        if connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, timeoutMs) > 0 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }

    static func isLikelyWeb(port: Int, proc: String) -> Bool {
        let webPorts: Set<Int> = [80, 443, 3000, 3001, 4200, 5173, 5174, 8000, 8080, 8081, 8888, 4321, 5000, 7000, 9000]
        if webPorts.contains(port) { return true }
        let l = proc.lowercased()
        let hints = ["node", "python", "ruby", "php", "go", "java", "nginx", "http", "apache", "caddy", "vite", "next", "nuxt", "bun", "deno"]
        return hints.contains { l.contains($0) }
    }

    // MARK: - Web titles

    /// ¿Este puerto sirve una página? Se usa `curl` y no URLSession
    /// porque CFNetwork acepta HTTP/0.9: el handshake de MariaDB en el
    /// 3306 se colaba como «HTTP 200» y lo etiquetaba como web (curl
    /// lo rechaza). Devuelve (título, esWeb, código, ms).
    static func probeHTTP(url: String) -> (title: String?, ok: Bool, code: Int, ms: Double) {
        guard let out = MacPanelReader.run("/usr/bin/curl", [
            "-sS", "-k", "-m", "1", "-L", "--max-filesize", "1048576",
            "-w", "\\n%{http_code}\\n%{time_total}", url,
        ]) else { return (nil, false, 0, 0) }
        // Las dos últimas líneas son código HTTP y tiempo en segundos.
        let parts = out.split(separator: "\n", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              let secs = Double(parts[parts.count - 1].trimmingCharacters(in: .whitespaces)),
              let code = Int(parts[parts.count - 2].trimmingCharacters(in: .whitespaces)),
              (200..<600).contains(code) else { return (nil, false, 0, 0) }
        let body = parts.dropLast(2).joined(separator: "\n")
        return (extractTitle(body), true, code, secs * 1000)
    }

    static func extractTitle(_ html: String) -> String? {
        guard let r1 = html.range(of: "<title[^>]*>", options: .regularExpression),
              let r2 = html.range(of: "</title>", options: .caseInsensitive, range: r1.upperBound..<html.endIndex)
        else { return nil }
        let t = String(html[r1.upperBound..<r2.lowerBound])
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(80))
    }
}

// MARK: - Vista

struct ServersView: View {
    @StateObject private var store = ServersStore()
    @ObservedObject private var settings = NotchSettings.shared
    @AppStorage("srvQuery") private var query = ""
    @AppStorage("srvSort") private var sortRaw = ServerSort.port.rawValue
    @AppStorage("srvUserOnly") private var userOnly = false
    @State private var expanded: Int? = nil
    @State private var hovered: Int? = nil

    private var sort: ServerSort { ServerSort(rawValue: sortRaw) ?? .port }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summaryCard
            listCard
        }
        .padding(8)
        .onAppear { store.start() }
        .onDisappear { store.stop() }
    }

    // MARK: Resumen (cabecera + controles + registro)

    private var summaryCard: some View {
        NotchCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(settings.accent)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(settings.accent.opacity(0.16))
                        )
                    Text(tr("srv.title").uppercased())
                        .font(.notchMono(10))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .kerning(1.2)
                    Spacer()
                    if store.loading { ProgressView().controlSize(.mini).tint(settings.accent) }
                    // Pausa: detiene el refresco automático (5 s).
                    Button {
                        store.paused.toggle()
                        if !store.paused { store.refresh() }
                    } label: {
                        Image(systemName: store.paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(store.paused ? Color(hex: "D9A514") : Color.white.opacity(0.6))
                            .frame(width: 22, height: 18)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.white.opacity(0.07))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(store.paused ? tr("srv.resume") : tr("srv.pause"))
                    Button {
                        store.refresh(retryHTTP: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.6))
                            .frame(width: 22, height: 18)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.white.opacity(0.07))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(tr("srv.refresh"))
                }

                HStack(spacing: 6) {
                    statChip(icon: "circle.fill", text: tr("srv.nOpen", openCount), color: Color(hex: "2FBF71"))
                    statChip(icon: "globe", text: tr("srv.nWeb", webCount), color: settings.accent)
                    if downCount > 0 {
                        statChip(icon: "xmark.circle.fill", text: tr("srv.nDown", downCount), color: Color(hex: "E0574B"))
                    }
                    Spacer(minLength: 4)
                    searchField
                    sortMenu
                    userOnlyButton
                }

                if !store.events.isEmpty {
                    Text(eventLine)
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.38))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var openCount: Int { store.items.filter { $0.status == .open }.count }
    private var webCount: Int { store.items.filter { $0.served == true }.count }
    private var downCount: Int { store.items.filter { $0.status == .closed }.count }

    /// Últimos tres cambios con hora («14:32 :8899 arrancado · …»).
    private var eventLine: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "HH:mm"
        return store.events.suffix(3).map { e in
            let verb = e.up ? tr("srv.evtUp") : tr("srv.evtDown")
            return "\(f.string(from: e.date)) :\(e.port) \(verb)"
        }.joined(separator: "  ·  ")
    }

    private func statChip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 6, weight: .bold))
                .foregroundStyle(color)
            Text(text)
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.7))
                .monospacedDigit()
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
        .overlay(Capsule().stroke(color.opacity(0.28), lineWidth: 1))
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9))
                .foregroundStyle(Color.white.opacity(0.4))
            TextField("", text: $query, prompt: Text(tr("srv.search")).foregroundColor(Color.white.opacity(0.35)))
                .textFieldStyle(.plain)
                .font(.notchMono(10))
                .foregroundStyle(.white)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.white.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
        )
        .frame(maxWidth: 190)
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ServerSort.allCases) { s in
                Button {
                    sortRaw = s.rawValue
                } label: {
                    if sort == s { Label(tr(s.titleKey), systemImage: "checkmark") }
                    else { Text(tr(s.titleKey)) }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.6))
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(tr("srv.sort"))
    }

    private var userOnlyButton: some View {
        Button { userOnly.toggle() } label: {
            Image(systemName: "person.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(userOnly ? settings.accent : Color.white.opacity(0.55))
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(userOnly ? settings.accent.opacity(0.20) : Color.white.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(userOnly ? settings.accent.opacity(0.5) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(tr("srv.userOnly"))
    }

    // MARK: Lista

    /// Filtrado + ordenación (la búsqueda mira puerto, proceso, título,
    /// usuario, ruta y dirección).
    private var visible: [ServerEntry] {
        var list = store.items
        if userOnly { list = list.filter(\.closable) }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter { e in
                "\(e.port)".contains(q)
                    || e.proc.lowercased().contains(q)
                    || e.displayTitle.lowercased().contains(q)
                    || e.user.lowercased().contains(q)
                    || e.path.lowercased().contains(q)
                    || e.host.lowercased().contains(q)
                    || (e.serviceGuess?.lowercased().contains(q) ?? false)
            }
        }
        switch sort {
        case .port: list.sort { $0.port < $1.port }
        case .proc:
            list.sort {
                let c = $0.proc.localizedCaseInsensitiveCompare($1.proc)
                if c != .orderedSame { return c == .orderedAscending }
                return $0.port < $1.port
            }
        case .status: list.sort { rank($0) < rank($1) || (rank($0) == rank($1) && $0.port < $1.port) }
        case .conns: list.sort { $0.conns > $1.conns || ($0.conns == $1.conns && $0.port < $1.port) }
        }
        return list
    }

    private func rank(_ e: ServerEntry) -> Int {
        switch e.status {
        case .open: return 0
        case .unknown: return 1
        case .closed: return 2
        }
    }

    private var listCard: some View {
        NotchCard(padding: 8) {
            if store.items.isEmpty {
                emptyState(icon: "network.slash", text: tr("srv.empty"))
            } else if visible.isEmpty {
                emptyState(icon: "magnifyingglass", text: tr("srv.noResults"))
            } else {
                VStack(spacing: 6) {
                    ForEach(visible) { entry in
                        serverRow(entry)
                    }
                }
            }
        }
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Color.white.opacity(0.25))
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }

    // MARK: Fila

    private func isWeb(_ e: ServerEntry) -> Bool { e.served ?? e.isWeb }

    private func serverRow(_ entry: ServerEntry) -> some View {
        let web = isWeb(entry)
        let isOpen = entry.status == .open
        let isDown = entry.status == .closed
        let isExpanded = expanded == entry.port
        return VStack(alignment: .leading, spacing: 0) {
            // Zona pulsable: despliega el detalle (los botones de la
            // derecha son Botones aparte y se comen su propio clic).
            HStack(spacing: 10) {
                // Raíl de estado (3 pt): se ve de un vistazo.
                RoundedRectangle(cornerRadius: 2)
                    .fill(entry.statusColor)
                    .frame(width: 3, height: 34)
                    .opacity(isDown ? 0.9 : 0.75)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        statusLabel(entry.status)
                        Text(entry.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .frame(maxWidth: 230, alignment: .leading)
                        Text(web ? tr("srv.web") : tr("srv.service"))
                            .font(.notchMono(8))
                            .foregroundStyle(web ? settings.accent : Color.white.opacity(0.45))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(web ? settings.accent.opacity(0.15) : Color.white.opacity(0.07)))
                        if entry.conns > 0 {
                            Text(tr("srv.conns", entry.conns))
                                .font(.notchMono(8))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                                .help(tr("srv.connsHelp"))
                        }
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: ":\(entry.port)")
                            .font(.notchMono(10))
                            .foregroundStyle(settings.accent)
                        Text(entry.proc)
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.5))
                            .lineLimit(1)
                        if !entry.user.isEmpty {
                            Text(entry.user)
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.35))
                                .lineLimit(1)
                        }
                        Text(verbatim: "PID \(entry.pid)")
                            .font(.notchMono(8))
                            .foregroundStyle(Color.white.opacity(0.28))
                            .lineLimit(1)
                        // Expuesto a la red: avisa (lo local es el
                        // defecto y no gasta tinta).
                        if !entry.isLocalOnly {
                            Text(tr("srv.expLan"))
                                .font(.notchMono(8))
                                .foregroundStyle(Color(hex: "E0574B"))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color(hex: "E0574B").opacity(0.14)))
                                .help(entry.host)
                        }
                        // Qué lo sirve (Next, Vite, Postgres…): cuando el
                        // título HTTP aún no existe es lo único que dice
                        // de qué va el puerto.
                        if let g = entry.serviceGuess {
                            Text(g)
                                .font(.notchMono(8))
                                .foregroundStyle(Color.white.opacity(0.6))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                // Latencia HTTP (solo si respondió): «200 · 14 ms».
                if let code = entry.httpCode, let ms = entry.httpMs {
                    Text(verbatim: "\(code) · \(Int(ms.rounded())) ms")
                        .font(.notchMono(8))
                        .foregroundStyle(entry.httpColor)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().fill(entry.httpColor.opacity(0.12)))
                        .overlay(Capsule().stroke(entry.httpColor.opacity(0.3), lineWidth: 1))
                        .help(tr("srv.latencyHelp"))
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(isExpanded ? 0.7 : 0.35))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))

                // Con el servicio caído no hay nada que abrir ni cerrar.
                if !isDown {
                    if web {
                        Button(tr("srv.open")) { store.open(entry) }
                            .buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "2F9E6E")))
                    }
                    if entry.closable {
                        Button(tr("srv.close")) { confirmClose(entry) }
                            .buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "E0574B")))
                    } else {
                        // Servicio de sistema: no se puede cerrar desde aquí.
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Color.white.opacity(0.25))
                            .help(tr("srv.onlyUser"))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.18)) {
                    if expanded == entry.port { expanded = nil } else { expanded = entry.port }
                }
                if expanded == entry.port { store.loadDetail(entry) }
            }

            if isExpanded {
                detailView(entry)
                    .padding(.top, 8)
                    // Carga el comando/antigüedad al desplegar (también
                    // si la fila se expande por otro camino, no solo
                    // desde el gesto de la fila).
                    .onAppear { store.loadDetail(entry) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(rowBackground(entry))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isDown
                        ? Color(hex: "E0574B").opacity(0.40)
                        : (hovered == entry.port
                            ? settings.accent.opacity(0.35)
                            : Color.white.opacity(0.07)),
                    lineWidth: 1
                )
        )
        .opacity(isDown ? 0.7 : 1)
        .onHover { h in hovered = h ? entry.port : nil }
    }

    /// Fondo de fila: degradado como NotchCard (se lee bien sobre el
    /// vidrio Liquid Glass en vez del relleno plano de antes).
    private func rowBackground(_ e: ServerEntry) -> some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(
            LinearGradient(
                colors: e.status == .closed
                    ? [Color(hex: "E0574B").opacity(0.10), Color(hex: "E0574B").opacity(0.03)]
                    : [Color.white.opacity(0.055), Color.white.opacity(0.022)],
                startPoint: .top, endPoint: .bottom
            )
        )
    }

    /// Detalle desplegado: datos completos + copiar + acciones.
    private func detailView(_ entry: ServerEntry) -> some View {
        let d = store.details[entry.port]
        return VStack(alignment: .leading, spacing: 7) {
            Divider().background(Color.white.opacity(0.08))

            detailRow(label: tr("srv.addr"), value: "\(entry.host):\(entry.port)")
            detailRow(label: tr("srv.access"),
                      value: entry.isLocalOnly ? tr("srv.expLocal") : tr("srv.expLan"))
            if let u = d?.uptime, !u.isEmpty {
                detailRow(label: tr("srv.uptime"), value: u)
            }
            // Carpeta del proceso: a qué proyecto pertenece el puerto.
            if let c = d?.cwd, !c.isEmpty {
                detailRow(label: tr("srv.cwd"), value: ServersStore.shortHome(c))
            }
            if !entry.path.isEmpty {
                detailRow(label: tr("srv.path"), value: entry.path)
            }
            if let c = d?.command, !c.isEmpty {
                detailRow(label: tr("srv.cmd"), value: c)
            } else {
                detailRow(label: tr("srv.cmd"), value: tr("srv.loading"))
            }
            if let code = entry.httpCode, let ms = entry.httpMs {
                detailRow(label: tr("srv.http"), value: "\(code) · \(Int(ms.rounded())) ms  ·  \(entry.webURL)")
            }

            HStack(spacing: 6) {
                copyButton(tr("srv.copyUrl"), entry.webURL)
                copyButton(tr("srv.copyPort"), "\(entry.port)")
                if let c = d?.command, !c.isEmpty {
                    copyButton(tr("srv.copyCmd"), c)
                }
                if let c = d?.cwd, !c.isEmpty {
                    copyButton(tr("srv.copyCwd"), c)
                }
                Spacer()
                // Abrir/Cerrar ya están en la línea de arriba: aquí solo
                // se copia (evita dos pares de botones para lo mismo).
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label.uppercased())
                .font(.notchMono(8))
                .foregroundStyle(Color.white.opacity(0.38))
                .frame(width: 66, alignment: .leading)
            Text(value)
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.8))
                .lineLimit(2)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func copyButton(_ label: String, _ value: String) -> some View {
        Button(label) { store.copy(value) }
            .buttonStyle(NotchGhostButton(size: .mini, tint: settings.accent))
    }

    /// Punto + etiqueta de estado: Abierto (verde), Cerrado (rojo) o
    /// Comprobando (gris) mientras corre el sondeo. Va en UN solo Text
    /// (viñeta + palabra): con un `Circle` aparte, las dos primeras
    /// filas se llegaban a pintar duplicadas, con el punto pisando la
    /// primera letra.
    private func statusLabel(_ s: ServerEntry.Status) -> some View {
        let (color, key): (Color, String) = {
            switch s {
            case .open: return (Color(hex: "2FBF71"), "srv.stateOpen")
            case .closed: return (Color(hex: "E0574B"), "srv.stateClosed")
            case .unknown: return (Color(hex: "8A8A8E"), "srv.stateChecking")
            }
        }()
        return Text("● " + tr(key))
            .font(.notchMono(8))
            .foregroundStyle(color)
            .fixedSize()
            // Capa propia: en algunas filas el texto se llegaba a pintar
            // dos veces con un desfase de 1-2 pt (el punto salía solo
            // y la palabra duplicada). Al rasterizar en una capa no hay
            // doble dibujo posible.
            .drawingGroup()
            .help(tr(key))
    }

    /// Cerrar un servicio mata su proceso: mismo aviso que «Terminar»
    /// en la pestaña Mac (el panel se retira para que se vea el diálogo).
    private func confirmClose(_ entry: ServerEntry) {
        notchHidePanelForDialog()
        let a = NSAlert()
        a.messageText = tr("srv.closeTitle", entry.displayTitle)
        a.informativeText = tr("srv.closeBody", Int(entry.port), Int(entry.pid))
        a.addButton(withTitle: tr("srv.close"))
        a.addButton(withTitle: tr("mac.cancel"))
        if a.runModal() == .alertFirstButtonReturn {
            store.stop(entry)
        }
    }
}

/// Orden de la lista (se guarda en Ajustes → preferencias locales).
enum ServerSort: String, CaseIterable, Identifiable {
    case port, proc, status, conns
    var id: String { rawValue }
    var titleKey: String {
        switch self {
        case .port: return "srv.sortPort"
        case .proc: return "srv.sortProc"
        case .status: return "srv.sortStatus"
        case .conns: return "srv.sortConns"
        }
    }
}
#endif
