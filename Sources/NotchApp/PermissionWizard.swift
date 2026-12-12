#if os(macOS)
import AppKit
import ApplicationServices
import Combine
import CoreLocation
import SwiftUI
import UserNotifications

// MARK: - Asistente guiado de permisos

/// Paseo paso a paso por los permisos que NOTCH puede pedir: cada
/// paso dispara el DIÁLOGO DEL SISTEMA (no un enlace a Ajustes) y la
/// guía avanza sola cuando macOS confirma la concesión. Lo omitido
/// queda apagado, sin insistir.
enum PermStep: String, CaseIterable, Identifiable {
    case accessibility, inputMonitoring, calendar, location, notifications
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .accessibility: return "accessibility"
        case .inputMonitoring: return "keyboard.badge.eye"
        case .calendar: return "calendar"
        case .location: return "location.fill"
        case .notifications: return "bell.badge.fill"
        }
    }

    var titleKey: String {
        switch self {
        case .accessibility: return "perm.ax"
        case .inputMonitoring: return "perm.input"
        case .calendar: return "perm.cal"
        case .location: return "perm.loc"
        case .notifications: return "perm.notif"
        }
    }

    var descKey: String {
        switch self {
        case .accessibility: return "perm.axDesc"
        case .inputMonitoring: return "perm.inputDesc"
        case .calendar: return "perm.calDesc"
        case .location: return "perm.locDesc"
        case .notifications: return "perm.notifDesc"
        }
    }

    /// Por qué lo pedimos (texto junto a la simulación).
    var whyKey: String { "perm.why.\(rawValue)" }
}

final class PermWizardStore: ObservableObject {
    @Published var stepIndex = 0
    @Published var done = false
    @Published var granted: [Bool] = Array(repeating: false, count: PermStep.allCases.count)
    @Published var skipped = Set<Int>()
    private var timer: Timer?
    private let loc = LocationService()

    var current: PermStep { PermStep.allCases[min(stepIndex, PermStep.allCases.count - 1)] }

    func start() {
        stepIndex = 0
        done = false
        skipped.removeAll()
        refresh()
        // Salta lo ya concedido: la guía abre en el primer pendiente.
        while stepIndex < PermStep.allCases.count && granted[stepIndex] { stepIndex += 1 }
        if stepIndex >= PermStep.allCases.count { done = true; return }
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// Lee los cinco estados (barato: banderas del sistema) y avanza
    /// solo cuando el paso actual ya está concedido.
    func refresh() {
        var g = granted
        g[0] = AXIsProcessTrusted()
        g[1] = CGPreflightListenEventAccess()
        CalService.shared.refreshStatus()
        g[2] = CalService.shared.auth == .granted
        let ls = loc.permStatus()
        g[3] = (ls == .authorized || ls == .authorizedAlways)
        granted = g
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] s in
            DispatchQueue.main.async {
                guard let self else { return }
                var h = self.granted
                h[4] = (s.authorizationStatus == .authorized)
                self.granted = h
                self.maybeAdvance()
            }
        }
        maybeAdvance()
    }

    private func maybeAdvance() {
        guard !done, stepIndex < PermStep.allCases.count, granted[stepIndex] else { return }
        stepIndex += 1
        fputs("NOTCH-WIZARD paso concedido → \(stepIndex)\n", stderr)
        if stepIndex >= PermStep.allCases.count { done = true; stop() }
    }

    func skip() {
        guard !done else { return }
        skipped.insert(stepIndex)
        fputs("NOTCH-WIZARD omitido paso \(stepIndex)\n", stderr)
        stepIndex += 1
        if stepIndex >= PermStep.allCases.count { done = true; stop() }
    }

    /// Dispara el diálogo NATIVO del paso actual (no abre Ajustes).
    func requestCurrent() {
        let step = current
        fputs("NOTCH-WIZARD solicita \(step.rawValue)\n", stderr)
        switch step {
        case .accessibility:
            // Muestra el aviso del sistema ("...quiere controlar este
            // ordenador") con el botón para abrir Ajustes.
            let o = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(o)
        case .inputMonitoring:
            if #available(macOS 15, *) {
                _ = CGRequestListenEventAccess()
            } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        case .calendar:
            CalService.shared.requestAccess()
        case .location:
            // Al pedirla desde aquí, el parte pasa a seguir al Mac en
            // el siguiente refresco (lo orgánico: aceptar = usarla).
            NotchSettings.shared.useLocation = true
            loc.requestAccess()
        case .notifications:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        // Relee enseguida por si el diálogo devolvió al instante.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refresh() }
    }
}

/// Hoja del asistente: pasos con check, paso actual con Solicitar /
/// Omitir, y cierre al terminar. La presenta Ajustes → Permisos.
/// Siempre se puede cerrar (✕ arriba a la derecha y botón Cerrar al
/// terminar): sin eso la hoja atrapaba al usuario.
struct PermWizardView: View {
    @ObservedObject var store: PermWizardStore
    @ObservedObject private var settings = NotchSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(settings.accent)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(settings.accent.opacity(0.16))
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("perm.wizard"))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    if !store.done {
                        Text(tr("perm.stepOf", min(store.stepIndex + 1, PermStep.allCases.count), PermStep.allCases.count))
                            .font(.notchMono(10))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("set.close"))
            }
            if store.done {
                doneBody
            } else {
                stepsBody
                currentCard
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear { store.start() }
        .onDisappear { store.stop() }
    }

    private var stepsBody: some View {
        VStack(spacing: 2) {
            ForEach(Array(PermStep.allCases.enumerated()), id: \.element.id) { idx, step in
                HStack(spacing: 8) {
                    Image(systemName: store.granted[idx] ? "checkmark.circle.fill"
                        : (idx == store.stepIndex ? "arrow.right.circle.fill" : "circle"))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(store.granted[idx] ? Color(hex: "2FBF71")
                            : (idx == store.stepIndex ? settings.accent : Color.white.opacity(0.25)))
                    Text(tr(step.titleKey))
                        .font(.system(size: 12, weight: idx == store.stepIndex ? .semibold : .regular))
                        .foregroundStyle(idx <= store.stepIndex ? Color.white.opacity(0.9) : Color.white.opacity(0.4))
                    Spacer()
                    if store.skipped.contains(idx) {
                        Text(tr("perm.skipped"))
                            .font(.notchMono(9))
                            .foregroundStyle(Color.white.opacity(0.4))
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(idx == store.stepIndex && !store.done
                            ? settings.accent.opacity(0.12) : Color.white.opacity(0.03))
                )
            }
        }
    }

    private var currentCard: some View {
        let step = store.current
        return VStack(alignment: .leading, spacing: 8) {
            Text(tr(step.titleKey))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Text(tr(step.descKey))
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            // Simulación animada de lo que habilita el permiso.
            PermSimView(step: step, accent: settings.accent)
            // Por qué lo pedimos.
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(settings.accent.opacity(0.9))
                    .padding(.top, 1)
                Text(tr(step.whyKey))
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(settings.accent.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(settings.accent.opacity(0.28), lineWidth: 1)
            )
            HStack(spacing: 8) {
                Button(tr("perm.request")) { store.requestCurrent() }
                    .buttonStyle(NotchPrimaryButton(size: .small, color: settings.accent))
                Button(tr("perm.skip")) { store.skip() }
                    .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                Spacer()
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(settings.accent.opacity(0.35), lineWidth: 1)
        )
    }

    private var doneBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color(hex: "2FBF71"))
                Text(tr("perm.wizardDone"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Text(tr("perm.wizardDoneSub"))
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(tr("perm.done")) { dismiss() }
                    .buttonStyle(NotchPrimaryButton(size: .small, color: settings.accent))
            }
        }
    }
}

// MARK: - Simulaciones animadas por permiso

/// Escena animada que muestra EN LA VENTANA lo que habilita cada
/// permiso (modo simulación, sin tocar nada real): la respuesta que
/// vuela al agente, el doble toque detectado, el evento que entra en
/// la agenda, el clima que sigue al Mac y el aviso que baja del
/// notch. Animaciones en bucle, solo mientras la hoja está abierta.
private struct PermSimView: View {
    var step: PermStep
    var accent: Color
    @State private var go = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.4))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
            sim
                .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .frame(height: 104)
        .onAppear { go = true }
    }

    @ViewBuilder
    private var sim: some View {
        switch step {
        case .accessibility: axSim
        case .inputMonitoring: inputSim
        case .calendar: calSim
        case .location: locSim
        case .notifications: notifSim
        }
    }

    /// Accesibilidad: la respuesta ("sí, continúa") vuela de la
    /// píldora al agente y este reanuda (spinner → check).
    private var axSim: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "$ opencode")
                    .font(.notchMono(8))
                    .foregroundStyle(Color.white.opacity(0.5))
                HStack(spacing: 3) {
                    Image(systemName: go ? "checkmark.circle.fill" : "arrow.clockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(go ? Color(hex: "2FBF71") : .orange)
                        .animation(.easeInOut(duration: 0.4).delay(1.2), value: go)
                    Text(go ? "working…" : "waiting…")
                        .font(.notchMono(8))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: "sí")
                .font(.notchMono(9))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(accent))
                .offset(x: go ? 26 : -26)
                .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: go)
            Image(systemName: "paperplane.fill")
                .font(.system(size: 11))
                .foregroundStyle(accent)
        }
    }

    /// Input Monitoring: la tecla late y la onda del doble toque la
    /// rodea dos veces (K ×2).
    private var inputSim: some View {
        HStack(spacing: 10) {
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(accent.opacity(0.7), lineWidth: 1.5)
                        .frame(width: 30, height: 30)
                        .scaleEffect(go ? 1.7 : 1)
                        .opacity(go ? 0 : 0.8)
                        .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false).delay(Double(i) * 0.6), value: go)
                }
                Text(verbatim: "K")
                    .font(.notchMono(13))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                    )
                    .scaleEffect(go ? 1.08 : 1)
                    .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: go)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "×2  0,35 s")
                    .font(.notchMono(10))
                    .foregroundStyle(accent)
                Text(tr("set.hkGlobalSub"))
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    /// Calendario: los puntos caen en la mini-agenda y la tarea del
    /// día se marca.
    private var calSim: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { i in
                    Circle()
                        .fill(i == 2 || i == 5 ? accent : Color.white.opacity(0.18))
                        .frame(width: 7, height: 7)
                        .scaleEffect(go && (i == 2 || i == 5) ? [1.0, 1.5, 1.0][i % 3] : 1)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true).delay(Double(i) * 0.12), value: go)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: go ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(go ? Color(hex: "2FBF71") : Color.white.opacity(0.4))
                        .animation(.easeInOut(duration: 0.5).delay(0.9), value: go)
                    Text(tr("task.remind"))
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                }
                Text(verbatim: "12:30 · Entrega")
                    .font(.notchMono(8))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            Spacer()
        }
    }

    /// Ubicación: el pin cae con ondas y el parte local aparece.
    private var locSim: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke(accent.opacity(0.7), lineWidth: 1.5)
                    .frame(width: 22, height: 22)
                    .scaleEffect(go ? 2.0 : 1)
                    .opacity(go ? 0 : 0.8)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: go)
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(accent)
                    .offset(y: go ? 0 : -8)
                    .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: go)
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(hex: "F2B33D"))
                    Text(fmtTemp(21.5))
                        .font(.notchMono(13))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .opacity(go ? 1 : 0.25)
                        .animation(.easeInOut(duration: 0.8).delay(0.4), value: go)
                }
                Text(tr("wthr.useLoc"))
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            Spacer()
        }
    }

    /// Notificaciones: la píldora baja del notch con el aviso.
    private var notifSim: some View {
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.9))
                .frame(height: 6)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(accent.opacity(0.9))
                        .frame(width: 26, height: 26)
                    Image(systemName: "bell.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("task.remind"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(verbatim: "⏰ 12:30")
                        .font(.notchMono(9))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .offset(y: go ? 0 : -34)
            .opacity(go ? 1 : 0)
            .animation(.easeInOut(duration: 0.9).delay(0.3).repeatForever(autoreverses: true), value: go)
        }
    }
}
#endif
