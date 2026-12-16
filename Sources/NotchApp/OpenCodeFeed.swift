#if os(macOS)
import Foundation
import SwiftUI

// MARK: - Sesiones de OpenCode (principal vs. subagentes)
//
// OpenCode guarda sus sesiones en `session_v2` con `parent_id`: NULL
// es la conversación PRINCIPAL (la que habla el usuario) y no-NULL es
// un SUBAGENTE que ella lanzó (`general`, `explore`, `code-reviewer`…
// que es además el campo `agent`). Aquí solo se LEE, con
// `sqlite3 -readonly` sobre la base en WAL: OpenCode sigue escribiendo
// y esta lectura no la bloquea ni la pisa.

/// Una sesión de OpenCode tal y como está en su base.
struct OpenCodeSession: Identifiable, Equatable {
    let id: String
    /// nil = sesión principal; con valor = id de la que la lanzó.
    let parent: String?
    /// build / plan / general / explore / code-reviewer …
    let agent: String
    let title: String
    /// Carpeta del proyecto (p. ej. `…/NOTCH`).
    let directory: String
    let updated: Date
    let tokensOut: Int

    var isSub: Bool { parent != nil }
    /// Proyecto: último componente de la carpeta.
    var project: String {
        guard !directory.isEmpty else { return "" }
        return (directory as NSString).lastPathComponent
    }
}

enum OpenCodeReader {
    static var dbPath: String {
        FileManager.default.homeDirectoryForCurrentUser.path
            + "/.local/share/opencode/opencode.db"
    }

    /// Últimas sesiones (por defecto las de 48 h). Vacío si no hay
    /// base o no se puede leer: el que llama decide si la pestaña
    /// muestra algo.
    static func recent(limit: Int = 80, withinHours: Int = 48) -> [OpenCodeSession] {
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }
        let cutoff = Int(Date().timeIntervalSince1970) * 1000 - withinHours * 3600 * 1000
        // Separador de unidad (0x1F): los títulos pueden llevar casi
        // cualquier cosa, esto no.
        let sep = "\u{1F}"
        let sql = "SELECT id, parent_id, coalesce(agent,''), coalesce(title,''), " +
            "coalesce(directory,''), time_updated, tokens_output FROM session_v2 " +
            "WHERE time_updated > \(cutoff) ORDER BY time_updated DESC LIMIT \(limit);"
        guard let out = runCapture("/usr/bin/sqlite3",
                                    ["-readonly", "-noheader", "-separator", sep, dbPath, sql])
        else { return [] }
        return out.split(separator: "\n").compactMap { line -> OpenCodeSession? in
            let f = line.split(separator: sep[sep.startIndex], maxSplits: 6,
                               omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7, let ms = Int64(f[5].trimmingCharacters(in: .whitespaces)) else { return nil }
            return OpenCodeSession(
                id: f[0],
                parent: f[1].isEmpty ? nil : f[1],
                agent: f[2],
                title: String(f[3].prefix(90)),
                directory: f[4],
                updated: Date(timeIntervalSince1970: TimeInterval(ms) / 1000),
                tokensOut: Int(f[6].trimmingCharacters(in: .whitespaces)) ?? 0)
        }
    }
}

/// Alimenta la pestaña Agentes con las sesiones de OpenCode. Refresco
/// en background cada pocos segundos (la lectura son milisegundos).
final class OpenCodeFeed: ObservableObject {
    static let shared = OpenCodeFeed()

    @Published private(set) var sessions: [OpenCodeSession] = []
    private var busy = false
    private var lastLog = ""

    /// Conversaciones principales (las del usuario), más recientes.
    func principals(withinHours: Int = 24, max: Int = 4) -> [OpenCodeSession] {
        let limit = Date().timeIntervalSince1970 - Double(withinHours) * 3600
        return sessions.filter { $0.parent == nil && $0.updated.timeIntervalSince1970 > limit }
            .prefix(max).map(\.self)
    }

    /// Últimos subagentes (la lista la agrupa la vista por principal).
    /// No se limitan por antigüedad: una conversación de hace días
    /// sigue siendo la que lanzó esos subagentes.
    func recentSubs(max: Int = 6) -> [OpenCodeSession] {
        sessions.filter(\.isSub).prefix(max).map(\.self)
    }

    /// Sesión principal por id (para titular el grupo de sus sub).
    func parent(of id: String) -> OpenCodeSession? {
        sessions.first { $0.id == id }
    }

    /// Lanza una lectura (una sola en vuelo; se ignora si ya hay una).
    func refresh() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let rows = OpenCodeReader.recent(limit: 200, withinHours: 720)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                // Sin cambios no se republica: republicar re-renderiza
                // la pestaña Agentes en mitad del scroll.
                guard self.sessions != rows else { return }
                self.sessions = rows
                let p = rows.filter { $0.parent == nil }.count
                let line = "n=\(rows.count) principal=\(p) sub=\(rows.count - p)"
                if line != self.lastLog {
                    self.lastLog = line
                    fputs("NOTCH-OC \(line)\n", stderr)
                }
            }
        }
    }
}
#endif
