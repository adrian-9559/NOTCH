#if os(macOS)
import AppKit
import Combine
import SwiftUI

/// Estado de la píldora de mensajes: app + texto, con ocultado
/// automático (misma semántica que el aviso de canción).
final class MsgToastState: ObservableObject {
    @Published var visible = false
    @Published var app = "WhatsApp"
    @Published var tint = "25D366"
    @Published var icon = "bubble.left.fill"
    @Published var text = ""
    /// Notificación desplegada con el botón ⌄: texto completo.
    @Published var expanded = false
    private var hideWork: DispatchWorkItem?
    private var snoozeWork: DispatchWorkItem?
    private var gen = 0
    var isBlocked: (() -> Bool)?

    func announce(app: String, tint: String, icon: String, text: String) {
        // Modo examen: sin píldora (queda registrada para revisarla al salir).
        guard !ExamMode.shared.shouldMute("\(app): \(text)") else { return }
        guard isBlocked?() != true else { return }
        snoozeWork?.cancel()
        gen += 1
        let g = gen
        hideWork?.cancel()
        self.app = app
        self.tint = tint
        self.icon = icon
        self.text = text
        expanded = false
        visible = true
        fputs("NOTCH-MSG \(app): \(text.prefix(80))\n", stderr)
        let secs = NotchSettings.shared.agentToastSeconds
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.gen == g else { return }
            withAnimation(.snappy(duration: 0.35)) { self.visible = false }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
    }

    /// Al desplegar se da tiempo a leer: se reprograma el ocultado.
    /// Al plegar se mantiene lo que haya (la píldora ya se irá sola).
    func setExpanded(_ e: Bool) {
        expanded = e
        guard e, visible else { return }
        gen += 1
        let g = gen
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.gen == g else { return }
            withAnimation(.snappy(duration: 0.35)) { self.visible = false }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: w)
    }

    /// Posponer: oculta y vuelve a mostrar tras `seconds`.
    func snooze(_ seconds: TimeInterval) {
        let a = app, t = tint, i = icon, tx = text
        hideNow()
        snoozeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.announce(app: a, tint: t, icon: i, text: tx)
        }
        snoozeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func hideNow() {
        gen += 1
        hideWork?.cancel()
        visible = false
        expanded = false
    }
}

/// Ventana de la píldora de mensajes (por pantalla con notch).
final class MsgToastController {
    let state = MsgToastState()
    private var panels: [NSPanel] = []
    private var cancellables = Set<AnyCancellable>()
    var isPanelVisible: (() -> Bool)?
    var isBlocked: (() -> Bool)?
    private var retryGen = 0

    /// Lanza la píldora si no hay otra ocupando el notch.
    func show(app: String, tint: String, icon: String, text: String) {
        guard isPanelVisible?() != true else { return }
        retryGen += 1
        let gen = retryGen
        announceWhenFree(gen: gen, attempt: 0,
                         app: app, tint: tint, icon: icon, text: text)
    }

    private func announceWhenFree(gen: Int, attempt: Int, app: String,
                                  tint: String, icon: String, text: String) {
        guard gen == retryGen, attempt < 3 else {
            if gen == retryGen {
                state.announce(app: app, tint: tint, icon: icon, text: text)
            }
            return
        }
        if isBlocked?() == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.announceWhenFree(gen: gen, attempt: attempt + 1,
                                       app: app, tint: tint, icon: icon, text: text)
            }
            return
        }
        state.announce(app: app, tint: tint, icon: icon, text: text)
    }

    func rebuild(notches: [ScreenNotch]) {
        state.isBlocked = { [weak self] in
            self?.isPanelVisible?() == true || self?.isBlocked?() == true
        }
        // Ojo: antes este panel nacía con `alphaValue = 0` y nadie lo
        // subía, así que la píldora de mensajes nunca se veía. La
        // fábrica lo deja en 1 y la vista ya oculta su contenido.
        //
        // Altura extra (340×150 en vez de 340×64): la píldora puede
        // desplegar la notificación completa. Al colapsar solo se usa
        // la banda de arriba; el resto queda transparente.
        rebuildToastPanels(&panels, notches: notches, tag: "MSGTOAST",
                           size: NSSize(width: 340, height: 150)) { frame in
            let p = makeToastPanel(frame: frame)
            p.contentView = NSHostingView(rootView: MsgToastView(state: state) { [weak self] secs in
                self?.state.snooze(secs)
            })
            return p
        }
        // El botón de desplegar necesita clics: la fábrica deja la
        // ventana click-through, así que solo se activa mientras la
        // píldora está en pantalla (mismo criterio que espera/aviso).
        cancellables.removeAll()
        state.$visible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.panels.forEach { $0.ignoresMouseEvents = !visible }
            }
            .store(in: &cancellables)
    }

    func hide() { state.hideNow() }
}

/// Píldora de mensajes: mismo material que el resto de avisos (vidrio
/// oscuro + tinte de la app) y con Liquid Glass si está activo.
struct MsgToastView: View {
    @ObservedObject var state: MsgToastState
    var onSnooze: (TimeInterval) -> Void = { _ in }

    var body: some View {
        ToastShell(visible: state.visible) { pill }
    }

    private var pill: some View {
        let tint = Color(hex: state.tint)
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(0.22))
                    .frame(width: 28, height: 28)
                Image(systemName: state.icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(state.app)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                // Plegado: dos líneas como siempre. Desplegado: la
                // notificación entera, con scroll para los mensajes
                // largos (no se corta nada).
                if state.expanded {
                    ScrollView {
                        Text(state.text)
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(height: 88)
                } else {
                    Text(state.text)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            ToastSnoozeButton(tint: .white) { onSnooze($0) }
            // Desplegar/plegar la notificación completa.
            Button {
                state.setExpanded(!state.expanded)
            } label: {
                Image(systemName: state.expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .help(tr("msg.expand"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // Liquid Glass: vidrio REAL de Apple (como el panel);
            // sin él, el material fino de siempre.
            if NotchSettings.shared.liquidGlass {
                AppleGlassBase(radius: 14)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(NotchSettings.shared.liquidGlass ? 0.45 : 0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(tint.opacity(0.16))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .liquidGlass(NotchSettings.shared.liquidGlass, radius: 14)
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
    }
}
#endif
