#if os(macOS)
import AppKit
import CoreImage
import SwiftUI

// MARK: - Quick note: tap, type, Enter. A Lumio, Obsidian o carpeta.

final class QuickNoteStore: ObservableObject {
    @Published var lastSaved = ""
    private var monitor: Any?

    /// Tap de ⌥ derecha para pensar en voz alta. Requiere monitor global;
    /// sin permiso, se usa el campo de la vista.
    func installHotKey(onTap: @escaping () -> Void) {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
            guard NotchSettings.shared.quickNoteHotkeyEnabled else { return }
            // Solo al pulsar (el evento llega con el flag .option activo).
            guard event.modifierFlags.contains(.option), event.keyCode == 61 else { return }
            onTap()
        }
    }

    func save(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(trimmed)\n"
        // 1. Siempre a Lumio.
        append(line, to: lumioFile())
        // 2. Obsidian daily note si hay vault configurado.
        if let vault = UserDefaults.standard.string(forKey: "notchObsidianVault"), !vault.isEmpty {
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            let daily = URL(fileURLWithPath: (vault as NSString).expandingTildeInPath)
                .appendingPathComponent("\(df.string(from: Date())).md")
            append(line, to: daily)
        }
        recentCache = nil // el fichero acaba de cambiar
        lastSaved = tr("note.saved")
    }

    func saveToAppleNotes(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let script = "tell application \"Notes\" to make new note at folder \"Notes\" with properties {body:\(quoted(trimmed))}"
        if HandoffService.osascript(script) {
            lastSaved = tr("note.inNotes")
        } else {
            lastSaved = tr("note.noNotes")
        }
    }

    private func lumioFile() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("NOTCH-notes")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("notes.md")
    }

    private var recentCache: (limit: Int, at: Date, notes: [(date: Date, text: String)])?

    /// Últimas notas guardadas (de Lumio): para verlas sin abrir nada.
    /// Caché corto: el cuerpo de la vista se re-evalúa con cada tecla y
    /// releer el fichero por pulsación iba lag.
    func recentNotes(limit: Int = 5) -> [(date: Date, text: String)] {
        if let c = recentCache, c.limit == limit, Date().timeIntervalSince(c.at) < 1.5 {
            return c.notes
        }
        let notes: [(date: Date, text: String)]
        if let raw = try? String(contentsOf: lumioFile(), encoding: .utf8) {
            notes = Self.parseNotes(raw, limit: limit)
        } else {
            notes = []
        }
        recentCache = (limit, Date(), notes)
        return notes
    }

    /// Parsea líneas "[timestamp] texto" (más nuevas primero). Pura → testeable.
    private static let isoNotes = ISO8601DateFormatter()

    static func parseNotes(_ raw: String, limit: Int = 5) -> [(date: Date, text: String)] {
        let iso = isoNotes
        var out: [(Date, String)] = []
        for line in raw.split(separator: "\n").reversed() {
            guard line.hasPrefix("["), let end = line.firstIndex(of: "]") else { continue }
            let stamp = String(line.dropFirst().prefix(upTo: end))
            guard let d = iso.date(from: stamp) else { continue }
            let text = String(line[line.index(after: end)...]).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            out.append((d, text))
            if out.count >= limit { break }
        }
        return out
    }

    private func append(_ line: String, to url: URL) {
        if FileManager.default.fileExists(atPath: url.path),
           let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

struct QuickNoteView: View {
    @ObservedObject var store: QuickNoteStore
    @ObservedObject private var settings = NotchSettings.shared
    @State private var text = ""
    @State private var vaultPath: String = UserDefaults.standard.string(forKey: "notchObsidianVault") ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(settings.accent.opacity(0.16))
                        .frame(width: 22, height: 22)
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(settings.accent)
                }
                Text(tr("note.hint"))
                    .font(.notchMono(11))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .kerning(0.6)
                Spacer()
                if !store.lastSaved.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                        Text(store.lastSaved)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
            }
            // Entrada estilo barra de comandos.
            NotchTextField(
                placeholder: tr("note.ph"), text: $text,
                icon: "square.and.pencil", hint: "⏎",
                color: settings.accent, onCommit: save
            )
            HStack(spacing: 6) {
                Button(tr("note.save")) { save() }
                    .buttonStyle(NotchPrimaryButton(size: .small, color: settings.accent))
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(tr("note.toNotes")) { store.saveToAppleNotes(text); text = "" }
                    .buttonStyle(NotchGhostButton(size: .small))
                Spacer()
            }
            // Últimas capturas: tarjetas con hora, la más reciente con
            // filo del acento.
            let recent = store.recentNotes()
            if !recent.isEmpty {
                NotchTag(icon: "clock.arrow.circlepath", text: tr("note.recent"))
                VStack(spacing: 4) {
                    ForEach(recent.indices, id: \.self) { i in
                        noteRow(recent[i], first: i == 0)
                    }
                }
            }
            // Destino Obsidian en una fila con icono.
            NotchTextField(
                placeholder: tr("note.vaultPh"), text: $vaultPath,
                icon: "folder.fill", color: settings.accent, font: .caption,
                onCommit: {
                    UserDefaults.standard.set(vaultPath, forKey: "notchObsidianVault")
                }
            )
        }
        .padding(8)
    }

    private func noteRow(_ n: (date: Date, text: String), first: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(first ? settings.accent : Color.white.opacity(0.22))
                .frame(width: 5, height: 5)
                .padding(.top, 5)
            Text(n.text)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(first ? 0.9 : 0.6))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Text(shortWhen(n.date))
                .font(.notchMono(9))
                .foregroundStyle(.secondary)
                .padding(.top, 1)
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(first ? 0.05 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(first ? settings.accent.opacity(0.30) : Color.white.opacity(0.06), lineWidth: 1)
        )
    }

    private func save() {
        store.save(text); text = ""
    }

    private func shortWhen(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return NotchDateFmt.hourMinute.string(from: d) }
        if cal.isDateInYesterday(d) { return tr("act.yesterday") }
        return NotchDateFmt.dayShortStyle.string(from: d)
    }
}

/// Mezcla dos colores en RGB (para el degradado del ecualizador).
func blendColor(_ a: Color, _ b: Color, _ t: Double) -> Color {
    func comps(_ c: Color) -> (Double, Double, Double) {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }
    let (r1, g1, b1) = comps(a), (r2, g2, b2) = comps(b)
    let t = min(1, max(0, t))
    return Color(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t)
}

// MARK: - Música: reproducción estilo Lumio + color que ilumina el notch
// (Music.app / Spotify por AppleScript). Trae carátula, progreso y
// controles, y extrae el color dominante de la carátula para el lavado
// del panel: el notch se ilumina con el color de la canción.

final class MusicStore: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var source = ""
    @Published var playing = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var artwork: NSImage?
    /// Hay reproductor abierto (aunque esté en pausa).
    @Published var playerLive = false
    /// Color dominante de la carátula: ilumina el panel del notch.
    @Published var tint: Color?
    /// Segundo color de la carátula: degradado del ecualizador.
    @Published var tint2: Color?
    /// ¿El tema actual está marcado como favorito? (solo Música;
    /// Spotify no expone guardado por AppleScript).
    @Published var favorited = false
    /// Listas del usuario (caché corta): destino de «añadir».
    @Published var playlists: [String] = []
    /// Confirmación/error transitorio de la última acción.
    @Published var actionMsg = ""

    private var busy = false
    private var artworkToken = 0
    private var timer: Timer?
    /// ¿Se ha visto ya algún tema? (para no anunciar el primero).
    private var seenTrack = false
    private let launched = Date()

    init() {
        // Poll propio cada 0.5 s: el color ilumina el notch aunque la
        // pestaña de música no esté seleccionada, y el aviso de canción
        // nueva sale casi al instante.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer?.tolerance = 0.1
        poll()
    }

    deinit { timer?.invalidate() }

    /// Consulta en background (osascript es bloqueante) y publica en main.
    func poll() {
        guard !busy else { return }
        busy = true
        let want = NotchSettings.shared.musicSource
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let musicApp = Self.isRunning("Music")
            let spotifyApp = Self.isRunning("Spotify")
            var hit: (t: String, a: String, p: Double, d: Double, playing: Bool, app: String)?
            if (want == "auto" || want == "Music"), musicApp, let r = self.query(app: "Music") {
                hit = (r.0, r.1, r.2, r.3, r.4, "Music")
            } else if (want == "auto" || want == "Spotify"), spotifyApp, let r = self.query(app: "Spotify") {
                hit = (r.0, r.1, r.2, r.3, r.4, "Spotify")
            }
            DispatchQueue.main.async {
                self.busy = false
                self.playerLive = musicApp || spotifyApp
                if let hit {
                    self.apply(hit)
                } else {
                    self.playing = false
                    // Sin reproductor en marcha: el notch vuelve a su color.
                    if !musicApp && !spotifyApp, self.tint != nil {
                        withAnimation(.easeInOut(duration: 1.1)) {
                            self.tint = nil
                            self.tint2 = nil
                        }
                    }
                }
            }
        }
    }

    // MARK: - Controles (mismos comandos AppleScript en ambos apps)

    func back() { command("back track") }
    func togglePlay() { command("playpause") }
    func next() { command("next track") }

    private func command(_ cmd: String) {
        let app = source.isEmpty ? "Music" : source
        guard Self.isRunning(app) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.runOut("tell application \"\(app)\" to \(cmd)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.poll() }
        }
    }

    // MARK: - Acciones sobre la canción (Música; Spotify no las expone)

    /// ¿Es Música la fuente actual? Solo ella permite guardar,
    /// favoritos y listas por AppleScript.
    var isMusic: Bool { source == "Music" && !title.isEmpty }

    /// Lee el estado de favorito al cambiar de tema (fondo).
    func refreshFavorited() {
        guard source == "Music", !title.isEmpty else {
            DispatchQueue.main.async { [weak self] in self?.favorited = false }
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let out = self?.runOut("tell application \"Music\" to get favorited of current track")
            let fav = (out?.lowercased() == "true")
            DispatchQueue.main.async { [weak self] in self?.favorited = fav }
        }
    }

    /// Alterna el favorito del tema actual.
    func toggleFavorite() {
        guard isMusic else { return }
        let want = !favorited
        DispatchQueue.main.async { [weak self] in self?.favorited = want }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok = self?.runOut(
                "tell application \"Music\" to set favorited of current track to \(want)"
            ) != nil
            DispatchQueue.main.async { [weak self] in
                if ok {
                    self?.flash(tr("mus.faved"))
                } else {
                    // Si falló (p. ej. radio/emisora), se revierte.
                    self?.favorited = !want
                    self?.flash(tr("mus.favFailed"))
                }
            }
        }
    }

    /// Nombres de las listas del usuario (caché de 60 s). Las
    /// inteligentes se excluyen cuando la app las marca (`smart`);
    /// si el filtro falla, se listan todas y el añadido avisará.
    func fetchPlaylists(force: Bool = false) {
        guard source == "Music" else { return }
        if !force, Date().timeIntervalSince(lastListsAt) < 60 { return }
        lastListsAt = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var out = self?.runOut(
                "tell application \"Music\" to get name of every user playlist whose smart is false"
            )
            if out == nil {
                out = self?.runOut("tell application \"Music\" to get name of every user playlist")
            }
            let names = (out ?? "").split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            DispatchQueue.main.async { [weak self] in self?.playlists = names }
        }
    }

    private var lastListsAt = Date.distantPast

    /// Duplica el tema actual en la lista indicada.
    func addToPlaylist(_ name: String) {
        guard isMusic, !name.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok = self?.runOut(
                "tell application \"Music\" to duplicate current track to playlist \(Self.q(name))"
            ) != nil
            DispatchQueue.main.async { [weak self] in
                self?.flash(ok ? String(format: tr("mus.added"), name) : tr("mus.addFailed"))
            }
        }
    }

    /// Crea la lista y mete el tema actual en ella.
    func createPlaylist(name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isMusic, !n.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok = self?.runOut(
                "tell application \"Music\" to make new user playlist with properties {name:\(Self.q(n))}"
            ) != nil && self?.runOut(
                "tell application \"Music\" to duplicate current track to playlist \(Self.q(n))"
            ) != nil
            DispatchQueue.main.async { [weak self] in
                if ok { self?.playlists.append(n) }
                self?.flash(ok ? String(format: tr("mus.created"), n) : tr("mus.addFailed"))
            }
        }
    }

    /// Enlace para abrir/guardar el tema en Spotify (la API de
    /// AppleScript de Spotify no permite guardar ni listar).
    func openInSpotify() {
        guard source == "Spotify", !title.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let uri = Self.runOutStatic(
                "tell application \"Spotify\" to spotify url of current track"
            ), uri.hasPrefix("spotify:track:") else { return }
            let id = uri.dropFirst("spotify:track:".count)
            if let url = URL(string: "https://open.spotify.com/track/\(id)") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Mensaje transitorio bajo los botones (se borra solo).
    private func flash(_ msg: String) {
        actionMsg = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.actionMsg == msg { self?.actionMsg = "" }
        }
    }

    /// Comilla para AppleScript ("…" → "…").
    static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// runOut sin instancia (para openInSpotify desde fondo).
    private static func runOutStatic(_ source: String) -> String? {
        if ProcessInfo.processInfo.environment["NOTCH_OSASCRIPT"] != nil {
            return runCapture("/usr/bin/osascript", ["-e", source], trim: true)
        }
        scriptLock.lock()
        defer { scriptLock.unlock() }
        guard let script = NSAppleScript(source: source) else {
            return runCapture("/usr/bin/osascript", ["-e", source], trim: true)
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        guard err == nil else { return nil }
        return (result.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - estado

    private func apply(_ r: (t: String, a: String, p: Double, d: Double, playing: Bool, app: String)) {
        let changed = (title != r.t || artist != r.a || source != r.app)
        title = r.t
        artist = r.a
        source = r.app
        playing = r.playing
        position = r.p
        duration = r.d
        if changed {
            fetchArtwork(app: r.app)
            // El estado de favorito y las listas solo existen en Música.
            if r.app == "Music" {
                refreshFavorited()
                fetchPlaylists()
            } else {
                favorited = false
            }
            // Aviso estilo Lumio: sale del notch la canción nueva.
            // El PRIMER estado no es un cambio: si la app arranca con
            // un tema ya cargado, el aviso sale sin motivo y esconde
            // la tira de clima del notch (4,5 s) hasta que se abre el
            // panel. Se salta solo si ese primer estado llega nada más
            // arrancar; un tema que empieza después sí se anuncia.
            let inicial = !seenTrack && Date().timeIntervalSince(launched) < 5
            seenTrack = true
            if !inicial {
                NotificationCenter.default.post(name: .notchTrackChanged, object: nil)
            }
        }
    }

    /// Devuelve (título, artista, posición, duración, sonando) o nil.
    private func query(app: String) -> (String, String, Double, Double, Bool)? {
        let script = """
        tell application "\(app)"
          try
            set t to name of current track
            if t is "" then return ""
            set a to artist of current track
            set p to player position
            set d to duration of current track
            set s to "stopped"
            if player state is playing then set s to "playing"
            return t & " | " & a & " | " & (p as string) & " | " & (d as string) & " | " & s
          on error
            return ""
          end try
        end tell
        """
        guard let out = runOut(script), !out.isEmpty else { return nil }
        let parts = out.split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 5, !parts[0].isEmpty else { return nil }
        var dur = Self.num(parts[3])
        // Spotify devuelve milisegundos en algunos versiones.
        if dur > 6000 { dur /= 1000 }
        return (parts[0], parts[1], Self.num(parts[2]), dur, parts[4] == "playing")
    }

    /// Número con coma o punto decimal (el AppleScript respeta el locale).
    static func num(_ s: String) -> Double {
        Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    // MARK: - Carátula + color dominante

    private func fetchArtwork(app: String) {
        artworkToken += 1
        let token = artworkToken
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var image: NSImage?
            if app == "Spotify" {
                // Spotify expone la URL de la carátula.
                if let s = self.runOut("tell application \"Spotify\" to artwork url of current track"),
                   let url = URL(string: s),
                   let data = try? Data(contentsOf: url) {
                    image = NSImage(data: data)
                }
            } else {
                // Music.app: volcar los bytes de la carátula a un fichero.
                let path = NSTemporaryDirectory() + "notch-art.bin"
                let script = """
                tell application "Music"
                  try
                    set artData to data of artwork 1 of current track
                    set f to open for access POSIX file "\(path)" with write permission
                    set eof of f to 0
                    write artData to f
                    close access f
                    return "ok"
                  on error
                    return ""
                  end try
                end tell
                """
                if self.runOut(script) == "ok" {
                    image = NSImage(contentsOfFile: path)
                }
            }
            guard let img = image else { return }
            let color = Self.dominantColor(of: img)
            let color2 = Self.secondaryColor(of: img)
            DispatchQueue.main.async {
                guard token == self.artworkToken else { return }
                self.artwork = img
                // Lavado del panel animado al color de la canción.
                withAnimation(.easeInOut(duration: 1.1)) {
                    self.tint = color
                    self.tint2 = color2
                }
            }
        }
    }

    /// Color promedio de la carátula, realzado para que el lavado del
    /// panel se vea vivo (saturación y brillo acotados).
    static func dominantColor(of image: NSImage) -> Color? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ci = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(cgRect: ci.extent)
        ]), let output = filter.outputImage else { return nil }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: space])
        ctx.render(output, toBitmap: &px, rowBytes: 4, bounds: output.extent,
                   format: .RGBA8, colorSpace: space)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255,
                blue: CGFloat(px[2]) / 255, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // Realce: colores vivos pero no cegadores.
        s = max(0.42, min(s * 1.25, 0.95))
        b = min(max(b, 0.58), 0.82)
        return Color(hue: h, saturation: s, brightness: b)
    }

    /// Segundo color de la carátula para el degradado del ecualizador:
    /// el tono más presente alejado del dominante (como Lumio: dos
    /// colores vivos de la cover). Nil si la imagen es monocroma.
    static func secondaryColor(of image: NSImage) -> Color? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let n = 24
        guard let ctx = CGContext(
            data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: n * n * 4)
        let bins = 12
        var weight = [Double](repeating: 0, count: bins)
        var accR = [Double](repeating: 0, count: bins)
        var accG = [Double](repeating: 0, count: bins)
        var accB = [Double](repeating: 0, count: bins)
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            guard s > 0.18, v > 0.12, v < 0.97 else { continue }
            let bin = min(bins - 1, Int(h * CGFloat(bins)))
            let w = Double(s) * (0.4 + 0.6 * Double(v))
            weight[bin] += w
            accR[bin] += r * w; accG[bin] += g * w; accB[bin] += b * w
        }
        guard let top = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[top] > 0 else { return nil }
        // El mejor tono a distancia circular >= 3 casillas del dominante.
        let dist = { (a: Int, b: Int) in min((a - b + bins) % bins, (b - a + bins) % bins) }
        let second = weight.indices
            .filter { dist($0, top) >= 3 }
            .max(by: { weight[$0] < weight[$1] })
        guard let bin = second, weight[bin] > weight[top] * 0.12 else { return nil }
        let w = weight[bin]
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        NSColor(srgbRed: accR[bin] / w, green: accG[bin] / w, blue: accB[bin] / w, alpha: 1)
            .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        s = max(0.5, min(s * 1.3, 1))
        b = min(max(b, 0.6), 0.9)
        return Color(hue: h, saturation: s, brightness: b)
    }

    // MARK: - utilidades

    private static func isRunning(_ app: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.localizedName == app }
    }

    private func runOut(_ source: String) -> String? {
        // Escape hatch de diagnóstico: NOTCH_OSASCRIPT=1 fuerza el
        // camino viejo (fork + osascript) para comparar CPU.
        if ProcessInfo.processInfo.environment["NOTCH_OSASCRIPT"] != nil {
            return runCapture("/usr/bin/osascript", ["-e", source], trim: true)
        }
        // AppleScript compilado UNA vez y ejecutado DENTRO del proceso.
        // Medido: `osascript` fork+compilaba en cada llamada y costaba
        // ~0,12 s de CPU (con el sondeo a0,5 s se comía ~10 % de CPU
        // del Mac); NSAppleScript solo paga el Apple Event (~26 ms),
        // unas4 veces menos, con el MISMO guion y el MISMO resultado.
        // Si algo falla, se vuelve al camino de siempre (`osascript`).
        Self.scriptLock.lock()
        let script: NSAppleScript
        if let cached = Self.scriptCache[source] {
            script = cached
        } else if let compiled = NSAppleScript(source: source) {
            Self.scriptCache[source] = compiled
            script = compiled
        } else {
            Self.scriptLock.unlock()
            return runCapture("/usr/bin/osascript", ["-e", source], trim: true)
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        Self.scriptLock.unlock()
        if err != nil {
            // Mismo criterio que `osascript` con código de salida ≠0.
            return nil
        }
        // Igual que antes: la salida venía con final de línea, y con
        // trim=true se recortaba (el guion puede no devolver cadena).
        return (result.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Guiones ya compilados por su fuente (solo Music/Spotify) y su
    /// candado: NSAppleScript no es seguro usarlo desde dos hilos a la
    /// vez, y los sondeos llegan desde la cola de utilidad.
    private static let scriptLock = NSLock()
    private static var scriptCache: [String: NSAppleScript] = [:]
}

/// Reproducción estilo Lumio: carátula con vinilo asomando, título en
/// mayúsculas, barra de progreso con tiempos, controles y fuente arriba
/// a la derecha. El color de la carátula ilumina el panel del notch.
struct MusicView: View {
    @ObservedObject var store: MusicStore
    @ObservedObject private var settings = NotchSettings.shared
    @State private var showNewList = false
    @State private var newListName = ""

    private var fraction: Double {
        store.duration > 0 ? min(1, max(0, store.position / store.duration)) : 0
    }
    private var wash: Color { store.tint ?? Color.lumioMagenta }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                artworkStack
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.title.isEmpty ? tr("mus.silence") : store.title.uppercased())
                        .font(.notchMono(15))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(store.title.isEmpty ? tr("mus.none") : (store.artist.isEmpty ? store.source : store.artist))
                        .font(.notchMono(11))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(1)
                    progressBar
                        .padding(.top, 10)
                }
                Spacer(minLength: 6)
                controls
            }
            if !store.title.isEmpty {
                actionRow
                    .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) { sourceLabel }
        .onAppear { store.poll(); store.fetchPlaylists() }
    }

    // MARK: - piezas

    private var artworkStack: some View {
        ZStack {
            // Vinilo asomando detrás de la carátula.
            Circle()
                .fill(Color.black.opacity(0.9))
                .frame(width: 62, height: 62)
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .overlay(
                    Circle().stroke(Color.white.opacity(0.10), lineWidth: 1)
                        .frame(width: 40, height: 40)
                )
                .overlay(
                    Circle().fill(Color.white.opacity(0.25)).frame(width: 6, height: 6)
                )
                .offset(x: 27)
            Group {
                if let art = store.artwork {
                    Image(nsImage: art)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [wash.opacity(0.55), Color.black.opacity(0.8)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                        Image(systemName: "music.note")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
            }
            .frame(width: 74, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
        }
        .frame(width: 104, height: 78)
    }

    private var progressBar: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(wash)
                        .frame(width: max(4, geo.size.width * fraction), height: 4)
                }
            }
            .frame(height: 4)
            .animation(.linear(duration: 0.9), value: store.position)
            HStack {
                Text(Self.fmt(store.position))
                Spacer()
                Text("-" + Self.fmt(max(0, store.duration - store.position)))
            }
            .font(.notchMono(9))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.5))
        }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button { store.back() } label: {
                Image(systemName: "backward.fill")
            }
            .help(tr("mus.prev"))
            Button { store.togglePlay() } label: {
                Image(systemName: store.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 19, weight: .semibold))
            }
            .help(store.playing ? tr("mus.pause") : tr("mus.play"))
            Button { store.next() } label: {
                Image(systemName: "forward.fill")
            }
            .help(tr("mus.next"))
        }
        .buttonStyle(.plain)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.trailing, 4)
    }

    // MARK: - acciones sobre la canción

    /// Favorito, listas y (en Spotify) abrir el tema: solo Música
    /// permite guardar por AppleScript; en Spotify se abre el enlace
    /// para guardarla a un clic.
    private var actionRow: some View {
        HStack(spacing: 8) {
            Button { store.toggleFavorite() } label: {
                Image(systemName: store.favorited ? "heart.fill" : "heart")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(store.favorited ? Color(hex: "FF5A6E") : Color.white.opacity(0.75))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(store.favorited ? 0.12 : 0.06)))
            }
            .buttonStyle(.plain)
            .disabled(!store.isMusic)
            .help(store.favorited ? tr("mus.unfav") : tr("mus.fav"))
            Menu {
                if store.playlists.isEmpty {
                    Text(tr("mus.noLists"))
                } else {
                    ForEach(store.playlists, id: \.self) { name in
                        Button(name) { store.addToPlaylist(name) }
                    }
                }
                Divider()
                Button(tr("mus.newPlaylist")) { newListName = ""; showNewList = true }
            } label: {
                Image(systemName: "music.note.list")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(store.isMusic ? 0.75 : 0.35))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .menuStyle(.borderlessButton)
            .disabled(!store.isMusic)
            .help(tr("mus.addPlaylist"))
            .popover(isPresented: $showNewList) {
                HStack(spacing: 8) {
                    TextField(tr("mus.newPlaylistPh"), text: $newListName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                        .onSubmit { createList() }
                    Button(tr("mus.create")) { createList() }
                        .buttonStyle(NotchPrimaryButton(size: .mini, color: settings.accent))
                        .disabled(newListName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)
                .frame(width: 250)
            }
            if store.source == "Spotify" {
                Button { store.openInSpotify() } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help(tr("mus.openSpotify"))
                Text(tr("mus.onlyMusic"))
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.4))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !store.actionMsg.isEmpty {
                Text(store.actionMsg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
    }

    private func createList() {
        let n = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        showNewList = false
        store.createPlaylist(name: n)
    }

    private var sourceLabel: some View {        HStack(spacing: 4) {
            Circle()
                .fill(store.title.isEmpty ? Color.white.opacity(0.3) : wash.opacity(store.playing ? 1 : 0.45))
                .frame(width: 5, height: 5)
            Text(store.source.isEmpty ? tr("mus.music") : store.source.uppercased())
                .font(.notchMono(9))
                .kerning(1)
        }
        .foregroundStyle(Color.white.opacity(0.5))
    }

    private static func fmt(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
#endif
