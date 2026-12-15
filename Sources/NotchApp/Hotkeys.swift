#if os(macOS)
import AppKit
import Foundation
import NotchCore

/// Acciones que se pueden disparar con un atajo global (doble toque).
enum HotkeyAction: String, CaseIterable, Identifiable {
    case clipboard
    case togglePanel
    case commandPalette
    case examMode
    case focusTimer
    case toggleAwake
    case openSettings

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .clipboard: return "hk.action.clipboard"
        case .togglePanel: return "hk.action.togglePanel"
        case .commandPalette: return "hk.action.commandPalette"
        case .examMode: return "hk.action.examMode"
        case .focusTimer: return "hk.action.focusTimer"
        case .toggleAwake: return "hk.action.toggleAwake"
        case .openSettings: return "hk.action.openSettings"
        }
    }

    var icon: String {
        switch self {
        case .clipboard: return "clipboard.fill"
        case .togglePanel: return "rectangle.topthird.inset.filled"
        case .commandPalette: return "command"
        case .examMode: return "moon.fill"
        case .focusTimer: return "timer"
        case .toggleAwake: return "sun.max.fill"
        case .openSettings: return "gearshape.fill"
        }
    }

    /// Tecla por defecto ("" = sin asignar). El portapapeles conserva
    /// el legado doble ⌘ derecho si el usuario no eligió otra.
    var defaultKey: String {
        switch self {
        case .clipboard: return "" // legado: doble ⌘ derecho
        default: return ""
        }
    }

    var defaultEnabled: Bool {
        switch self {
        case .clipboard: return true
        default: return false
        }
    }
}

/// Gestor de atajos globales configurables. Un solo monitor global.
/// Dos formas de disparo (ver `HotkeyBinding`):
/// - Tecla suelta (`"v"`): DOBLE TOQUE (<0,35 s). No roba la escritura.
/// - Acorde (`"cmd+opt+v"`): UNA pulsación con modificadores.
/// El monitor NO consume eventos: escribir sigue funcionando.
final class HotkeyManager {
    static let shared = HotkeyManager()

    /// Handlers por acción (los registra NotchUI/AppDelegate).
    var handlers: [HotkeyAction: () -> Void] = [:]

    private var monitor: Any?
    private var lastDown: [String: Date] = [:] // clave de binding -> último toque
    private var lastRightCmd: Date?

    private init() {}

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            self?.handle(event)
        }
        fputs("NOTCH-HK gestor instalado\n", stderr)
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        lastDown.removeAll()
        lastRightCmd = nil
    }

    /// Reinstala (llamar tras cambiar bindings en Ajustes).
    func reload() { start() }

    private func handle(_ event: NSEvent) {
        let settings = NotchSettings.shared
        // La primera acción que complete su doble toque gana; el bucle
        // NO se interrumpe para que el resto de acciones también vean
        // el evento y rompan su racha pendiente. Si se volvía al
        // disparar, la racha vieja de otra acción sobrevivía a un
        // doble toque ajeno y disparaba tarde con la siguiente
        // pulsación (verificado en el arnés T12).
        var fired: HotkeyAction?
        for action in HotkeyAction.allCases {
            guard isEnabled(action, settings: settings) else { continue }
            let raw = binding(for: action, settings: settings)
            guard let b = HotkeyBinding.parse(raw) else {
                // Vacío o inválido: solo el legado (doble ⌘ derecho)
                // del portapapeles sigue vivo; el resto no dispara.
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   action == .clipboard,
                   handleRightCommandDoubleTap(event, action: action), fired == nil {
                    fired = action
                }
                continue
            }
            if b.isChord {
                if handleChord(event, binding: b), fired == nil { fired = action }
            } else if handleKeyDoubleTap(event, action: action, key: b.key), fired == nil {
                fired = action
            }
        }
        if let action = fired {
            fputs("NOTCH-HK fire=\(action.rawValue)\n", stderr)
            DispatchQueue.main.async { [weak self] in self?.handlers[action]?() }
        }
        // Si fue un keyDown que no coincidió con nada, no rompemos
        // las rachas de otros bindings por tecla distinta (ya lo hace
        // handleKeyDoubleTap internamente).
    }

    private func isEnabled(_ action: HotkeyAction, settings: NotchSettings) -> Bool {
        if let v = settings.globalHotkeysOn[action.rawValue] { return v }
        // Back-compat clipboard
        if action == .clipboard { return settings.clipHotkeyEnabled }
        return action.defaultEnabled
    }

    private func binding(for action: HotkeyAction, settings: NotchSettings) -> String {
        if let v = settings.globalHotkeys[action.rawValue] { return v }
        if action == .clipboard { return settings.clipHotkeyKey }
        return action.defaultKey
    }

    /// Doble toque de una tecla de letra/símbolo.
    ///
    /// Sin modificadores duros: Cmd/Ctrl/Opt/Fn + tecla NO disparan
    /// (antes un doble Cmd+K disparaba la acción de "k"). Shift y
    /// Bloq Mayús sí valen: es la misma tecla física ("K" sigue
    /// siendo "k"). Una pulsación con modificador duro también rompe
    /// la racha pendiente, como cualquier otra tecla.
    private static let hardModifiers: NSEvent.ModifierFlags =
        [.command, .control, .option, .function]

    private func handleKeyDoubleTap(_ event: NSEvent, action: HotkeyAction, key: String) -> Bool {
        guard event.type == .keyDown else { return false }
        let id = action.rawValue
        guard event.modifierFlags.intersection(Self.hardModifiers).isEmpty else {
            if lastDown[id] != nil { lastDown[id] = nil }
            return false
        }
        let base = (event.charactersIgnoringModifiers ?? "").lowercased()
        let raw = (event.characters ?? "").lowercased()
        let want = key.lowercased()
        guard base == want || raw == want else {
            // Otra tecla: rompe la racha de esta acción si estaba esperando.
            if lastDown[id] != nil { lastDown[id] = nil }
            return false
        }
        let now = Date()
        if let prev = lastDown[id], now.timeIntervalSince(prev) < 0.35 {
            lastDown[id] = nil
            return true
        } else {
            lastDown[id] = now
            return false
        }
    }

    /// Acorde con modificadores (`cmd+opt+v`): UNA pulsación basta.
    ///
    /// Los modificadores deben coincidir EXACTOS (ni uno más ni uno
    /// menos) para no robar atajos del sistema ni de otras apps: un
    /// `cmd+opt+v` no dispara con `cmd+v` ni con `cmd+ctrl+opt+v`.
    /// Se ignoran las repeticiones por mantener pulsado y Fn/BloqMayús.
    private func handleChord(_ event: NSEvent, binding b: HotkeyBinding) -> Bool {
        guard event.type == .keyDown, !event.isARepeat else { return false }
        let f = event.modifierFlags
        let mods = (cmd: f.contains(.command), ctrl: f.contains(.control),
                    opt: f.contains(.option), shift: f.contains(.shift))
        // Tecla física en minúsculas (Shift no cambia la identidad).
        var k = (event.charactersIgnoringModifiers ?? "").lowercased()
        if k == " " { k = "space" } else { k = String(k.prefix(1)) }
        guard !k.isEmpty else { return false }
        return b.matches(cmd: mods.cmd, ctrl: mods.ctrl, opt: mods.opt,
                         shift: mods.shift, key: k)
    }

    /// Legado: doble ⌘ DERECHO (keyCode 54) para el portapapeles.
    ///
    /// El release (soltar la tecla) llega como `flagsChanged` con el
    /// mismo keyCode pero SIN el flag: NO debe romper la racha, si no
    /// el doble toque nunca se completaba (pulsar/soltar/pulsar
    /// limpiaba lo andado y jamás disparaba). Solo otro modificador u
    /// otra tecla la rompen.
    private func handleRightCommandDoubleTap(_ event: NSEvent, action: HotkeyAction) -> Bool {
        if event.type == .keyDown { lastRightCmd = nil; return false }
        guard event.type == .flagsChanged else { return false }
        guard event.keyCode == 54 else {
            lastRightCmd = nil
            return false
        }
        guard event.modifierFlags.contains(.command) else {
            // Soltó el ⌘ derecho: se ignora, la racha sigue viva.
            return false
        }
        let now = Date()
        if let prev = lastRightCmd, now.timeIntervalSince(prev) < 0.35 {
            lastRightCmd = nil
            return true
        } else {
            lastRightCmd = now
            return false
        }
    }
}
#endif
