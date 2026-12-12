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
struct PermWizardView: View {
    @ObservedObject var store: PermWizardStore
    @ObservedObject private var settings = NotchSettings.shared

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
        }
    }
}
#endif
