import Foundation

/// Binding de un atajo global. Puro (sin AppKit) para poder testearlo.
///
/// Dos formas:
/// - Tecla suelta (`"v"`): se dispara con DOBLE TOQUE (<0,35 s). Es la
///   forma histórica y evita robar la escritura normal.
/// - Acorde (`"cmd+opt+v"`): modificadores + tecla, se dispara con UNA
///   pulsación. Es lo que permite `⌘⌥V` para el portapapeles o
///   cualquier otro atajo.
public struct HotkeyBinding: Equatable {
    public var cmd = false
    public var ctrl = false
    public var opt = false
    public var shift = false
    /// Tecla en minúsculas; `"space"` = espaciadora.
    public var key: String

    public var isChord: Bool { cmd || ctrl || opt || shift }

    /// Forma canónica: `cmd+opt+v` (orden fijo, minúsculas).
    /// Las teclas sueltas quedan como están (`"v"`, `"space"`).
    public var canonical: String {
        guard isChord else { return key }
        var parts: [String] = []
        if cmd { parts.append("cmd") }
        if ctrl { parts.append("ctrl") }
        if opt { parts.append("opt") }
        if shift { parts.append("shift") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// Símbolos para la UI: `cmd+opt+v` → `⌘⌥V`, `space` → `␣`.
    public var display: String {
        var s = ""
        if cmd { s += "⌘" }
        if ctrl { s += "⌃" }
        if opt { s += "⌥" }
        if shift { s += "⇧" }
        s += key == "space" ? "␣" : key.uppercased()
        return s
    }

    public init(cmd: Bool = false, ctrl: Bool = false, opt: Bool = false,
                shift: Bool = false, key: String) {
        self.cmd = cmd; self.ctrl = ctrl; self.opt = opt
        self.shift = shift; self.key = key
    }

    /// ¿Coincide con unos modificadores + tecla ya extraídos?
    public func matches(cmd: Bool, ctrl: Bool, opt: Bool, shift: Bool, key: String) -> Bool {
        guard self.cmd == cmd, self.ctrl == ctrl,
              self.opt == opt, self.shift == shift else { return false }
        return Self.normKey(key) == self.key
    }

    // MARK: - Parseo

    /// `nil` = vacío o inválido (se trata como sin asignar).
    public static func parse(_ raw: String) -> HotkeyBinding? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        // Tolera símbolos pegados (`⌘⌥V`) además de `cmd+opt+v`.
        let expanded = t
            .replacingOccurrences(of: "⌘", with: "cmd+")
            .replacingOccurrences(of: "⌃", with: "ctrl+")
            .replacingOccurrences(of: "⌥", with: "opt+")
            .replacingOccurrences(of: "⇧", with: "shift+")
        // Sin "+": tecla suelta (compatible con lo guardado hasta ahora).
        guard expanded.contains("+") else {
            guard let k = normKey(t) else { return nil }
            return HotkeyBinding(key: k)
        }
        let parts = expanded.split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        var b = HotkeyBinding(key: "")
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": guard !b.cmd else { return nil }; b.cmd = true
            case "ctrl", "control": guard !b.ctrl else { return nil }; b.ctrl = true
            case "opt", "option", "alt": guard !b.opt else { return nil }; b.opt = true
            case "shift": guard !b.shift else { return nil }; b.shift = true
            default: return nil
            }
        }
        guard let k = normKey(parts.last!) else { return nil }
        b.key = k
        return b
    }

    /// Normaliza la tecla a minúsculas; `" "` → `"space"`.
    /// `nil` si no es una tecla asignable (vacía o multi-char).
    public static func normKey(_ s: String) -> String? {
        if s == " " { return "space" }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t == "space" || t == "espacio" { return "space" }
        guard t.count == 1, let c = t.first, !c.isWhitespace else { return nil }
        return String(c)
    }
}
