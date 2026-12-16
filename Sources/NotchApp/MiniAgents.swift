#if os(macOS)
import Combine
import NotchCore
import SwiftUI

/// Aviso para abrir la pestaña de agentes (la píldora clicable la usa).
extension Notification.Name {
    static let notchShowAgents = Notification.Name("notchShowAgents")
}

// MARK: - Apartado Agentes: respuestas en un sitio especial.
//
// La pestaña se lee como un parte de instrumento: cabecera con el
// control de calma, tres contadores de estado, y después los bloques
// en orden de urgencia (te esperan → trabajando → conversaciones →
// subagentes → recientes). Cada bloque es UN módulo con filetes, no
// una pila de cajas: así la lista larga de agentes no parece una
// tormenta de tarjetas.
//
// Calma: el botón de la campana pausa los avisos de agentes una hora
// (y se puede reanudar con el mismo botón). En Ajustes → Avisos hay
// presets de pausa y un enfriamiento entre avisos del mismo agente.

struct AgentsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var settings = NotchSettings.shared
    /// Sesiones de OpenCode: principales (tuyas) vs. subagentes.
    @ObservedObject private var oc = OpenCodeFeed.shared
    @State private var replyText: [String: String] = [:]
    /// Pestaña de subagentes plegada de entrada: es la lista más larga
    /// y la que menos se consulta; abrirla es una decisión, no la norma.
    @State private var foldSubs = true
    private let ocTick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var waiting: [AgentSession] { store.sessions.filter { $0.status == .waiting } }
    private var working: [AgentSession] { store.sessions.filter { $0.status == .working } }
    private var recent: [AgentSession] {
        store.sessions.filter { $0.status != .waiting && $0.status != .working }.prefix(4).map(\.self)
    }

    /// Conversaciones principales de OpenCode (parent_id IS NULL).
    private var ocMain: [OpenCodeSession] { oc.principals() }
    /// Últimos subagentes: agrupados por la conversación que los lanzó.
    private var ocSubs: [OpenCodeSession] { oc.recentSubs(max: 6) }
    private var ocGroups: [(parent: OpenCodeSession, subs: [OpenCodeSession])] {
        var out: [(parent: OpenCodeSession, subs: [OpenCodeSession])] = []
        var seen = Set<String>()
        for s in ocSubs {
            guard let pid = s.parent, seen.insert(pid).inserted else { continue }
            let kids = ocSubs.filter { $0.parent == pid }
            // Si la principal no está en la ventana leída, se titula
            // con el id corto: no se pierde el grupo.
            let parent = oc.parent(of: pid) ?? OpenCodeSession(
                id: pid, parent: nil, agent: "",
                title: tr("agents.ocParentUnk"), directory: "",
                updated: kids.first?.updated ?? Date(), tokensOut: 0)
            out.append((parent, kids))
        }
        return out
    }
    private var ocSubTotal: Int { ocSubs.count }
    private var isEmpty: Bool {
        waiting.isEmpty && working.isEmpty && recent.isEmpty
            && ocMain.isEmpty && ocSubs.isEmpty
    }
    /// Hay algo vivo que merece los contadores (los recientes solos no).
    private var hasLive: Bool {
        !waiting.isEmpty || !working.isEmpty || !ocMain.isEmpty || !ocSubs.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if isEmpty {
                emptyState
            } else {
                if hasLive { metrics }
                if !waiting.isEmpty {
                    block(tr("agents.need"), icon: "hand.raised.fill",
                          count: waiting.count) {
                        ForEach(waiting, id: \.sessionID) { s in
                            waitingCard(s)
                        }
                    }
                }
                if !working.isEmpty {
                    block(tr("agents.working"), icon: "arrow.triangle.2.circlepath",
                          count: working.count) {
                        module {
                            ForEach(Array(working.enumerated()),
                                    id: \.element.sessionID) { i, s in
                                if i > 0 { rowDivider }
                                loadingRow(s)
                            }
                        }
                    }
                }
                // OpenCode: primero TUS conversaciones, luego sus
                // subagentes, en bloques separados (son cosas distintas).
                if !ocMain.isEmpty {
                    block(tr("agents.ocMain"), icon: "square.stack.3d.up.fill",
                          count: ocMain.count) {
                        module {
                            ForEach(Array(ocMain.enumerated()), id: \.element.id) { i, s in
                                if i > 0 { rowDivider }
                                principalRow(s)
                            }
                        }
                    }
                }
                if !ocGroups.isEmpty {
                    subsBlock
                }
                if !recent.isEmpty {
                    block(tr("agents.recent"), icon: "clock.arrow.circlepath",
                          count: recent.count) {
                        module {
                            ForEach(Array(recent.enumerated()),
                                    id: \.element.sessionID) { i, s in
                                if i > 0 { rowDivider }
                                recentRow(s)
                            }
                        }
                    }
                }
            }
        }
        .padding(8)
        .onAppear { oc.refresh() }
        .onReceive(ocTick) { _ in oc.refresh() }
    }

    // MARK: - Cabecera y contadores

    /// Cabecera del parte: título mono + control de calma. El chip de
    /// calma dice hasta cuándo dura la pausa (o invita a activarla), así
    /// que no hace falta otro aviso: el estado se lee donde se toca.
    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 16)
                Text(tr("agents.title").uppercased())
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.ink2)
                    .kerning(1.2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                calmChip
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }

    private var calmChip: some View {
        let quiet = settings.agentQuiet
        return Button {
            withAnimation(.snappy(duration: 0.18)) {
                if quiet {
                    settings.resumeAgentNotices()
                } else {
                    settings.pauseAgentNotices(for: 3600)
                }
            }
            fputs("NOTCH-CALM quiet=\(settings.agentQuiet) until=\(settings.agentQuietUntil)\n", stderr)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: quiet ? "bell.fill" : "bell.slash")
                    .font(.system(size: 8.5, weight: .bold))
                Text(quiet ? tr("agents.resumeAt", quietUntilLabel)
                      : tr("agents.calm"))
                    .font(Theme.label(8.5))
                    .kerning(0.7)
                    .monospacedDigit()
            }
            .foregroundStyle(quiet ? settings.accent : Theme.ink3)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(quiet ? settings.accent.opacity(0.12) : Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(quiet ? settings.accent.opacity(0.45)
                                  : Theme.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(quiet ? tr("agents.resume") : tr("agents.calmHelp"))
    }

    private var quietUntilLabel: String {
        NotchDateFmt.hourMinute.string(
            from: Date(timeIntervalSince1970: settings.agentQuietUntil))
    }

    /// Tres lecturas del parte: en marcha, te esperan, subagentes.
    /// El número manda; la etiqueta solo lo nombra.
    private var metrics: some View {
        HStack(spacing: 6) {
            metric(tr("agents.metricWorking"), working.count,
                   tint: Color(hex: "4C8FD8"))
            metric(tr("agents.metricWaiting"), waiting.count,
                   tint: settings.accent)
            metric(tr("agents.metricSubs"), ocSubTotal,
                   tint: Color(hex: "A06CD5"))
        }
    }

    private func metric(_ label: String, _ value: Int, tint: Color) -> some View {
        let hot = value > 0
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: "\(value)")
                .font(.notchMono(15))
                .foregroundStyle(hot ? tint : Theme.ink3)
                .monospacedDigit()
            Text(label.uppercased())
                .font(Theme.label(7.5))
                .kerning(0.8)
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(hot ? tint.opacity(0.28) : Theme.hairline,
                              lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue("\(value)")
    }

    /// Estado vacío: una línea de instrumento apagado, sin tarjeta.
    private var emptyState: some View {
        VStack(spacing: 7) {
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(Theme.ink3)
            Text(tr("agents.empty"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink2)
            Text(tr("agents.emptySub"))
                .font(Theme.label(9))
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    // MARK: - Bloques y módulos

    /// Bloque: etiqueta con contador y contenido debajo.
    private func block<Content: View>(_ title: String, icon: String,
                                      count: Int? = nil,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            NotchTag(icon: icon, text: title,
                     trailing: count.map(String.init))
            content()
        }
    }

    /// Contenedor de filas: un solo módulo con filetes internos.
    private func module<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .padding(.leading, 30)
    }

    // MARK: - Subagentes

    /// Subagentes plegados por defecto: la cabecera dice cuántos son y
    /// cuántos grupos; abrir muestra un módulo con un subtítulo por
    /// conversación principal. Nada de una lista infinita al entrar.
    private var subsBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.18)) { foldSubs.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(hex: "A06CD5"))
                        .frame(width: 16)
                    Text(tr("agents.ocSubs", ocSubTotal).uppercased())
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.ink2)
                        .kerning(1.2)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(verbatim: "\(ocGroups.count)")
                        .font(Theme.label(10))
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(foldSubs ? 0 : 90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tr("agents.ocHelp"))
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if !foldSubs {
                module {
                    ForEach(Array(ocGroups.enumerated()), id: \.element.parent.id) { gi, g in
                        if gi > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                        Text(g.parent.title)
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.top, 7)
                            .padding(.bottom, 3)
                        ForEach(g.subs.prefix(5), id: \.id) { sub in
                            subRow(sub)
                        }
                        if g.subs.count > 5 {
                            Text(verbatim: "+\(g.subs.count - 5)")
                                .font(Theme.label(9))
                                .foregroundStyle(Theme.ink3)
                                .padding(.leading, 32)
                                .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - OpenCode: principal vs. subagente

    /// Conversación principal: título, tipo (build/plan), proyecto,
    /// tokens y cuándo se tocó por última vez. Fila de módulo, no caja.
    private func principalRow(_ s: OpenCodeSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Circle().fill(settings.accent).frame(width: 7, height: 7)
                Text(s.title.isEmpty ? "—" : s.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(ago(s.updated))
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.ink3)
                    .monospacedDigit()
            }
            HStack(spacing: 5) {
                typeChip(s.agent, tint: settings.accent)
                if !s.project.isEmpty {
                    Text(s.project)
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                }
                Spacer()
                if s.tokensOut > 0 {
                    Text(verbatim: "\(tokLabel(s.tokensOut)) tok")
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    /// Subagente: indentado, con su tipo (general/explore/…) y a quién
    /// sirve (el título de la principal, en la cabecera del grupo).
    private func subRow(_ s: OpenCodeSession) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color(hex: "A06CD5").opacity(0.9))
                .frame(width: 12)
            typeChip(s.agent, tint: Color(hex: "A06CD5"))
            Text(s.title.isEmpty ? "—" : s.title)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(ago(s.updated))
                .font(Theme.label(9))
                .foregroundStyle(Theme.ink3)
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    /// Chip del tipo de sesión (el nombre propio del agente: build,
    /// plan, general, explore…): no se traduce porque es su ID.
    private func typeChip(_ name: String, tint: Color) -> some View {
        Text(name.isEmpty ? "—" : name)
            .font(Theme.label(9))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.15)))
    }

    // MARK: - Tiempos y textos

    /// "ahora" / "hace 3 min" / "hace 2 h" / "hace 4 d".
    private func ago(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date).rounded())
        if s < 60 { return tr("agents.agoNow") }
        if s < 3600 { return tr("agents.agoMin", s / 60) }
        if s < 86_400 { return tr("agents.agoH", s / 3600) }
        return tr("agents.agoDay", s / 86_400)
    }

    /// Tokens de salida en formato corto (1,3M / 470k / 812).
    private func tokLabel(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1000 { return "\(n / 1000)k" }
        return "\(n)"
    }

    /// Ruta de la sesión con `~` en casa: el detalle en crudo ocupaba
    /// la fila entera con `/Users/usuario/…`.
    private func shortPath(_ raw: String?) -> String? {
        guard let p = raw, !p.isEmpty else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if p.hasPrefix(home) { return "~" + p.dropFirst(home.count) }
        return p
    }

    // MARK: - Tarjeta expandida con pregunta y respuestas

    private func waitingCard(_ s: AgentSession) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(Color(hex: s.agent.notchColorHex)).frame(width: 8, height: 8)
                Text("\(s.agent.displayName) \(tr("waiting.needs"))")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.ink)
                Spacer()
                HStack(spacing: 3) {
                    Circle().fill(settings.accent).frame(width: 6, height: 6)
                    Text(tr("waiting.tag"))
                        .font(Theme.label(10))
                        .foregroundStyle(settings.accent)
                }
            }
            if let q = s.detail, !q.isEmpty {
                Text(q)
                    .font(.callout)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
            }
            HStack(spacing: 6) {
                Button(tr("waiting.allow")) { ReplyService.shared.allow(session: s) }
                    .buttonStyle(NotchPrimaryButton(size: .small, color: settings.accent))
                NotchTextField(
                    placeholder: tr("waiting.replyPh"),
                    text: Binding(
                        get: { replyText[s.sessionID] ?? "" },
                        set: { replyText[s.sessionID] = $0 }
                    ),
                    color: settings.accent,
                    font: .notchMono(11),
                    onCommit: { sendReply(s) }
                )
                Button(tr("waiting.send")) { sendReply(s) }
                    .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                    .disabled((replyText[s.sessionID] ?? "").isEmpty)
                Button(tr("waiting.open")) { ReplyService.shared.open(session: s) }
                    .buttonStyle(NotchGhostButton(size: .small))
            }
            // Sin accesibilidad el Allow/Enviar solo copia y abre la app:
            // sin esta línea parece que el botón no hace nada.
            if !ReplyService.shared.isTrusted {
                Text(tr("waiting.pasteHint"))
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .stroke(settings.accent.opacity(0.45), lineWidth: 1.2)
        )
    }

    // MARK: - Fila cargando (trabajando ahora mismo)

    private func loadingRow(_ s: AgentSession) -> some View {
        let dot = agentColor(for: s.agent.displayName, default: settings.accent)
        return HStack(spacing: 8) {
            ZStack {
                Circle().fill(dot).frame(width: 8, height: 8)
                Circle().fill(dot.opacity(0.3)).frame(width: 16, height: 16)
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.agent.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                // Detalle con `~` en casa + cuándo: en crudo, la ruta
                // absoluta ocupaba la fila entera.
                Text({
                    var parts: [String] = []
                    if let d = shortPath(s.detail) { parts.append(d) }
                    if let t = s.lastActivity { parts.append(ago(t)) }
                    return parts.isEmpty ? statusText(s.status) : parts.joined(separator: " · ")
                }())
                    .font(.caption2)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let cpu = s.cpuPercent {
                Text(verbatim: "\(Int(cpu.rounded()))%")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.ink3)
                    .monospacedDigit()
            }
            ProgressView()
                .progressViewStyle(.circular)
                .scaleEffect(0.55)
                .frame(width: 16, height: 16)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Recientes (terminados / caídos / quietos)

    private func recentRow(_ s: AgentSession) -> some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor(s.status)).frame(width: 7, height: 7)
                .frame(width: 20)
            Text(s.agent.displayName)
                .font(.system(size: 11))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
            Spacer()
            if let t = s.lastActivity {
                Text(ago(t))
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.ink3)
                    .monospacedDigit()
            }
            Text(statusText(s.status))
                .font(Theme.label(9))
                .foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .opacity(0.9)
    }

    private func statusText(_ st: AgentStatus) -> String {
        switch st {
        case .done: return tr("agents.stDone")
        case .idle: return tr("agents.stIdle")
        case .crashed: return tr("agents.stCrashed")
        default: return st.rawValue
        }
    }

    private func statusColor(_ st: AgentStatus) -> Color {
        switch st {
        case .working: return Color.green
        case .waiting: return settings.accent
        case .done: return Color(hex: "2F9E6E")
        default: return Theme.ink3
        }
    }

    private func sendReply(_ s: AgentSession) {
        let t = (replyText[s.sessionID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        ReplyService.shared.reply(session: s, text: t)
        replyText[s.sessionID] = ""
    }
}
#endif
