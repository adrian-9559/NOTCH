#if os(macOS)
import AppKit
import Combine
import NotchCore
import SwiftUI

// MARK: - Aviso de tarea terminada (como el de música).
//
// Cuando un agente acaba, sale del notch una píldora con su color,
// qué ha terminado y un ✓. Se oculta sola. Solo luz, sin clics.

/// Aviso estilo Lumio: sale del notch con el color del agente.
struct AgentToastView: View {
    @ObservedObject var state: AgentToastState
    var onSnooze: (TimeInterval) -> Void = { _ in }

    var body: some View {
        ToastShell(visible: state.visible) { pill }
    }

    private var pill: some View {
        // El negro puro (OpenCode) no se ve: círculo claro con ✓ oscuro.
        let dark = isDarkHex(state.colorHex)
        return HStack(spacing: 10) {
            // Avatar tipo app (cuadrado redondeado) con ✓.
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(dark ? Color.white.opacity(0.9) : (state.colorHex.map { Color(hex: $0) } ?? Color.gray))
                    .frame(width: 30, height: 30)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(dark ? Color.black : Color.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    // Hora del mensaje, como en las notificaciones.
                    Text(state.time)
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .monospacedDigit()
                }
                Text(state.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            ToastSnoozeButton(tint: .white) { onSnooze($0) }
        }
        .padding(.horizontal, 12)
        .frame(width: 340, height: 64)
        .background(toastGlass)
        .liquidGlass(NotchSettings.shared.liquidGlass, radius: 18)
    }

    /// Vidrio de la píldora, lavado con el color del agente.
    private var toastGlass: some View {
        ToastGlass(tint: state.colorHex.map { Color(hex: $0) })
    }
}

/// Hex casi negro (p. ej. OpenCode #000000): necesita círculo claro.
/// Compartida con WaitingToast (misma píldora, otro icono).
func isDarkHex(_ hex: String?) -> Bool {
    guard var h = hex else { return false }
    if h.hasPrefix("#") { h.removeFirst() }
    guard h.count == 6, let v = UInt64(h, radix: 16) else { return false }
    let r = Double((v >> 16) & 0xFF) / 255, g = Double((v >> 8) & 0xFF) / 255, b = Double(v & 0xFF) / 255
    return 0.2126 * r + 0.7152 * g + 0.0722 * b < 0.15
}

/// Estado del aviso: visible + ocultado automático (con generación para
/// que un aviso nuevo reinicie el temporizador).
final class AgentToastState: ObservableObject {
    @Published var visible = false
    @Published var title = ""
    @Published var subtitle = ""
    @Published var colorHex: String?
    /// Hora del mensaje (estilo notificación), se fija al mostrar.
    @Published var time = ""
    private var hideWork: DispatchWorkItem?
    private var snoozeWork: DispatchWorkItem?
    private var gen = 0
    /// Guard opcional (p. ej. panel abierto): si devuelve true, no se muestra.
    var isBlocked: (() -> Bool)?

    /// Muestra el aviso (reinicia si ya había uno).
    func announce(title: String, subtitle: String, colorHex: String?) {
        // Modo examen: sin píldora (queda registrada para revisarla al salir).
        guard !ExamMode.shared.shouldMute(title) else { return }
        // Calma de agentes: tampoco al reprogramar un pospuesto.
        guard !NotchSettings.shared.agentQuiet else { return }
        guard isBlocked?() != true else { return }
        snoozeWork?.cancel()
        gen += 1
        let g = gen
        hideWork?.cancel()
        self.title = title
        self.subtitle = subtitle
        self.colorHex = colorHex
        self.time = NotchDateFmt.hourMinute.string(from: Date())
        visible = true
        let secs = NotchSettings.shared.agentToastSeconds
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.gen == g else { return }
            withAnimation(.snappy(duration: 0.35)) { self.visible = false }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
    }

    /// Posponer: oculta y vuelve a mostrar tras `seconds`.
    func snooze(_ seconds: TimeInterval) {
        let t = title, s = subtitle, c = colorHex
        hideNow()
        snoozeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.announce(title: t, subtitle: s, colorHex: c)
        }
        snoozeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func hideNow() {
        gen += 1
        hideWork?.cancel()
        visible = false
    }
}

/// Una ventana de aviso por pantalla con notch. Click-through salvo
/// mientras está visible (el botón de posponer necesita clics).
final class AgentToastController {
    let state = AgentToastState()
    private var panels: [NSPanel] = []
    private var cancellables = Set<AnyCancellable>()
    /// Para no pisar el panel principal cuando está abierto.
    var isPanelVisible: (() -> Bool)?

    func rebuild(notches: [ScreenNotch]) {
        state.isBlocked = { [weak self] in self?.isPanelVisible?() == true }
        rebuildToastPanels(&panels, notches: notches, tag: "AGENTTOAST") { frame in
            let p = makeToastPanel(frame: frame)
            p.contentView = NSHostingView(rootView: AgentToastView(state: state) { [weak self] secs in
                self?.state.snooze(secs)
            })
            return p
        }
        cancellables.removeAll()
        state.$visible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.panels.forEach { $0.ignoresMouseEvents = !visible }
            }
            .store(in: &cancellables)
    }

    func show(session: AgentSession) {
        guard NotchSettings.shared.agentToastEnabled else { return }
        guard !NotchSettings.shared.agentQuiet else { return }
        guard isPanelVisible?() != true else { return }
        // El detail de un done es el snapshot (path): acorta ~/.
        var detail = (session.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if detail.hasPrefix(home) { detail = "~" + detail.dropFirst(home.count) }
        state.announce(
            title: tr("toast.done", session.agent.displayName),
            subtitle: detail.isEmpty ? tr("toast.taskDone") : detail,
            colorHex: session.agent.notchColorHex
        )
    }

    /// Aviso agrupado: varios agentes terminaron a la vez (una sola
    /// píldora para toda la petición en vez de una por subagente).
    func showSummary(title: String, subtitle: String) {
        guard NotchSettings.shared.agentToastEnabled else { return }
        guard !NotchSettings.shared.agentQuiet else { return }
        guard isPanelVisible?() != true else { return }
        state.announce(
            title: title,
            subtitle: subtitle,
            colorHex: NotchSettings.shared.accentHex
        )
    }

    func hide() { state.hideNow() }
}
#endif
