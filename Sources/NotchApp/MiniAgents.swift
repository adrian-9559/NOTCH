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
// Mientras los agentes trabajan se ven en una lista cargando; el que
// tiene una pregunta sale expandido con la pregunta y las respuestas
// (Permitir / escribir / Abrir). La píldora "te necesita" abre el notch
// directamente aquí.

struct AgentsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var settings = NotchSettings.shared
    /// Sesiones de OpenCode: principales (tuyas) vs. subagentes.
    @ObservedObject private var oc = OpenCodeFeed.shared
    @State private var replyText: [String: String] = [:]
    /// Pestaña de subagentes plegada (su lista es la más larga).
    @State private var foldSubs = false
    private let ocTick = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var waiting: [AgentSession] { store.sessions.filter { $0.status == .waiting } }
    private var working: [AgentSession] { store.sessions.filter { $0.status == .working } }
    private var recent: [AgentSession] {
        store.sessions.filter { $0.status != .waiting && $0.status != .working }.prefix(6).map(\.self)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                NotchTag(icon: "sparkles", text: tr("agents.title"), color: settings.accent)
                if !store.active.isEmpty {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text(tr("agents.live", store.active.count))
                            .font(.notchMono(10))
                            .foregroundStyle(Color.green)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.12)))
                }
                if !ocMain.isEmpty || !ocSubs.isEmpty {
                    // Principal(es) y subagentes, en SU chip: es la
                    // separación que pediste, visible de un vistazo.
                    HStack(spacing: 4) {
                        if !ocMain.isEmpty {
                            Text(verbatim: "\(ocMain.count)")
                                .font(.notchMono(10)).foregroundStyle(settings.accent).monospacedDigit()
                            Image(systemName: "person.fill")
                                .font(.system(size: 7)).foregroundStyle(settings.accent)
                        }
                        if !ocMain.isEmpty && !ocSubs.isEmpty {
                            Text(verbatim: "·")
                                .font(.notchMono(10)).foregroundStyle(Color.white.opacity(0.3))
                        }
                        if !ocSubs.isEmpty {
                            Text(verbatim: "\(ocSubTotal)")
                                .font(.notchMono(10)).foregroundStyle(Color(hex: "A06CD5")).monospacedDigit()
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 7)).foregroundStyle(Color(hex: "A06CD5"))
                        }
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
                    .help(tr("agents.ocHelp"))
                }
            }
            if waiting.isEmpty && working.isEmpty && recent.isEmpty && ocMain.isEmpty && ocSubs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("agents.empty"))
                        .font(.callout).foregroundStyle(.white.opacity(0.85))
                    Text(tr("agents.emptySub"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.04)))
            }
            if !waiting.isEmpty {
                NotchTag(icon: "hand.raised.fill", text: tr("agents.need"), color: settings.accent)
                ForEach(waiting, id: \.sessionID) { s in
                    waitingCard(s)
                }
            }
            if !working.isEmpty {
                NotchTag(icon: "arrow.triangle.2.circlepath", text: tr("agents.working"),
                         color: Color(hex: "4C8FD8"))
                ForEach(working, id: \.sessionID) { s in
                    loadingRow(s)
                }
            }
            // OpenCode: primero TUS conversaciones, luego sus
            // subagentes, en bloques separados (son cosas distintas).
            if !ocMain.isEmpty {
                NotchTag(icon: "square.stack.3d.up.fill", text: tr("agents.ocMain"),
                         color: settings.accent)
                ForEach(ocMain) { s in principalRow(s) }
            }
            if !ocGroups.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { foldSubs.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color(hex: "A06CD5"))
                            .frame(width: 18, height: 18)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color(hex: "A06CD5").opacity(0.16))
                            )
                        Text(tr("agents.ocSubs", ocSubTotal).uppercased())
                            .font(.notchMono(10))
                            .foregroundStyle(Color.white.opacity(0.6))
                            .kerning(1.2)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.4))
                            .rotationEffect(.degrees(foldSubs ? 0 : 90))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !foldSubs {
                    ForEach(ocGroups, id: \.parent.id) { g in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(g.parent.title)
                                .font(.notchMono(9))
                                .foregroundStyle(Color.white.opacity(0.38))
                                .lineLimit(1)
                                .padding(.leading, 14)
                            ForEach(g.subs.prefix(5), id: \.id) { sub in subRow(sub) }
                            if g.subs.count > 5 {
                                Text(verbatim: "+\(g.subs.count - 5)")
                                    .font(.notchMono(9))
                                    .foregroundStyle(Color.white.opacity(0.35))
                                    .padding(.leading, 26)
                            }
                        }
                    }
                }
            }
            if !recent.isEmpty {
                NotchTag(icon: "clock.arrow.circlepath", text: tr("agents.recent"),
                         color: Color.white.opacity(0.55))
                ForEach(recent, id: \.sessionID) { s in
                    recentRow(s)
                }
            }
        }
        .padding(8)
        .onAppear { oc.refresh() }
        .onReceive(ocTick) { _ in oc.refresh() }
    }

    // MARK: - OpenCode: principal vs. subagente

    /// Conversación principal: título, tipo (build/plan), proyecto,
    /// tokens y cuándo se tocó por última vez.
    private func principalRow(_ s: OpenCodeSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(settings.accent).frame(width: 7, height: 7)
                Text(s.title.isEmpty ? "—" : s.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(ago(s.updated))
                    .font(.notchMono(9))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .monospacedDigit()
            }
            HStack(spacing: 5) {
                typeChip(s.agent, tint: settings.accent)
                if !s.project.isEmpty {
                    Text(s.project)
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .lineLimit(1)
                }
                Spacer()
                if s.tokensOut > 0 {
                    Text(verbatim: "\(tokLabel(s.tokensOut)) tok")
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.35))
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .stroke(settings.accent.opacity(0.22), lineWidth: 1))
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
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(ago(s.updated))
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.35))
                .monospacedDigit()
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.03)))
    }

    /// Chip del tipo de sesión (el nombre propio del agente: build,
    /// plan, general, explore…): no se traduce porque es su ID.
    private func typeChip(_ name: String, tint: Color) -> some View {
        Text(name.isEmpty ? "—" : name)
            .font(.notchMono(9))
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
                    .font(.notchMono(12))
                    .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 3) {
                    Circle().fill(settings.accent).frame(width: 6, height: 6)
                    Text(tr("waiting.tag"))
                        .font(.notchMono(10))
                        .foregroundStyle(settings.accent)
                }
            }
            if let q = s.detail, !q.isEmpty {
                Text(q)
                    .font(.callout)
                    .foregroundStyle(Color.white.opacity(0.9))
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
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(settings.accent.opacity(0.5), lineWidth: 1.2)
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
            VStack(alignment: .leading, spacing: 1) {
                Text(s.agent.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.9))
                // Detalle con `~` en casa + cuándo: en crudo, la ruta
                // absoluta ocupaba la fila entera.
                Text({
                    var parts: [String] = []
                    if let d = shortPath(s.detail) { parts.append(d) }
                    if let t = s.lastActivity { parts.append(ago(t)) }
                    return parts.isEmpty ? statusText(s.status) : parts.joined(separator: " · ")
                }())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let cpu = s.cpuPercent {
                Text(verbatim: "\(Int(cpu.rounded()))%")
                    .font(.notchMono(10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ProgressView()
                .progressViewStyle(.circular)
                .scaleEffect(0.6)
                .frame(width: 16, height: 16)
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.white.opacity(0.07), lineWidth: 1))
    }

    // MARK: - Recientes (terminados / caídos / quietos)

    private func recentRow(_ s: AgentSession) -> some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor(s.status)).frame(width: 7, height: 7)
            Text(s.agent.displayName)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            Spacer()
            if let t = s.lastActivity {
                Text(ago(t))
                    .font(.notchMono(9))
                    .foregroundStyle(Color.white.opacity(0.35))
                    .monospacedDigit()
            }
            Text(statusText(s.status))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.03)))
        .opacity(0.85)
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
        default: return Color.white.opacity(0.3)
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
