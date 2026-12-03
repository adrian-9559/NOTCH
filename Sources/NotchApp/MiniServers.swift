#if os(macOS)
import AppKit
import Darwin
import SwiftUI

/// Un puerto TCP en escucha (o que acaba de dejar de estarlo).
struct ServerEntry: Identifiable, Equatable {
    /// Estado real del puerto, comprobado con una conexión TCP.
    enum Status { case unknown, open, closed }

    var id: Int { port }
    var port: Int
    /// Dirección enlazada según lsof (`*`, `127.0.0.1`, IP LAN…):
    /// el sondeo va A ESA dirección, no siempre a localhost.
    var host: String
    var pid: Int32
    var proc: String
    var cmd: String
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
}

final class ServersStore: ObservableObject {
    @Published var items: [ServerEntry] = []
    @Published var loading = false
    private var timer: Timer?
    /// Cachés de la sonda HTTP (solo se tocan en la cola de utilidad,
    /// donde se ejecuta `refresh`; el acceso está serializado por
    /// `loading`).
    private var titleCache: [Int: String] = [:]
    private var servedCache: [Int: Bool] = [:]
    /// Último avistamiento de cada puerto: si un servicio se cae, su
    /// fila sigue aquí «Cerrado» durante `closedGrace` segundos en vez
    /// de desaparecer sin que el usuario se entere.
    private var lastSeen: [Int: (at: Date, entry: ServerEntry)] = [:]
    private let closedGrace: TimeInterval = 60

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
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
            // Los que desaparecen del escaneo no se esfuman: quedan
            // «Cerrado» un rato para que se vea qué servicio se cayó.
            let now = Date()
            let live = Set(entries.map(\.port))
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
            let first = entries
            // Pinta ya: con el estado real y sin esperar a HTTP.
            DispatchQueue.main.async { self.items = first }

            var anyNew = false
            for i in entries.indices
            where entries[i].status != .closed && self.servedCache[entries[i].port] == nil {
                let (title, ok) = Self.probeHTTP(url: entries[i].webURL)
                self.servedCache[entries[i].port] = ok
                if let title { self.titleCache[entries[i].port] = title }
                entries[i].served = ok
                entries[i].title = title ?? (entries[i].isWeb ? nil : entries[i].proc)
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
                        if changed { self.items[idx] = e }
                    }
                }
                self.loading = false
                let web = second.filter { $0.served == true }.count
                fputs("NOTCH-SRV n=\(second.count) abiertos=\(second.filter { $0.status == .open }.count) web=\(web)\n", stderr)
            }
        }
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
        if !pidList.isEmpty,
           let ps = MacPanelReader.run("/bin/ps", ["-p", pidList, "-o", "pid=,comm="]) {
            for line in ps.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard parts.count == 2,
                      let pid = Int32(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
                paths[pid] = String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        for i in out.indices { out[i].path = paths[out[i].pid] ?? "" }
        return out.sorted { $0.port < $1.port }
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
    /// lo rechaza). Devuelve (título, esWeb).
    static func probeHTTP(url: String) -> (String?, Bool) {
        guard let out = MacPanelReader.run("/usr/bin/curl", [
            "-sS", "-k", "-m", "1", "-L", "--max-filesize", "1048576",
            "-w", "\\n%{http_code}", url,
        ]) else { return (nil, false) }
        // La última línea es el código HTTP (000 = sin respuesta).
        let parts = out.split(separator: "\n", omittingEmptySubsequences: false)
        guard let last = parts.last,
              let code = Int(last.trimmingCharacters(in: .whitespaces)),
              (200..<600).contains(code) else { return (nil, false) }
        let body = parts.dropLast().joined(separator: "\n")
        return (extractTitle(body), true)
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

struct ServersView: View {
    @StateObject private var store = ServersStore()
    @ObservedObject private var settings = NotchSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "server.rack")
                        .foregroundStyle(settings.accent)
                    Text(tr("srv.title"))
                        .font(.notchMono(11))
                        .foregroundStyle(Color.white.opacity(0.85))
                    Text("\(store.items.count)")
                        .font(.notchMono(10))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                Spacer()
                if store.loading {
                    ProgressView().controlSize(.mini).tint(settings.accent)
                }
                Button {
                    store.refresh(retryHTTP: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                .help(tr("srv.refresh"))
            }

            if store.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "network.slash")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.white.opacity(0.25))
                    Text(tr("srv.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.items) { entry in
                        serverRow(entry)
                    }
                }
            }
        }
        .padding(8)
        .onAppear { store.start() }
        .onDisappear { store.stop() }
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

    /// ¿Etiqueta «Web»? Si ya se respondió por HTTP manda la respuesta
    /// real; si no, el puerto/proceso hace de pista.
    private func isWeb(_ e: ServerEntry) -> Bool { e.served ?? e.isWeb }

    private func serverRow(_ entry: ServerEntry) -> some View {
        let web = isWeb(entry)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    statusLabel(entry.status)
                    Text(entry.displayTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(maxWidth: 260, alignment: .leading)
                    Text(web ? tr("srv.web") : tr("srv.service"))
                        .font(.notchMono(8))
                        .foregroundStyle(web ? settings.accent : Color.white.opacity(0.45))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(web ? settings.accent.opacity(0.15) : Color.white.opacity(0.07)))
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
                }
            }

            Spacer(minLength: 4)

            // Con el servicio caído no hay nada que abrir ni cerrar.
            if entry.status != .closed {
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
        .opacity(entry.status == .closed ? 0.62 : 1)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    entry.status == .closed ? Color(hex: "E0574B").opacity(0.35) : Color.white.opacity(0.06),
                    lineWidth: 1
                )
        )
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
#endif
