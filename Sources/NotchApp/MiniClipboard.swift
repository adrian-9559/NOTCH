#if os(macOS)
import AppKit
import Combine
import NotchCore
import SwiftUI

// MARK: - Portapapeles local (solo memoria, como Win+V)
//
// Historial de lo copiado sin salir del Mac: se vigila el pasteboard
// general y se guardan los últimos N textos EN MEMORIA (nada en disco,
// se vacía al salir). Clic = copiar (+ pegar directo con auto-pegar y
// permiso de Accesibilidad). El atajo global lo abre junto al cursor.

// MARK: - Modelo

struct ClipEntry: Identifiable, Equatable {
    var id = UUID()
    var text: String
    var date = Date()
    /// Fijado: va primero y sobrevive a "Vaciar" y al tope.
    var pinned = false
}

final class ClipStore: ObservableObject {
    @Published private(set) var clips: [ClipEntry] = []
    @Published var justCopied: UUID?

    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    private var flashWork: DispatchWorkItem?

    var maxItems: Int {
        max(5, Int(UserDefaults.standard.object(forKey: "notchClipMax") as? Double ?? 30))
    }

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Lee el pasteboard si cambió (llamado por el timer y al mostrar).
    func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        guard let s = pb.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !s.isEmpty else { return }
        push(s)
    }

    /// Mete un texto arriba (evita duplicados seguidos, p. ej. re-copias).
    func push(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if clips.first?.text == t { return }
        clips.insert(ClipEntry(text: t), at: 0)
        trim()
    }

    /// Recorta al tope quitando primero lo NO fijado (lo fijado solo
    /// cae si todo está fijado: se va lo fijado más viejo).
    func trim() {
        while clips.count > maxItems {
            if let i = clips.lastIndex(where: { !$0.pinned }) {
                clips.remove(at: i)
            } else {
                clips.removeLast()
            }
        }
    }

    /// Orden de muestra: fijados primero (los más recientes arriba),
    /// luego el resto por recencia.
    var ordered: [ClipEntry] {
        clips.filter(\.pinned) + clips.filter { !$0.pinned }
    }

    func togglePin(_ clip: ClipEntry) {
        guard let i = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        clips[i].pinned.toggle()
    }

    func remove(_ clip: ClipEntry) {
        clips.removeAll { $0.id == clip.id }
        if justCopied == clip.id { justCopied = nil }
    }

    /// Copia un clip (y pega si está activado + hay confianza).
    func copy(_ clip: ClipEntry, paste: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(clip.text, forType: .string)
        lastChange = pb.changeCount
        flashWork?.cancel()
        justCopied = clip.id
        let w = DispatchWorkItem { [weak self] in self?.justCopied = nil }
        flashWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
        if paste {
            ReplyService.shared.pasteFromClipboard()
        }
    }

    /// Vaciar respeta lo fijado (para eso se fija: que no se pierda).
    func clear() {
        clips.removeAll { !$0.pinned }
        justCopied = nil
    }
}

// MARK: - Vista en la pestaña Notas

struct ClipboardView: View {
    @ObservedObject var store: ClipStore
    @ObservedObject private var settings = NotchSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                NotchTag(
                    icon: "clipboard.fill", text: tr("clip.title"),
                    color: settings.accent,
                    trailing: store.clips.isEmpty ? nil : "\(store.clips.count)"
                )
                Button(tr("clip.clear")) { store.clear() }
                    .buttonStyle(NotchGhostButton(size: .mini))
                    .disabled(store.clips.isEmpty)
            }
            if store.clips.isEmpty {
                VStack(spacing: 6) {
                    ZStack {
                        Circle().fill(Color.white.opacity(0.06)).frame(width: 34, height: 34)
                        Image(systemName: "clipboard")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.white.opacity(0.35))
                    }
                    Text(tr("clip.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(store.ordered.prefix(12)) { clip in
                        let copied = store.justCopied == clip.id
                        HStack(spacing: 8) {
                            Image(systemName: copied ? "checkmark.circle.fill" : (clip.pinned ? "pin.fill" : "doc.on.doc"))
                                .font(.system(size: copied ? 11 : 10))
                                .foregroundStyle(copied ? .green : (clip.pinned ? settings.accent : Color.white.opacity(0.35)))
                            Text(clip.text)
                                .font(.caption)
                                .foregroundStyle(Color.white.opacity(0.85))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 6)
                            Button {
                                store.togglePin(clip)
                            } label: {
                                Image(systemName: "pin")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(clip.pinned ? 0.9 : 0.35))
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(Color.white.opacity(0.07)))
                            }
                            .buttonStyle(.plain)
                            .help(clip.pinned ? tr("clip.unpin") : tr("clip.pin"))
                            Button {
                                store.remove(clip)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.35))
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(Color.white.opacity(0.07)))
                            }
                            .buttonStyle(.plain)
                            .help(tr("clip.delete"))
                            Text(shortWhen(clip.date))
                                    .font(.notchMono(9))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.white.opacity(0.07)))
                            }
                            .padding(.horizontal, 9).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(copied ? Color(hex: "2F9E6E").opacity(0.12) : Color.white.opacity(0.035))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(copied ? Color(hex: "2F9E6E").opacity(0.45) : Color.white.opacity(0.06), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { store.copy(clip, paste: settings.clipAutoPaste) }
                    }
                }
            }
            Text(tr("clip.hint"))
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.35))
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(8)
        .onAppear { store.poll() }
    }

    private func shortWhen(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return NotchDateFmt.hourMinute.string(from: d) }
        if cal.isDateInYesterday(d) { return tr("act.yesterday") }
        return NotchDateFmt.dayShortStyle.string(from: d)
    }
}

// MARK: - Mini popup estilo Win+V junto al cursor

/// Panel que sí coge teclado (a diferencia del notch): navegar con
/// ↑↓+Enter, 1-8 atajo directo, Esc cierra. Se esconde solo al
/// desactivarse la app (clic fuera).
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Geometría del popup (única fuente: controlador y vista la comparten).
enum ClipPopupMetrics {
    static let width: CGFloat = 400
    static let rowHeight: CGFloat = 56
    static let maxRows = 8
    /// Cabecera (título) + buscador + pie de ayuda, medidos en
    /// captura (el popup abraza el contenido sin hueco muerto).
    static let chromeHeight: CGFloat = 94

    static func height(forRows n: Int) -> CGFloat {
        chromeHeight + CGFloat(min(max(n, 1), maxRows)) * rowHeight
    }
}

final class ClipPopupController {
    private var panel: KeyPanel?
    private var frontApp: NSRunningApplication?
    /// Ventana para el arrastre manual desde la cabecera (con
    /// NSHostingView de por medio, `isMovableByWindowBackground`
    /// no recibe los clics: SwiftUI los consume antes).
    var window: NSWindow? { panel }
    var onPick: ((ClipEntry) -> Void)?

    func toggle(store: ClipStore) {
        if panel?.isVisible == true { hide(); return }
        show(store: store)
    }

    func show(store: ClipStore) {
        store.poll()
        frontApp = NSWorkspace.shared.frontmostApplication
        let w = ClipPopupMetrics.width
        let h = ClipPopupMetrics.height(forRows: store.ordered.count)
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(x: mouse.x + 12, y: mouse.y - 12 - h)
        if let scr = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            let vf = scr.visibleFrame
            origin.x = min(max(origin.x, vf.minX), vf.maxX - w)
            origin.y = min(max(origin.y, vf.minY), vf.maxY - h)
        }
        if panel == nil {
            let p = KeyPanel(
                contentRect: NSRect(x: origin.x, y: origin.y, width: w, height: h),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.hidesOnDeactivate = true
            panel = p
        }
        guard let p = panel else { return }
        p.setFrame(NSRect(x: origin.x, y: origin.y, width: w, height: h), display: true)
        p.contentView = NSHostingView(rootView:
            ClipPopupView(store: store,
                          onPick: { [weak self] clip in self?.pick(clip, store: store) },
                          onFilterCount: { [weak self] n in self?.fitHeight(rows: n) })
            .environment(\.colorScheme, .dark)
        )
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    /// Reajusta la altura al filtrar, manteniendo fijo el borde
    /// inferior (el popup no salta sobre el cursor). Parte del
    /// marco actual —no de un ancla guardada— para no deshacer un
    /// arrastre manual del usuario.
    func fitHeight(rows n: Int) {
        guard let p = panel, p.isVisible else { return }
        let h = ClipPopupMetrics.height(forRows: n)
        var f = p.frame
        f.size.height = h
        if let scr = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) {
            let vf = scr.visibleFrame
            f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.size.width)
            f.origin.y = min(max(f.origin.y, vf.minY), vf.maxY - h)
        }
        p.setFrame(f, display: true)
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func pick(_ clip: ClipEntry, store: ClipStore) {
        hide()
        let paste = NotchSettings.shared.clipAutoPaste
        store.copy(clip, paste: false)
        // Devuelve el foco a donde estaba y pega si toca.
        if let front = frontApp {
            front.activate()
            if paste {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    ReplyService.shared.pasteFromClipboard()
                }
            }
        } else if paste {
            ReplyService.shared.pasteFromClipboard()
        }
    }
}

/// Lista del popup: selección con teclado + clic + buscador.
/// Foco por defecto en la lista (atajos 1-8 intactos); "/" o clic
/// llevan el foco al buscador. Enter tiene guarda anti-doble
/// (onSubmit del campo y onKeyPress del contenedor pueden disparar
/// los dos); Esc es idempotente (limpia, quita foco, cierra).
struct ClipPopupView: View {
    @ObservedObject var store: ClipStore
    var onPick: (ClipEntry) -> Void
    var onFilterCount: (Int) -> Void = { _ in }
    @State private var selected = 0
    @State private var query = ""
    @State private var hovered: UUID?
    @State private var picked = false
    @State private var lastEsc = Date.distantPast
    @FocusState private var focused: Bool
    @FocusState private var searchFocused: Bool
    /// Origen de la ventana al empezar un arrastre de cabecera.
    @State private var dragBase: NSPoint?

    private var base: [ClipEntry] { store.ordered }
    private var items: [ClipEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(base.prefix(ClipPopupMetrics.maxRows)) }
        return Array(base.filter { $0.text.lowercased().contains(q) }.prefix(ClipPopupMetrics.maxRows))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "clipboard.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NotchSettings.shared.accent)
                Text(tr("clip.title"))
                    .font(.notchMono(11))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .kerning(1.2)
                Spacer()
                if !store.clips.isEmpty {
                    Button { store.clear() } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help(tr("clip.clear"))
                }
                Text("Esc")
                    .font(.notchMono(9))
                    .foregroundStyle(Color.white.opacity(0.35))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
            }
            .padding(.horizontal, 12).padding(.top, 10)
            // Arrastre manual: con NSHostingView de por medio el
            // fondo de AppKit nunca recibe el clic, así que la
            // cabecera mueve la ventana a mano (los botones y el
            // buscador siguen intactos: el toque corto no arrastra).
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { v in
                        guard let win = ClipPopupCenter.shared.window else { return }
                        if dragBase == nil { dragBase = win.frame.origin }
                        var f = win.frame
                        f.origin.x = (dragBase?.x ?? 0) + v.translation.width
                        f.origin.y = (dragBase?.y ?? 0) - v.translation.height
                        win.setFrame(f, display: true)
                    }
                    .onEnded { _ in dragBase = nil }
            )
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                TextField(tr("clip.search"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .onSubmit { fireSelected() }
                if !query.isEmpty {
                    Button { query = ""; selected = 0 } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("/")
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.35))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(searchFocused ? NotchSettings.shared.accent.opacity(0.5) : Color.white.opacity(0.09), lineWidth: 1)
            )
            .padding(.horizontal, 10)
            if items.isEmpty {
                Text(store.clips.isEmpty ? tr("clip.empty") : tr("clip.noResults"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                ForEach(items.indices, id: \.self) { i in
                    let clip = items[i]
                    HStack(spacing: 8) {
                        Text("\(i + 1)")
                            .font(.notchMono(10))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .frame(width: 14)
                        Text(clip.text)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if hovered == clip.id || selected == i {
                            Button {
                                store.togglePin(clip)
                            } label: {
                                Image(systemName: clip.pinned ? "pin.fill" : "pin")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(clip.pinned ? NotchSettings.shared.accent : Color.white.opacity(0.5))
                                    .frame(width: 24, height: 24)
                                    .background(Circle().fill(Color.white.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                            .help(clip.pinned ? tr("clip.unpin") : tr("clip.pin"))
                            Button {
                                store.remove(clip)
                                selected = min(selected, max(items.count - 2, 0))
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.5))
                                    .frame(width: 24, height: 24)
                                    .background(Circle().fill(Color.white.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                            .help(tr("clip.delete"))
                        } else {
                            Text(shortWhen(clip.date))
                                .font(.notchMono(9))
                                .foregroundStyle(Color.white.opacity(0.4))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: ClipPopupMetrics.rowHeight, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(i == selected
                                  ? NotchSettings.shared.accent.opacity(0.22)
                                  : (clip.pinned ? NotchSettings.shared.accent.opacity(0.08) : Color.clear))
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { fire(clip) }
                    .onHover { h in
                        hovered = h ? clip.id : (hovered == clip.id ? nil : hovered)
                        if h { selected = i }
                    }
                }
            }
            Text(tr("clip.popupHint"))
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.3))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 2)
        }
        .padding(.bottom, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .focusable()
        .focused($focused)
        .onAppear {
            focused = true
            picked = false
        }
        .onChange(of: query) { _, _ in
            selected = 0
            onFilterCount(items.count)
        }
        .onChange(of: store.clips.count) { _, _ in
            selected = min(selected, max(items.count - 1, 0))
            onFilterCount(items.count)
        }
        .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
        .onKeyPress(.downArrow) {
            selected = min(max(items.count - 1, 0), selected + 1)
            return .handled
        }
        .onKeyPress(.return) {
            if items.indices.contains(selected) { fire(items[selected]) }
            return .handled
        }
        .onKeyPress(.escape) { handleEscape(); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "12345678")) { press in
            if !searchFocused, let n = Int(press.characters), items.indices.contains(n - 1) {
                fire(items[n - 1])
            }
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "/")) { _ in
            if !searchFocused { searchFocused = true }
            return .handled
        }
    }

    /// Un solo disparo por apertura (el Enter del campo y el del
    /// contenedor pueden llegar los dos a la vez).
    private func fire(_ clip: ClipEntry) {
        guard !picked else { return }
        picked = true
        onPick(clip)
    }

    private func fireSelected() {
        if items.indices.contains(selected) { fire(items[selected]) }
    }

    /// Esc con antirrebote: limpia, quita foco, cierra (en ese orden).
    /// Idempotente aunque el evento llegue por dos vías.
    private func handleEscape() {
        guard Date().timeIntervalSince(lastEsc) > 0.3 else { return }
        lastEsc = Date()
        if searchFocused, !query.isEmpty {
            query = ""
            selected = 0
        } else if searchFocused {
            searchFocused = false
            focused = true
        } else {
            ClipPopupCenter.shared.hide()
        }
    }

    private func shortWhen(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return NotchDateFmt.hourMinute.string(from: d) }
        if cal.isDateInYesterday(d) { return tr("act.yesterday") }
        return NotchDateFmt.dayShortStyle.string(from: d)
    }
}

/// Acceso global al popup (teclas Esc y atajo lo usan).
enum ClipPopupCenter {
    static let shared = ClipPopupController()
}
#endif
