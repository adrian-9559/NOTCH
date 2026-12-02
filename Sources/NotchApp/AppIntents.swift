#if os(macOS)
import AppIntents
import Foundation

// MARK: - App Intents (Atajos de macOS / Shortcuts)

struct ToggleExamModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Alternar modo examen"
    static var description = IntentDescription("Activa o desactiva el modo examen de NOTCH.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ExamMode.shared.toggle()
        let on = ExamMode.shared.active
        return .result(dialog: on ? "Modo examen activado" : "Modo examen desactivado")
    }
}

struct StartPauseTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Iniciar o pausar temporizador"
    static var description = IntentDescription("Inicia, pausa o reanuda el temporizador de foco de NOTCH.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let t = NotchContext.shared.focusTimer
        if !t.running { t.start(); return .result(dialog: "Temporizador iniciado") }
        if t.paused { t.resume(); return .result(dialog: "Temporizador reanudado") }
        t.pause(); return .result(dialog: "Temporizador pausado")
    }
}

struct ToggleAwakeIntent: AppIntent {
    static var title: LocalizedStringResource = "Alternar mantener despierto"
    static var description = IntentDescription("Activa o desactiva mantener despierto en NOTCH.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let a = NotchContext.shared.awake
        if a.active { a.stop(); return .result(dialog: "Mantener despierto desactivado") }
        a.set("forever")
        return .result(dialog: "Mantener despierto activado")
    }
}

struct OpenNotchPanelIntent: AppIntent {
    static var title: LocalizedStringResource = "Abrir panel de NOTCH"
    static var description = IntentDescription("Muestra el panel de NOTCH.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .notchOpenPanel, object: nil)
        return .result()
    }
}

struct GetAgentStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Estado de agentes en NOTCH"
    static var description = IntentDescription("Devuelve cuántos agentes están activos o esperando en NOTCH.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = NotchContext.shared.store
        let active = store?.active.count ?? 0
        let waiting = store?.waiting.count ?? 0
        if active == 0 && waiting == 0 {
            return .result(dialog: "No hay agentes activos.")
        }
        return .result(dialog: "Agentes: \(active) activos, \(waiting) esperando respuesta.")
    }
}

struct NotchAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleExamModeIntent(),
            phrases: [
                "Alternar modo examen en \(.applicationName)",
                "Activar modo examen en \(.applicationName)",
                "Toggle exam mode in \(.applicationName)"
            ],
            shortTitle: "Modo examen",
            systemImageName: "moon.fill"
        )
        AppShortcut(
            intent: StartPauseTimerIntent(),
            phrases: [
                "Iniciar temporizador en \(.applicationName)",
                "Pausar temporizador en \(.applicationName)",
                "Start timer in \(.applicationName)"
            ],
            shortTitle: "Temporizador",
            systemImageName: "timer"
        )
        AppShortcut(
            intent: ToggleAwakeIntent(),
            phrases: [
                "Mantener despierto en \(.applicationName)",
                "Toggle keep awake in \(.applicationName)"
            ],
            shortTitle: "Mantener despierto",
            systemImageName: "sun.max.fill"
        )
    }
}
#endif
