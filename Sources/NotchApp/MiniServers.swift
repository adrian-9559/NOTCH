#if os(macOS)
import AppKit
import SwiftUI

struct ServerEntry: Identifiable {
    var id: Int { port }
    var port: Int
    var pid: Int32
    var proc: String
    var cmd: String
    var user: String
    var isWeb: Bool
    var title: String?
    var listening: Bool = true

    var displayTitle: String {
        if let t = title, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return t }
        return proc
    }
}

final class ServersStore: ObservableObject {
    @Published var items: [ServerEntry] = []
    @Published var loading = false
    private var timer: Timer?
    private var titleCache: [Int: String] = [:]

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let entries = Self.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                // conserva títulos ya resueltos
                var merged = entries
                for i in merged.indices {
                    if let t = self.titleCache[merged[i].port] { merged[i].title = t }
                    else if merged[i].title == nil { merged[i].title = merged[i].isWeb ? nil : merged[i].proc }
                }
                self.items = merged
                self.resolveTitles()
            }
        }
    }

    /// Cierra el proceso que escucha en el puerto.
    func stop(_ entry: ServerEntry) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/kill")
        p.arguments = ["-TERM", "\(entry.pid)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
    }

    func open(_ entry: ServerEntry) {
        guard let url = URL(string: "http://localhost:\(entry.port)") else { return }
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
            guard let addr = p.dropFirst(8).first(where: { $0.contains(":") }),
                  let portStr = addr.split(separator: ":").last,
                  let port = Int(portStr), !seen.contains(port) else { continue }
            seen.insert(port)
            let user = p.count > 2 ? String(p[2]) : ""
            let cmd = name
            let isWeb = isLikelyWeb(port: port, proc: name)
            out.append(ServerEntry(port: port, pid: pid, proc: MacPanelReader.shortProc(name), cmd: cmd, user: user, isWeb: isWeb, title: nil, listening: true))
        }
        return out.sorted { $0.port < $1.port }
    }

    static func isLikelyWeb(port: Int, proc: String) -> Bool {
        let webPorts: Set<Int> = [80, 443, 3000, 3001, 4200, 5173, 5174, 8000, 8080, 8081, 8888, 4321, 5000, 7000, 9000]
        if webPorts.contains(port) { return true }
        let l = proc.lowercased()
        let hints = ["node", "python", "ruby", "php", "go", "java", "nginx", "http", "apache", "caddy", "vite", "next", "nuxt", "bun", "deno"]
        return hints.contains { l.contains($0) }
    }

    // MARK: - Web titles

    private func resolveTitles() {
        let candidates = items.filter { $0.isWeb && titleCache[$0.port] == nil }
        for entry in candidates {
            fetchTitle(port: entry.port) { [weak self] title in
                guard let self, let title, !title.isEmpty else { return }
                DispatchQueue.main.async {
                    self.titleCache[entry.port] = title
                    if let idx = self.items.firstIndex(where: { $0.port == entry.port }) {
                        self.items[idx].title = title
                    }
                }
            }
        }
    }

    private func fetchTitle(port: Int, done: @escaping (String?) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/") else { done(nil); return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 0.8)
        req.httpMethod = "GET"
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let data,
                  let http = resp as? HTTPURLResponse,
                  (200..<500).contains(http.statusCode),
                  let html = String(data: data.prefix(32768), encoding: .utf8) ?? String(data: data.prefix(32768), encoding: .isoLatin1)
            else { done(nil); return }
            done(Self.extractTitle(html))
        }.resume()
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
                Button {
                    store.refresh()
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

    private func serverRow(_ entry: ServerEntry) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color(hex: "2FBF71"))
                .frame(width: 7, height: 7)
                .help(tr("srv.listening"))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.displayTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(entry.isWeb ? tr("srv.web") : tr("srv.service"))
                        .font(.notchMono(8))
                        .foregroundStyle(entry.isWeb ? settings.accent : Color.white.opacity(0.45))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(entry.isWeb ? settings.accent.opacity(0.15) : Color.white.opacity(0.07)))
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
                }
            }

            Spacer(minLength: 4)

            if entry.isWeb {
                Button(tr("srv.open")) { store.open(entry) }
                    .buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "2F9E6E")))
            }
            Button(tr("srv.close")) { store.stop(entry) }
                .buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "E0574B")))
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
        )
    }
}
#endif
