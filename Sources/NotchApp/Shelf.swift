#if os(macOS)
import AppKit
import NotchCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Modelo

struct ShelfItem: Identifiable {
    let id = UUID()
    var url: URL
    var addedAt = Date()
    var autoScreenshot = false
    /// Texto extraído por OCR (nil = sin procesar todavía). En
    /// memoria: la estantería vive24 h, no hace falta persistirlo.
    var ocrText: String? = nil
    var displayName: String { url.lastPathComponent }
}

// MARK: - Store

final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []
    @Published var lastAction: String = ""
    @Published var pendingPathForNotch = "" // para "va al reply del notch"
    private var watcher: Timer?
    private var knownScreenshots: Set<String> = []

    init() {
        startScreenshotWatcher()
    }

    func add(urls: [URL]) {
        for u in urls where !items.contains(where: { $0.url == u }) {
            let item = ShelfItem(url: u)
            items.append(item)
            ocr(item)
        }
        lastAction = urls.count == 1 ? tr("shelf.added", urls[0].lastPathComponent) : tr("shelf.addedN", urls.count)
    }

    /// Extrae el texto de la imagen en background y lo guarda en la
    /// fila. Las capturas automáticas pasan por `add`, así que las
    /// de clase se procesan solas al aparecer.
    private func ocr(_ item: ShelfItem) {
        let id = item.id
        let path = item.url.path
        let langs = ShelfOCR.languages(for: NotchSettings.shared.langCode)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let text = ShelfOCR.recognize(url: URL(fileURLWithPath: path), languages: langs)
            DispatchQueue.main.async {
                guard let self,
                      let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[i].ocrText = text
            }
        }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
    }

    /// Como Lumio ("kept for a day"): lo que lleva 24 h se retira solo.
    /// El original nunca se toca: solo sale de la estantería.
    static let keepHours: TimeInterval = 24 * 3600

    func purgeExpired() {
        let cutoff = Date().addingTimeInterval(-Self.keepHours)
        let n = items.count
        items.removeAll { $0.addedAt < cutoff }
        if items.count != n {
            lastAction = tr("shelf.retiredN", n - items.count)
        }
    }

    /// Cuánto le queda en la estantería ("se borra en 5h").
    func remaining(_ item: ShelfItem) -> String {
        let left = item.addedAt.addingTimeInterval(Self.keepHours).timeIntervalSince(Date())
        guard left > 0 else { return tr("shelf.retiring") }
        let h = Int(left) / 3600
        if h > 0 { return tr("shelf.expiryH", h) }
        return tr("shelf.expiryM", max(1, Int(left) / 60))
    }

    // MARK: - Screenshots automáticos

    private func screenshotDirs() -> [URL] {
        let fm = FileManager.default
        let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first
        var dirs = [desktop].compactMap { $0 }
        // Respeta el destino configurado de screencapture. Se lee la
        // salida antes de esperar (runCapture): aquí se esperaba
        // primero, que es el patrón que puede colgar el arranque.
        // `defaults read` sale con ≠0 si la clave no existe → nil.
        if let loc = runCapture("/usr/bin/defaults",
                                ["read", "com.apple.screencapture", "location"],
                                trim: true),
           !loc.isEmpty {
            let expanded = (loc as NSString).expandingTildeInPath
            dirs.append(URL(fileURLWithPath: expanded))
        }
        return dirs
    }

    private func startScreenshotWatcher() {
        // Sembrar en background: listar el Escritorio en el hilo
        // principal bloqueaba `applicationDidFinishLaunching` (con el
        // permiso de carpetas en disputa, `open()` se quedaba colgado
        // y la app arrancaba sin ventanas). El timer arranca cuando
        // la semilla ya está puesta, para no duplicar capturas.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let known = Set(self.currentScreenshots().map(\.path))
            DispatchQueue.main.async { [weak self] in
                self?.seedFinished(known)
            }
        }
    }

    /// En el hilo principal: guarda la semilla y arranca el watcher.
    private func seedFinished(_ known: Set<String>) {
        knownScreenshots = known
        watcher = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.collectNewScreenshots()
        }
    }

    private func currentScreenshots() -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for dir in screenshotDirs() {
            let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            for k in kids where Self.isScreenshot(k) {
                out.append(k)
            }
        }
        return out
    }

    static func isScreenshot(_ url: URL) -> Bool {
        let n = url.lastPathComponent.lowercased()
        guard ["png", "jpg", "jpeg", "tiff"].contains(url.pathExtension.lowercased()) else { return false }
        return n.contains("screenshot") || n.contains("screen shot") || n.contains("captura de pantalla") || n.contains("grabaci")
    }

    private func collectNewScreenshots() {
        purgeExpired()
        for u in currentScreenshots() where !knownScreenshots.contains(u.path) {
            knownScreenshots.insert(u.path)
            // Solo las recientes (últimos 60s) entran solas.
            if let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
               let m = attrs[.modificationDate] as? Date,
               Date().timeIntervalSince(m) < 120 {
                var item = ShelfItem(url: u)
                item.autoScreenshot = true
                if !items.contains(where: { $0.url == u }) { items.append(item) }
                lastAction = tr("shelf.shot", u.lastPathComponent)
            }
        }
    }

    // MARK: - Acciones (el original nunca modifica el archivo)

    func reveal(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func shareViaAirDrop(_ item: ShelfItem) {
        guard let svc = NSSharingService(named: .sendViaAirDrop) else {
            lastAction = tr("shelf.noAirdrop"); return
        }
        svc.perform(withItems: [item.url])
        lastAction = tr("shelf.sharing")
    }

    func compress(_ item: ShelfItem) {
        let dst = item.url.deletingPathExtension().appendingPathExtension("zip")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-c", "-k", "--sequesterRsrc", item.url.path, dst.path]
        do {
            try task.run(); task.waitUntilExit()
            if task.terminationStatus == 0 {
                add(urls: [dst]); lastAction = tr("shelf.compressed", dst.lastPathComponent)
            } else { lastAction = tr("shelf.noCompress") }
        } catch { lastAction = tr("shelf.noCompress") }
    }

    func convertToJPG(_ item: ShelfItem) {
        guard let img = NSImage(contentsOf: item.url),
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            lastAction = tr("shelf.badFormat", "JPG"); return
        }
        let dst = item.url.deletingPathExtension().appendingPathExtension("jpg")
        do {
            try jpg.write(to: dst)
            add(urls: [dst]); lastAction = tr("shelf.jpg", dst.lastPathComponent)
        } catch { lastAction = tr("shelf.noCreate", "JPG") }
    }

    func convertToPDF(_ item: ShelfItem) {
        guard let img = NSImage(contentsOf: item.url) else {
            lastAction = tr("shelf.badFormat", "PDF"); return
        }
        // Una página con la imagen encajada.
        let page = NSRect(x: 0, y: 0, width: 595, height: 842) // A4 @72dpi
        let pdf = NSMutableData()
        var mediaBox = page
        guard let consumer = CGDataConsumer(data: pdf as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            lastAction = tr("shelf.noCreate", "PDF"); return
        }
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
            let scale = min((page.width - 72) / iw, (page.height - 72) / ih)
            let w = iw * scale, h = ih * scale
            ctx.draw(cg, in: CGRect(x: (page.width - w) / 2, y: (page.height - h) / 2, width: w, height: h))
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage(); ctx.closePDF()
        let dst = item.url.deletingPathExtension().appendingPathExtension("pdf")
        do {
            try (pdf as Data).write(to: dst)
            add(urls: [dst]); lastAction = "PDF: \(dst.lastPathComponent)"
        } catch { lastAction = tr("shelf.noCreate", "PDF") }
    }

    // MARK: - "To agent": entregar a la sesión elegida

    func sendToAgent(_ item: ShelfItem, session: AgentSession) {
        let ok = HandoffService.deliver(path: item.url.path, to: session)
        if ok {
            lastAction = tr("shelf.delivered", session.agent.displayName)
        } else {
            // Fallback: path en portapapeles + ventana al frente, pulsa ⌘V.
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(item.url.path, forType: .string)
            ReplyService.shared.focus(session: session)
            lastAction = tr("shelf.pathHint", session.agent.displayName)
        }
    }
}

// MARK: - Handoff por terminal

enum HandoffService {
    /// true si el path quedó insertado en el prompt del agente.
    static func deliver(path: String, to session: AgentSession) -> Bool {
        let running = NSWorkspace.shared.runningApplications
        let isRunning: (String) -> Bool = { id in running.contains { $0.bundleIdentifier == id } }

        if isRunning("com.googlecode.iterm2") {
            // En iTerm el path aparece en el prompt por sí solo.
            return osascript("tell application \"iTerm\" to tell current session of current window to write text \(quoted(path))")
        }
        if session.agent == .codex || session.agent == .claudeCode,
           isRunning("com.microsoft.VSCode") || isRunning("com.openai.codex") {
            // Codex app y Claude en VS Code: va al reply del notch.
            NotificationCenter.default.post(name: .notchPrefillReply, object: path)
            ReplyService.shared.focus(session: session)
            return true
        }
        return false
    }

    static func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    @discardableResult
    static func osascript(_ source: String) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", source]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run(); task.waitUntilExit(); return task.terminationStatus == 0 }
        catch { return false }
    }
}

extension Notification.Name {
    static let notchPrefillReply = Notification.Name("notchPrefillReply")
}

// MARK: - Vista estilo Lumio: dropzone punteada + kept for a day

/// Muñeco de la estantería: «portador geométrico».
///
/// Cabeza-cuerpo con visor, cara de dos ojos de acento, antena con
/// luz, brazos articulados y pies; respira, parpadea, mira alrededor,
/// se inclina al arrastrar y celebra la suelta (salto + brazos arriba).
/// Decorativo: `accessibilityHidden` porque el estado ya lo comunica
/// `shelf.lastAction`.
struct ShelfBuddy: View {
    var targeted = false
    var celebrating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false
    @State private var blink = false

    /// Ojos: de 6 pt a 1,5 pt al parpadear.
    private var eyeH: CGFloat { blink ? 1.5 : 6 }
    /// Brazos arriba celebrando; en reposo, ligeramente abiertos.
    private var armAngle: Double { celebrating ? 34 : (targeted ? 14 : 7) }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Sombra en el suelo: se encoge al saltar (despega).
            Ellipse()
                .fill(Color.black.opacity(0.45))
                .frame(width: celebrating ? 15 : 27, height: 5)
                .blur(radius: 3)
                .offset(y: 2)

            character
        }
        .frame(width: 50, height: 60)
        .accessibilityHidden(true)
    }

    private var character: some View {
        VStack(spacing: 1) {
            // Antena con luz de acento (pulsa al celebrar).
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.ink3).frame(width: 1.5, height: 7)
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 5, height: 5)
                    .shadow(color: Theme.accent.opacity(celebrating ? 0.9 : 0.55),
                            radius: celebrating ? 4 : 2.5)
            }
            .frame(height: 7)

            // Cuerpo + brazos por detrás.
            ZStack {
                HStack(spacing: 25) {
                    arm(flip: true)
                    arm(flip: false)
                }
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.surfaceHi)
                    .frame(width: 30, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                    )
                // Visor: cara con dos ojos de acento.
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.base)
                    .frame(width: 22, height: 14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                    )
                    .overlay {
                        HStack(spacing: 6) {
                            eye
                            eye
                        }
                    }
                    .offset(y: -6)
                    .shadow(color: Theme.accent.opacity(targeted ? 0.35 : 0),
                            radius: 6)
                // Rejilla de pecho.
                VStack(spacing: 3) {
                    Capsule().fill(Theme.ink3.opacity(0.55)).frame(width: 14, height: 1.5)
                    Capsule().fill(Theme.ink3.opacity(0.35)).frame(width: 9, height: 1.5)
                }
                .offset(y: 10)
            }
            .frame(width: 50, height: 40)

            // Pies.
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.ink3).frame(width: 9, height: 4)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.ink3).frame(width: 9, height: 4)
            }
            .offset(y: -2)
        }
        .offset(y: (breathe ? -1.5 : 1.5) + (celebrating ? -7 : 0))
        .rotationEffect(.degrees(targeted ? -6 : 0))
        .scaleEffect(celebrating ? 1.06 : 1)
        .animation(reduceMotion ? .easeOut(duration: Theme.durFast)
                   : .easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                   value: breathe)
        .animation(.easeOut(duration: 0.18), value: targeted)
        .animation(.spring(response: 0.3, dampingFraction: 0.45), value: celebrating)
        .onAppear {
            guard !reduceMotion else { return }
            breathe = true
        }
        .task {
            guard !reduceMotion else { return }
            // Parpadeo aleatorio cada 4–7 s.
            while !Task.isCancelled {
                let secs = UInt64(Double.random(in: 4...7) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: secs)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.1)) { blink = true }
                try? await Task.sleep(nanoseconds: 120_000_000)
                withAnimation(.easeOut(duration: 0.1)) { blink = false }
            }
        }
    }

    private var eye: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(Theme.accent)
            .frame(width: 4.5, height: eyeH)
            .shadow(color: Theme.accent.opacity(0.55), radius: 2)
            .animation(.easeOut(duration: 0.1), value: blink)
    }

    /// Brazo cápsula articulado desde el hombro (anchor .top).
    private func arm(flip: Bool) -> some View {
        Capsule()
            .fill(Theme.surface)
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .frame(width: 5, height: 18)
            .rotationEffect(.degrees(flip ? -armAngle : armAngle), anchor: .top)
            .animation(.spring(response: 0.3, dampingFraction: 0.5),
                       value: armAngle)
    }
}

struct ShelfView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var shelf: ShelfStore
    @ObservedObject private var settings = NotchSettings.shared
    @State private var isTargeted = false
    /// Búsqueda por nombre o por el texto extraído con OCR.
    @State private var query = ""
    /// Celebración del muñeco al soltar un archivo.
    @State private var celebrate = false

    /// Filtra por nombre de archivo o por el texto de la captura:
    /// «teorema» encuentra la imagen donde aparece, aunque el nombre
    /// sea un «Captura de pantalla…».
    private var filtered: [ShelfItem] {
        let items = shelf.items
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        let needle = q.folding(options: [.diacriticInsensitive, .caseInsensitive],
                               locale: .current)
        return items.filter { item in
            let hay = (item.displayName + "\n" + (item.ocrText ?? ""))
                .folding(options: [.diacriticInsensitive, .caseInsensitive],
                         locale: .current)
            return hay.contains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                NotchTag(icon: "tray.fill", text: NotchTab.shelf.title, color: settings.accent)
                HStack(spacing: 4) {
                    Image(systemName: "tray").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(tr("shelf.kept")).font(.notchMono(10)).foregroundStyle(.secondary)
                }
                .help(tr("shelf.kept"))
            }
            HStack(alignment: .bottom, spacing: 10) {
                ShelfBuddy(targeted: isTargeted, celebrating: celebrate)
                    .onChange(of: shelf.items.count) { old, new in
                        guard new > old else { return }
                        celebrate = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
                            celebrate = false
                        }
                    }
                // Dropzone punteada verde, como Lumio.
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "basket").font(.system(size: 13)).foregroundStyle(Color(hex: "2F9E6E"))
                        Text(tr("shelf.drop"))
                            .font(.notchMono(12)).foregroundStyle(.white)
                    }
                    Text(tr("shelf.dropSub"))
                        .font(.caption).foregroundStyle(Color.white.opacity(0.45))
                        .fixedSize(horizontal: false, vertical: true)
                    // Sin nada: las acciones abren el selector y aplican.
                    if shelf.items.isEmpty {
                        Text(tr("shelf.pickTip"))
                            .font(.caption2).foregroundStyle(Color.white.opacity(0.4))
                        HStack(spacing: 4) {
                            Button(tr("shelf.airdrop")) { pick(shelf.shareViaAirDrop) }
                            Button("Zip") { pick(shelf.compress) }
                            Button("JPG") { pick(shelf.convertToJPG) }
                            Button("PDF") { pick(shelf.convertToPDF) }
                        }
                        .buttonStyle(NotchGhostButton(size: .mini))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isTargeted ? Color(hex: "2F9E6E").opacity(0.18) : Color.white.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(hex: "2F9E6E").opacity(isTargeted ? 0.9 : 0.5),
                                      style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                )
            }
            if !shelf.lastAction.isEmpty {
                Text(shelf.lastAction).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            // Búsqueda: nombre o texto (OCR) de las capturas.
            if !shelf.items.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.4))
                    TextField("", text: $query,
                              prompt: Text(tr("shelf.search"))
                                .foregroundStyle(Color.white.opacity(0.35)))
                        .textFieldStyle(.plain)
                        .font(.notchMono(11))
                        .foregroundStyle(.white)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
            }
            if filtered.isEmpty && !query.isEmpty {
                Text(tr("shelf.noMatch"))
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 6)
            }
            ForEach(filtered) { item in
                ShelfRow(item: item, store: store, shelf: shelf)
            }
        }
        .padding(8)
        .onAppear { shelf.purgeExpired() }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { shelf.add(urls: [url]) } }
                }
            }
            return true
        }
    }

    /// Selector de archivos que aplica la acción al momento (para la
    /// dropzone vacía): elige y sale hecho.
    private func pick(_ action: @escaping (ShelfItem) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        // La app es accessory: traerla al frente o el diálogo queda detrás.
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { resp in
            guard resp == .OK else { return }
            let urls = panel.urls
            DispatchQueue.main.async {
                shelf.add(urls: urls)
                for u in urls {
                    if let item = shelf.items.first(where: { $0.url == u }) {
                        action(item)
                    }
                }
            }
        }
    }
}

private struct ShelfRow: View {
    var item: ShelfItem
    @ObservedObject var store: SessionStore
    @ObservedObject var shelf: ShelfStore
    /// Texto (OCR) extraído desplegado.
    @State private var showText = false

    var live: [AgentSession] {
        store.sessions.filter { $0.status == .working || $0.status == .waiting }
    }

    /// Miniatura si es imagen; icono del sistema si no.
    private var thumb: some View {
        Group {
            if let img = NSImage(contentsOf: item.url) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08))
                    Image(systemName: "doc")
                        .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            thumb
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.displayName).font(.notchMono(12)).lineLimit(1)
                    Spacer()
                    Text(shelf.remaining(item)).font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Button(tr("shelf.airdrop")) { shelf.shareViaAirDrop(item) }
                    Button("Zip") { shelf.compress(item) }
                    Button("JPG") { shelf.convertToJPG(item) }
                    Button("PDF") { shelf.convertToPDF(item) }
                }
                .buttonStyle(NotchGhostButton(size: .mini))
                HStack(spacing: 4) {
                    Button(tr("shelf.view")) { shelf.reveal(item) }
                    Button(tr("shelf.path")) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(item.url.path, forType: .string)
                        shelf.lastAction = tr("shelf.pathCopied")
                    }
                    Button(tr("shelf.delete")) { shelf.remove(item) }
                    if item.ocrText != nil {
                        Button(showText ? tr("shelf.hideText") : tr("shelf.text")) {
                            withAnimation(.snappy(duration: 0.2)) { showText.toggle() }
                        }
                    }
                    if !live.isEmpty {
                        Menu(tr("shelf.toAgent")) {
                            // Una entrada por agente aunque haya varias
                            // instancias (TUIs) abiertas.
                            ForEach(Array(Set(live.map(\.agent))), id: \.self) { agent in
                                Button(agent.displayName) {
                                    if let s = live.first(where: { $0.agent == agent }) {
                                        shelf.sendToAgent(item, session: s)
                                    }
                                }
                            }
                        }
                    }
                }
                .controlSize(.mini)
                .buttonStyle(.link)
                .font(.caption)
                // Texto extraído: se puede leer aquí y copiarlo sin
                // abrir la imagen (para pegarlo en los apuntes).
                if showText, let text = item.ocrText {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(text)
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.65))
                            .lineLimit(8)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(tr("shelf.copyText")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(text, forType: .string)
                            shelf.lastAction = tr("shelf.textCopied")
                        }
                        .controlSize(.mini)
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.04))
                    )
                }
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background))
    }
}
#endif
