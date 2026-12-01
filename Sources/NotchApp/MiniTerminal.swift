#if os(macOS)
import AppKit
import SwiftTerm
import SwiftUI

// MARK: - Terminal en el notch: lanzar agentes de IA con SwiftTerm.
//
// Terminal REAL (VT100/xterm) embebida en el panel, con soporte de
// varias sesiones: cada pestaña de la navbar Terminal muestra chips
// numerados; cada chip es una shell viva independiente (el proceso
// sigue aunque cambies de chip o de pestaña). Botones rápidos para
// lanzar los agentes de IA en la terminal activa.

/// Una terminal viva: vista SwiftTerm + su proceso. Fuera del árbol
/// SwiftUI el objeto sigue vivo, así que las shells sobreviven a los
/// cambios de pestaña.
@MainActor
final class TerminalSession: Identifiable {
    let id = UUID()
    /// Vista embebida (NSView de SwiftTerm). Es `let`: para "reiniciar"
    /// se crea otra sesión (ver `TerminalStore.restart`).
    let view: LocalProcessTerminalView
    /// false tras `processTerminated` / fallo de arranque.
    private(set) var alive = true
    private let delegate: SessionDelegate

    init() {
        delegate = SessionDelegate()
        let v = LocalProcessTerminalView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 200),
            font: NSFont.userFixedPitchFont(ofSize: 12)
                ?? .monospacedSystemFont(ofSize: 12, weight: .regular),
            options: TerminalOptions()
        )
        // Sobre el vidrio oscuro del notch: fondo negro y texto blanco
        // (el default claro chocaría con el panel).
        v.nativeBackgroundColor = .black
        v.nativeForegroundColor = .white
        view = v
        delegate.session = self
        v.processDelegate = delegate
        // Shell de login del usuario (`-l`): carga .zprofile/.zshrc y
        // así PATH de homebrew/npm — sin eso `opencode` no se encuentra.
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        v.startProcess(executable: shell, args: ["-l"])
    }

    func markDead() {
        alive = false
        TerminalStore.shared.bump()
    }

    /// Envía texto a la shell (un comando termina en retorno de carro).
    func send(_ text: String) {
        guard alive else { return }
        view.send(txt: text)
    }
}

/// Delegate de SwiftTerm: obligatorios sizeChanged/title/cwd/terminated
/// (el resto tiene implementación por defecto en la librería).
@MainActor
private final class SessionDelegate: LocalProcessTerminalViewDelegate {
    weak var session: TerminalSession?

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        session?.markDead()
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        session?.markDead()
    }
}

/// Almacén de sesiones. Singleton: las shells viven mientras viva la app.
@MainActor
final class TerminalStore: ObservableObject {
    static let shared = TerminalStore()
    @Published private(set) var sessions: [TerminalSession] = []
    @Published var activeID: UUID?

    private init() {}

    var active: TerminalSession? {
        sessions.first { $0.id == activeID } ?? sessions.first
    }

    /// Nueva terminal y la deja activa.
    func add() {
        let s = TerminalSession()
        sessions.append(s)
        activeID = s.id
        fputs("NOTCH-TERM nueva sesión \(s.id.uuidString.prefix(8)) total=\(sessions.count)\n", stderr)
    }

    /// Cierra una terminal (mínimo una siempre viva).
    func close(_ id: UUID) {
        guard sessions.count > 1, let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        let s = sessions.remove(at: i)
        s.view.terminate()
        if activeID == id { activeID = sessions.first?.id }
    }

    /// Mata todas las shells (salida de la app): sin esto los hijos
    /// zsh quedan huérfanos y siguen corriendo en segundo plano.
    func terminateAll() {
        for s in sessions { s.view.terminate() }
        sessions = []
        activeID = nil
    }

    /// Reinicia una terminal muerta: la sustituye por una nueva en su
    /// sitio. Antes se descartaba la vieja sin `terminate()`, con lo
    /// que cada reinicio dejaba la shell anterior corriendo en
    /// segundo plano (fuga de procesos).
    func restart(_ id: UUID) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        let old = sessions[i]
        old.view.terminate()
        let fresh = TerminalSession()
        sessions[i] = fresh
        activeID = fresh.id
    }

    /// Lanza un comando en la terminal activa (o crea una si no hay).
    func launch(_ command: String) {
        if active == nil { add() }
        guard let a = active else { return }
        if a.alive {
            a.send(command + "\r")
        } else {
            // Terminal muerta: la renueva y reintenta en la nueva.
            restart(a.id)
            active?.send(command + "\r")
        }
    }

    /// Refresca la UI (p.ej. al morir un proceso).
    func bump() { objectWillChange.send() }
}

/// Contenedor NSView que monta la vista de la sesión activa.
/// `.id(session.id)` en el llamador fuerza recreación al cambiar de sesión.
private struct TermHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        mount(session.view, in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        mount(session.view, in: container)
    }

    private func mount(_ term: NSView, in container: NSView) {
        guard container.subviews.first !== term else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(term)
        term.frame = container.bounds
        term.autoresizingMask = [.width, .height]
    }
}

// MARK: - Vista de la pestaña

struct TerminalTabView: View {
    @ObservedObject private var store = TerminalStore.shared
    @ObservedObject private var settings = NotchSettings.shared

    /// Comandos rápidos: command → etiqueta. Los CLI de los agentes.
    private static let launchers: [(cmd: String, label: String)] = [
        ("opencode", "opencode"),
        ("claude", "claude"),
        ("codex", "codex"),
        ("gemini", "gemini"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(store.sessions) { s in
                    sessionChip(s)
                }
                Button {
                    store.add()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .frame(width: 24, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .help(tr("term.new"))
                Spacer(minLength: 0)
            }

            // Lanzamiento rápido de agentes en la terminal activa.
            HStack(spacing: 6) {
                Text(tr("term.agents").uppercased())
                    .font(.notchMono(8))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .kerning(1.2)
                ForEach(Self.launchers, id: \.cmd) { l in
                    Button {
                        store.launch(l.cmd)
                    } label: {
                        Text(l.label)
                            .font(.notchMono(10))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(Color.white.opacity(0.08))
                            )
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            // Terminal activa.
            ZStack {
                if let active = store.active {
                    TermHost(session: active)
                        .id(active.id)
                    if !active.alive {
                        // Proceso terminado: ofrecer reiniciar.
                        VStack(spacing: 8) {
                            Text(tr("term.hint"))
                                .font(.notchMono(10))
                                .foregroundStyle(Color.white.opacity(0.5))
                            Button {
                                store.restart(active.id)
                            } label: {
                                Label(tr("term.new"), systemImage: "arrow.counterclockwise")
                                    .font(.notchMono(11))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Color.white.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.75))
                    }
                } else {
                    Text(tr("term.empty"))
                        .font(.notchMono(11))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
        }
        .padding(8)
        .onAppear {
            if store.sessions.isEmpty { store.add() }
        }
    }

    /// Chip de sesión: número + × (si hay más de una).
    @ViewBuilder
    private func sessionChip(_ s: TerminalSession) -> some View {
        let isActive = store.activeID == s.id || (store.activeID == nil && store.sessions.first?.id == s.id)
        HStack(spacing: 4) {
            Button {
                store.activeID = s.id
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(s.alive
                              ? (isActive ? settings.accent : Color(hex: "2F9E6E"))
                              : Color(hex: "E0574B"))
                        .frame(width: 6, height: 6)
                    Text("\(store.sessions.firstIndex(where: { $0.id == s.id }).map { $0 + 1 } ?? 1)")
                        .font(.notchMono(10))
                        .foregroundStyle(isActive ? .white : Color.white.opacity(0.6))
                        .monospacedDigit()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(isActive ? Color.white.opacity(0.14) : Color.white.opacity(0.06))
                )
                .overlay(
                    Capsule().stroke(
                        isActive ? settings.accent.opacity(0.6) : Color.white.opacity(0.1),
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)

            if store.sessions.count > 1 {
                Button {
                    store.close(s.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help(tr("term.close"))
            }
        }
    }
}
#endif
