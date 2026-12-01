#if os(macOS)
import Foundation

// MARK: - Ejecución de procesos del sistema
//
// Un único sitio para lanzar un binario y quedarse con su salida.
// Antes MacPanelReader, BatteryInfo y MiniNoteMusic reimplementaban
// lo mismo, y dos de ellas hacían `waitUntilExit()` ANTES de leer el
// pipe: si la salida supera el buffer (64 KB) el hijo queda bloqueado
// escribiendo y la app se cuelga. Aquí se lee primero, siempre.

/// Lanza `path` con `args` y devuelve su salida estándar.
///
/// - Parameters:
///   - path: ruta absoluta del binario.
///   - args: argumentos.
///   - trim: recorta espacios/saltos finales (para comandos de una
///     línea como `defaults read` o `sysctl -n`).
/// - Returns: la salida, o `nil` si el proceso no arranca o sale con
///   código distinto de 0.
func runCapture(_ path: String, _ args: [String], trim: Bool = false) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    // Leer ANTES de esperar: si la salida supera el buffer del pipe
    // (64 KB), esperar primero cuelga al hijo escribiendo (deadlock).
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    guard var s = String(data: data, encoding: .utf8) else { return nil }
    if trim { s = s.trimmingCharacters(in: .whitespacesAndNewlines) }
    return s
}

/// Igual que `runCapture`, pero sin exigir código de salida 0.
/// Para comandos cuya salida interesa aunque el estado no sea limio
/// (p. ej. `du` con rutas parciales).
func runCaptureAny(_ path: String, _ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8)
}
#endif
