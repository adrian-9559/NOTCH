#if os(macOS)
import AppKit
import Combine
import NotchCore
import SwiftUI
import UserNotifications

/// Aviso de recordatorio: la tarea vence. Clicable (abre Tareas) y con
/// notificación del sistema si el evento lo pide. Una vez por evento.

// MARK: - Aviso para ir a la pestaña de tareas

extension Notification.Name {
    static let notchShowTasks = Notification.Name("notchShowTasks")
}

/// Píldora de recordatorio: tarea + hora, con el acento.
struct ReminderToastView: View {
    @ObservedObject var state: ReminderToastState
    var onTap: () -> Void = {}
    var onSnooze: (TimeInterval) -> Void = { _ in }

    var body: some View {
        ToastShell(visible: state.visible) { pill }
    }

    private var pill: some View {
        HStack(spacing: 10) {
            // Avatar tipo app (cuadrado redondeado) con campana.
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(NotchSettings.shared.accent)
                    .frame(width: 30, height: 30)
                Image(systemName: "bell.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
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

    /// Vidrio de la píldora, lavado con el acento de la app.
    private var toastGlass: some View {
        ToastGlass(tint: NotchSettings.shared.accent)
    }
}

final class ReminderToastState: ObservableObject {
    @Published var visible = false
    @Published var title = ""
    @Published var subtitle = ""
    /// Hora del mensaje (estilo notificación), se fija al mostrar.
    @Published var time = ""
    private var hideWork: DispatchWorkItem?
    private var snoozeWork: DispatchWorkItem?
    private var gen = 0
    var isBlocked: (() -> Bool)?

    func announce(title: String, subtitle: String) {
        // Modo examen: sin píldora (queda registrada para revisarla al salir).
        guard !ExamMode.shared.shouldMute(title) else { return }
        guard isBlocked?() != true else { return }
        snoozeWork?.cancel()
        gen += 1
        let g = gen
        hideWork?.cancel()
        self.title = title
        self.subtitle = subtitle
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
        let t = title, s = subtitle
        hideNow()
        snoozeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.announce(title: t, subtitle: s)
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

final class ReminderToastController {
    let state = ReminderToastState()
    private var panels: [NSPanel] = []
    private var cancellables = Set<AnyCancellable>()
    var isPanelVisible: (() -> Bool)?
    var onTap: (() -> Void)?
    func rebuild(notches: [ScreenNotch]) {
        state.isBlocked = { [weak self] in self?.isPanelVisible?() == true }
        // Solo intercepta el clic con la píldora visible (lo sincroniza
        // el sink con state.$visible); oculto deja pasar los clics.
        rebuildToastPanels(&panels, notches: notches, tag: "REMINDERTOAST") { frame in
            let p = makeToastPanel(frame: frame)
            p.contentView = FirstMouseHostingView(rootView: ReminderToastView(state: state, onTap: { [weak self] in
                self?.onTap?()
            }, onSnooze: { [weak self] secs in
                self?.state.snooze(secs)
            }))
            return p
        }
        // Ventana invisible (aviso oculto): que deje pasar los clics
        // de lo de debajo; solo intercepta con la píldora visible.
        cancellables.removeAll()
        state.$visible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.panels.forEach { $0.ignoresMouseEvents = !visible }
            }
            .store(in: &cancellables)
    }

    func show(title: String, subtitle: String) {
        guard isPanelVisible?() != true else { return }
        state.announce(title: title, subtitle: subtitle)
    }

    func hide() { state.hideNow() }
}

// MARK: - Planificador (cada 30 s) + sistema

/// Revisa vencimientos y dispara píldora y/o sistema según cada evento.
final class ReminderScheduler {
    private var timer: Timer?

    func start(tasks: TaskStore, fire: @escaping ([AgentTask]) -> Void) {
        stop()
        // Primera pasada a los 10 s (deja arrancar), luego cada 30 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.tick(tasks: tasks, fire: fire)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            // `[weak self]`: sin esto el timer retiene al scheduler y
            // este al timer, y `stop()` ya no podría librarse nunca.
            self?.tick(tasks: tasks, fire: fire)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick(tasks: TaskStore, fire: @escaping ([AgentTask]) -> Void) {
        let due = tasks.dueReminders()
        fputs("NOTCH-DBG reminder-tick n=\(tasks.tasks.count) due=\(due.count)\n", stderr)
        guard !due.isEmpty else { return }
        fire(due)
    }
}

/// Texto del aviso de recordatorio (píldora y sistema comparten).
enum ReminderText {
    static func subtitle(for task: AgentTask) -> String {
        if !task.detail.isEmpty { return task.detail }
        guard let r = task.remindAt else { return "" }
        let f = DateFormatter(); f.locale = .current
        if Calendar.current.isDateInToday(r) {
            f.dateFormat = "HH:mm"
            return tr("task.remind") + " " + f.string(from: r)
        }
        f.dateStyle = .short; f.timeStyle = .short
        return tr("task.remind") + " " + f.string(from: r)
    }
}

/// Notificación del sistema para recordatorios (conTap abre Tareas).
enum ReminderSystem {
    /// Solo con .app empaquetada: el binario suelto de desarrollo no
    /// tiene bundle y UNUserNotificationCenter revienta sin él.
    static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static func send(_ task: AgentTask) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = task.title
            c.body = ReminderText.subtitle(for: task)
            c.sound = .default
            c.userInfo = ["taskID": task.id.uuidString]
            let req = UNNotificationRequest(
                identifier: "notch-reminder-\(task.id.uuidString)",
                content: c, trigger: nil
            )
            center.add(req)
        }
    }
}
#endif
