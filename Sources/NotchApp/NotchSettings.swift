#if os(macOS)
import NotchCore
import SwiftUI

/// Preferencias persistidas de NOTCH (todo local, sin cuentas).
/// AppDelegate observa `NotchSettings.shared` y reconstruye el panel
/// al cambiar, para que colores/pestañas se apliquen al instante.
final class NotchSettings: ObservableObject {
    static let shared = NotchSettings()

    static let defaultAccent = "A550A7"
    /// IDs de pestaña que la navbar puede mostrar (orden por defecto).
    /// Son IDs estables: el título visible sale de `NotchTab` (idioma).
    static let tabTitles = ["shelf", "focus", "agenda", "launcher", "terminal", "servers", "mac", "tiempo", "activity", "agents", "music", "notes", "tasks"]

    /// Color de acento en hex (#RRGGBB).
    @Published var accentHex: String {
        didSet { save() }
    }
    /// Opacidad del negro del panel (0.55 translúcido … 0.95 casi sólido).
    @Published var panelOpacity: Double {
        didSet { save() }
    }
    /// Orden de las pestañas en la navbar.
    @Published var tabOrder: [String] {
        didSet { save() }
    }
    /// Pestañas desactivadas (ocultas de la navbar).
    @Published var hiddenTabs: [String] {
        didSet { save() }
    }
    /// Píldora al cambiar de canción (aviso estilo Lumio).
    @Published var songToastEnabled: Bool {
        didSet { save() }
    }
    /// Píldora al terminar un agente.
    @Published var agentToastEnabled: Bool {
        didSet { save() }
    }
    /// Píldora clicable al necesitarte un agente (abre el panel).
    @Published var waitToastEnabled: Bool {
        didSet { save() }
    }
    /// Avisos de agentes en pausa hasta este instante (epoch, 0 = al
    /// día). Se pausa desde la pestaña Agentes o desde Ajustes → Avisos.
    @Published var agentQuietUntil: Double {
        didSet { save() }
    }
    /// Enfriamiento entre avisos de fin del MISMO agente (s): un agente
    /// que encadena peticiones cortas no suelta una píldora por cada una.
    @Published var agentCooldownSeconds: Double {
        didSet { save() }
    }
    /// Idioma de NOTCH (es/en/fr/de).
    @Published var langCode: String {
        didSet { save() }
    }
    /// Duración del aviso de canción (s).
    @Published var songToastSeconds: Double {
        didSet { save() }
    }
    /// Duración del aviso de agente (s).
    @Published var agentToastSeconds: Double {
        didSet { save() }
    }
    /// Duración del aviso de espera (s): la pregunta tarda en leerse.
    @Published var waitToastSeconds: Double {
        didSet { save() }
    }
    /// Días de historial guardado.
    @Published var historyDays: Double {
        didSet { save() }
    }
    /// Fuente de música: auto, Music o Spotify.
    @Published var musicSource: String {
        didSet { save() }
    }
    /// Atajo global del portapapeles (configurable en Atajos).
    @Published var clipHotkeyEnabled: Bool {
        didSet { save() }
    }
    /// Tecla del portapapeles: "" = doble ⌘ derecho (legado); si no,
    /// la tecla elegida en Ajustes → Atajos (doble toque).
    @Published var clipHotkeyKey: String {
        didSet { save() }
    }
    /// Nota rápida con ⌥ derecho (abre la pestaña Notas).
    @Published var quickNoteHotkeyEnabled: Bool {
        didSet { save() }
    }
    /// Pegar directo al elegir clip (requiere Accesibilidad).
    @Published var clipAutoPaste: Bool {
        didSet { save() }
    }
    /// Atajos globales configurables: acción -> tecla (doble toque).
    /// "" o ausente = sin asignar. Claves: HotkeyAction.rawValue.
    @Published var globalHotkeys: [String: String] {
        didSet { save() }
    }
    /// Acciones de atajo activadas (acción -> bool). Por defecto true
    /// si hay tecla asignada.
    @Published var globalHotkeysOn: [String: Bool] {
        didSet { save() }
    }
    /// Avisos de recordatorios (píldora y/o sistema según el evento).
    @Published var remindersEnabled: Bool {
        didSet { save() }
    }
    /// Eventos del calendario del sistema en Tareas (requiere permiso).
    @Published var useSystemCalendar: Bool {
        didSet { save() }
    }
    /// Ubicación para el tiempo (con consentimiento).
    @Published var useLocation: Bool {
        didSet { save() }
    }
    /// Clips guardados en memoria.
    @Published var clipMax: Double {
        didSet { save() }
    }
    /// Unidad térmica del clima: "C" o "F" (afecta a todas las
    /// pantallas: héroe, fichas, horas, días y el notch cerrado).
    @Published var tempUnit: String {
        didSet { save() }
    }
    /// Modo «Liquid Glass» al estilo de Apple: brillos especulares y
    /// filos de cristal en el panel y en los ajustes.
    @Published var liquidGlass: Bool {
        didSet { save() }
    }
    /// Píldora en el notch con los mensajes entrantes (WhatsApp/
    /// Telegram), leídos por Accesibilidad.
    @Published var msgToastEnabled: Bool {
        didSet { save() }
    }
    /// Modo examen: silencia avisos, mensajes y recordatorios mientras
    /// dura (ver `ExamMode`). Se guarda para sobrevivir a un reinicio.
    @Published var focusSilence: Bool {
        didSet { save() }
    }
    /// Retardo de apertura al pasar el ratón (s): se suman a los
    /// 0,24 s de histéresis base (ver NotchHoverController).
    @Published var hoverDelay: Double {
        didSet { save() }
    }
    /// Altura máxima del contenido del panel (pt). Por encima, scroll.
    @Published var panelMaxHeight: Double {
        didSet { save() }
    }

    private init() {
        let d = UserDefaults.standard
        var hex = d.string(forKey: "notchAccentHex") ?? Self.defaultAccent
        if hex.hasPrefix("#") { hex.removeFirst() }
        accentHex = hex
        panelOpacity = d.object(forKey: "notchPanelOpacity") as? Double ?? 0.82
        // Normaliza: migra títulos antiguos (español) a IDs, solo títulos
        // conocidos, sin duplicados; los que falten se añaden al final.
        var order = (d.stringArray(forKey: "notchTabOrder") ?? [])
            .map { legacyTabs[$0] ?? $0 }
            .filter { Self.tabTitles.contains($0) }
        var seen = Set<String>()
        order = order.filter { seen.insert($0).inserted }
        for t in Self.tabTitles where !order.contains(t) {
            order.append(t)
        }
        tabOrder = order
        hiddenTabs = (d.stringArray(forKey: "notchHiddenTabs") ?? [])
            .map { legacyTabs[$0] ?? $0 }
            .filter { Self.tabTitles.contains($0) }
        songToastEnabled = d.object(forKey: "notchSongToast") as? Bool ?? true
        agentToastEnabled = d.object(forKey: "notchAgentToast") as? Bool ?? true
        waitToastEnabled = d.object(forKey: "notchWaitToast") as? Bool ?? true
        agentQuietUntil = d.object(forKey: "notchAgentQuietUntil") as? Double ?? 0
        agentCooldownSeconds = d.object(forKey: "notchAgentCooldown") as? Double
            ?? EpisodeJudge.doneCooldown
        langCode = d.string(forKey: "notchLang") ?? NotchLang.system().rawValue
        songToastSeconds = d.object(forKey: "notchSongToastSecs") as? Double ?? 4.5
        agentToastSeconds = d.object(forKey: "notchAgentToastSecs") as? Double ?? 5.0
        waitToastSeconds = d.object(forKey: "notchWaitToastSecs") as? Double ?? 8.0
        historyDays = d.object(forKey: "notchHistoryDays") as? Double ?? 90
        let ms = d.string(forKey: "notchMusicSource") ?? "auto"
        musicSource = ["auto", "Music", "Spotify"].contains(ms) ? ms : "auto"
        let clipOn = d.object(forKey: "notchClipHotkey") as? Bool ?? true
        let clipKey = d.string(forKey: "notchClipHotkeyKey") ?? ""
        clipHotkeyEnabled = clipOn
        clipHotkeyKey = clipKey
        quickNoteHotkeyEnabled = d.object(forKey: "notchQuickNoteHotkey") as? Bool ?? true
        clipAutoPaste = d.object(forKey: "notchClipAutoPaste") as? Bool ?? false
        let hkData = d.data(forKey: "notchGlobalHotkeys")
        var hk = (hkData.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }) ?? [:]
        let hkOnData = d.data(forKey: "notchGlobalHotkeysOn")
        var hkOn = (hkOnData.flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) }) ?? [:]
        // Migración: el atajo de portapapeles legacy pasa al sistema genérico.
        if hk["clipboard"] == nil {
            hk["clipboard"] = clipKey
            hkOn["clipboard"] = clipOn
        }
        globalHotkeys = hk
        globalHotkeysOn = hkOn
        remindersEnabled = d.object(forKey: "notchRemindersEnabled") as? Bool ?? true
        useSystemCalendar = d.object(forKey: "notchUseSystemCalendar") as? Bool ?? false
        // Automático por defecto: la primera vez se pide consentimiento.
        useLocation = d.object(forKey: "notchUseLocation") as? Bool ?? true
        clipMax = d.object(forKey: "notchClipMax") as? Double ?? 30
        let tu = d.string(forKey: "notchTempUnit") ?? "C"
        tempUnit = ["C", "F"].contains(tu) ? tu : "C"
        liquidGlass = d.object(forKey: "notchLiquidGlass") as? Bool ?? false
        msgToastEnabled = d.object(forKey: "notchMsgToast") as? Bool ?? true
        focusSilence = d.object(forKey: "notchFocusSilence") as? Bool ?? false
        hoverDelay = d.object(forKey: "notchHoverDelay") as? Double ?? 0
        panelMaxHeight = d.object(forKey: "notchPanelMax") as? Double ?? 360
        // Diagnóstico: qué leyó al arrancar (dominio UserDefaults = NotchApp).
        fputs("NOTCH-SETTINGS accent=\(accentHex) opacity=\(panelOpacity) hidden=\(hiddenTabs) order=\(tabOrder) lang=\(langCode) liquid=\(liquidGlass) msg=\(msgToastEnabled)\n", stderr)
    }

    var accent: Color { Color(hex: accentHex) }

    // MARK: - Calma de los agentes

    /// ¿Están pausados los avisos de agentes ahora mismo?
    var agentQuiet: Bool {
        agentQuietUntil > Date().timeIntervalSince1970
    }

    /// Pausa los avisos de agentes durante `seconds`.
    func pauseAgentNotices(for seconds: TimeInterval) {
        agentQuietUntil = Date().timeIntervalSince1970 + seconds
    }

    /// Vuelve a permitirlos ya.
    func resumeAgentNotices() {
        agentQuietUntil = 0
    }

    /// Títulos visibles en la navbar, en su orden.
    var visibleOrder: [String] {
        tabOrder.filter { !hiddenTabs.contains($0) }
    }

    /// Muestra/oculta una pestaña (siempre deja al menos una visible).
    func setVisible(_ title: String, _ visible: Bool) {
        if visible {
            hiddenTabs.removeAll { $0 == title }
        } else {
            guard visibleOrder.count > 1, !hiddenTabs.contains(title) else { return }
            hiddenTabs.append(title)
        }
    }

    /// Mueve una pestaña arriba/abajo en el orden de la navbar.
    func move(_ title: String, by delta: Int) {
        guard let i = tabOrder.firstIndex(of: title) else { return }
        let j = i + delta
        guard tabOrder.indices.contains(j) else { return }
        tabOrder.swapAt(i, j)
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(accentHex, forKey: "notchAccentHex")
        d.set(panelOpacity, forKey: "notchPanelOpacity")
        d.set(tabOrder, forKey: "notchTabOrder")
        d.set(hiddenTabs, forKey: "notchHiddenTabs")
        d.set(songToastEnabled, forKey: "notchSongToast")
        d.set(agentToastEnabled, forKey: "notchAgentToast")
        d.set(waitToastEnabled, forKey: "notchWaitToast")
        d.set(agentQuietUntil, forKey: "notchAgentQuietUntil")
        d.set(agentCooldownSeconds, forKey: "notchAgentCooldown")
        d.set(langCode, forKey: "notchLang")
        d.set(songToastSeconds, forKey: "notchSongToastSecs")
        d.set(agentToastSeconds, forKey: "notchAgentToastSecs")
        d.set(waitToastSeconds, forKey: "notchWaitToastSecs")
        d.set(historyDays, forKey: "notchHistoryDays")
        d.set(musicSource, forKey: "notchMusicSource")
        d.set(clipHotkeyEnabled, forKey: "notchClipHotkey")
        d.set(clipHotkeyKey, forKey: "notchClipHotkeyKey")
        d.set(quickNoteHotkeyEnabled, forKey: "notchQuickNoteHotkey")
        d.set(clipAutoPaste, forKey: "notchClipAutoPaste")
        if let data = try? JSONEncoder().encode(globalHotkeys) {
            d.set(data, forKey: "notchGlobalHotkeys")
        }
        if let data = try? JSONEncoder().encode(globalHotkeysOn) {
            d.set(data, forKey: "notchGlobalHotkeysOn")
        }
        d.set(remindersEnabled, forKey: "notchRemindersEnabled")
        d.set(useSystemCalendar, forKey: "notchUseSystemCalendar")
        d.set(useLocation, forKey: "notchUseLocation")
        d.set(clipMax, forKey: "notchClipMax")
        d.set(tempUnit, forKey: "notchTempUnit")
        d.set(liquidGlass, forKey: "notchLiquidGlass")
        d.set(msgToastEnabled, forKey: "notchMsgToast")
        d.set(focusSilence, forKey: "notchFocusSilence")
        d.set(hoverDelay, forKey: "notchHoverDelay")
        d.set(panelMaxHeight, forKey: "notchPanelMax")
    }
}

/// Temperatura convertida a la unidad elegida, SIN símbolo. Para las
/// fichas que llevan la unidad aparte («24» + «°C»).
func tempNumber(_ celsius: Double) -> Int {
    let v = NotchSettings.shared.tempUnit == "F" ? celsius * 9 / 5 + 32 : celsius
    return Int(v.rounded())
}

/// Unidad actual con símbolo: «°C» o «°F».
var tempUnitSymbol: String {
    NotchSettings.shared.tempUnit == "F" ? "°F" : "°C"
}

/// Convierte una temperatura en Celsius a la unidad elegida y la
/// formatea con SU MEDIDA («23°C» / «23°F»). Todas las pantallas de
/// clima pasan por aquí, así el selector de Ajustes cambia todo de
/// una vez y nunca queda un número sin decir en qué está.
func fmtTemp(_ celsius: Double) -> String {
    "\(tempNumber(celsius))\(tempUnitSymbol)"
}
#endif
