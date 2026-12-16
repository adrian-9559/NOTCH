#if os(macOS)
import AppKit
import Combine
import NotchCore
import SwiftUI

// MARK: - Aviso "te necesita" (pregunta de un agente).
//
// Como el aviso de agente pero CLICABLE: sale del notch con el color
// del agente y la pregunta; al tocarla abre el panel en la tarjeta de
// espera (Permitir / escribir / Abrir). Excluyente con los otros avisos.

/// Píldora de pregunta: como la de música, pero se puede pulsar.
struct WaitingToastView: View {
    @ObservedObject var state: WaitingToastState
    var onTap: () -> Void = {}
    var onSnooze: (TimeInterval) -> Void = { _ in }

    var body: some View {
        ToastShell(visible: state.visible) { pill }
    }

    private var pill: some View {
        // El negro puro (OpenCode) no se ve: círculo claro con ? oscuro.
        let dark = isDarkHex(state.colorHex)
        return HStack(spacing: 10) {
            // Avatar tipo app (cuadrado redondeado) con ?.
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(dark ? Color.white.opacity(0.9) : (state.colorHex.map { Color(hex: $0) } ?? Color.gray))
                    .frame(width: 30, height: 30)
                Image(systemName: "questionmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(dark ? Color.black : Color.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(state.time)
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .monospacedDigit()
                }
                Text(state.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(2)
            }
            Spacer(minLength: 2)
            ToastSnoozeButton(tint: .white) { onSnooze($0) }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.5))
        }
        .padding(.horizontal, 12)
        .frame(width: 340, height: 64)
        .background(toastGlass)
        .liquidGlass(NotchSettings.shared.liquidGlass, radius: 18)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture(perform: onTap)
    }

    /// Vidrio de la píldora, lavado con el color del agente que
    /// pregunta.
    private var toastGlass: some View {
        ToastGlass(tint: state.colorHex.map { Color(hex: $0) })
    }
}

/// Estado del aviso: visible + ocultado automático (con generación para
/// que un aviso nuevo reinicie el temporizador).
final class WaitingToastState: ObservableObject {
    @Published var visible = false
    @Published var title = ""
    @Published var subtitle = ""
    @Published var colorHex: String?
    /// Hora del mensaje (estilo notificación), se fija al mostrar.
    @Published var time = ""
    private var hideWork: DispatchWorkItem?
    private var snoozeWork: DispatchWorkItem?
    private var gen = 0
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
        let secs = NotchSettings.shared.waitToastSeconds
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

/// Una ventana de aviso por pantalla con notch que SÍ acepta clics
/// (al revés que las otras dos): pulsar abre el panel para responder.
/// Misma posición y cola que el resto: sale de uno en uno.
final class WaitingToastController {
    let state = WaitingToastState()
    private var panels: [NSPanel] = []
    private var cancellables = Set<AnyCancellable>()
    /// Para no pisar el panel principal cuando está abierto.
    var isPanelVisible: (() -> Bool)?
    /// Al pulsar la píldora: la quita y abre el panel (lo pone NotchUI).
    var onTap: (() -> Void)?
    /// La espera entra en la misma cola que canción y fin de agente.
    var isBlocked: (() -> Bool)?

    func rebuild(notches: [ScreenNotch]) {
        state.isBlocked = { [weak self] in self?.isPanelVisible?() == true }
        // Al revés que los otros avisos: acepta el clic para responder.
        // Solo mientras la píldora está visible (lo sincroniza el sink).
        rebuildToastPanels(&panels, notches: notches, tag: "WAITTOAST") { frame in
            let p = makeToastPanel(frame: frame)
            p.contentView = FirstMouseHostingView(rootView: WaitingToastView(state: state, onTap: { [weak self] in
                self?.onTap?()
            }, onSnooze: { [weak self] secs in
                self?.state.snooze(secs)
            }))
            return p
        }
        // La ventana invisible (aviso oculto) no debe comerse los
        // clics de lo que hay debajo del notch: solo acepta ratón
        // mientras la píldora está en pantalla.
        cancellables.removeAll()
        state.$visible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.panels.forEach { $0.ignoresMouseEvents = !visible }
            }
            .store(in: &cancellables)
    }

    func show(session: AgentSession) {
        guard NotchSettings.shared.waitToastEnabled else { return }
        guard !NotchSettings.shared.agentQuiet else { return }
        guard isPanelVisible?() != true else { return }
        var detail = (session.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty { detail = tr("waiting.tag") }
        state.announce(
            title: tr("toast.needsYou", session.agent.displayName),
            subtitle: detail,
            colorHex: session.agent.notchColorHex
        )
    }

    func hide() { state.hideNow() }
}
#endif
