import Foundation
import XCTest

/// Guardián del diccionario i18n (`NotchStrings.table` en NotchApp):
/// un duplicado dentro de un idioma revienta en arranque con
/// "Dictionary literal contains duplicate keys" (EXC_BREAKPOINT en
/// `tr()` desde `buildMenu`). Lo pilló la v1.7.0 antes de publicar.
final class I18nKeysTests: XCTestCase {
    /// Repo root, resuelto desde este fichero:
    /// fichero → NotchCoreTests → Tests → raíz (3 niveles).
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // fichero
            .deletingLastPathComponent() // NotchCoreTests
            .deletingLastPathComponent() // Tests
    }

    private func stringsSource() throws -> String {
        let url = repoRoot
            .appendingPathComponent("Sources/NotchApp/NotchStrings.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Ninguna clave repetida dentro del mismo idioma.
    func testNoDuplicateKeysPerLanguage() throws {
        let src = try stringsSource()
        let langPat = try NSRegularExpression(pattern: #""(es|en|fr|de)":\s*\["#)
        let keyPat = try NSRegularExpression(
            pattern: #""((?:set|perm|hk|cmd|srv|news|toast|clip|wthr|home|priv|deliver|task|act|term|focus|nav|menu|mac|agenda|launch|waiting|msg|shelf|note|mus|music|agents|tab|chart|hist|cloud|server|terms)\.[^"]+)"\s*:"#)
        var cur: String? = nil
        var seen: [String: Set<String>] = [:]
        var dups: [String] = []
        let ns = src as NSString
        // Recorre en orden: el marcador de idioma fija el bloque activo.
        let marks: [(Int, String?)] =
            langPat.matches(in: src, range: NSRange(location: 0, length: ns.length)).map {
                ($0.range.location, ns.substring(with: $0.range(at: 1)))
            }
            + keyPat.matches(in: src, range: NSRange(location: 0, length: ns.length)).map {
                ($0.range.location, nil as String?)
            }
        // Las claves necesitan su texto: re-evaluar en orden.
        var events: [(Int, Bool, String)] = []
        for m in langPat.matches(in: src, range: NSRange(location: 0, length: ns.length)) {
            events.append((m.range.location, true, ns.substring(with: m.range(at: 1))))
        }
        for m in keyPat.matches(in: src, range: NSRange(location: 0, length: ns.length)) {
            events.append((m.range.location, false, ns.substring(with: m.range(at: 1))))
        }
        events.sort { $0.0 < $1.0 }
        for (_, isLang, v) in events {
            if isLang { cur = v; seen[v, default: []] = seen[v, default: []] }
            else if let c = cur {
                if seen[c, default: []].contains(v) { dups.append("\(c):\(v)") }
                seen[c, default: []].insert(v)
            }
        }
        XCTAssertTrue(dups.isEmpty, "Claves i18n duplicadas: \(dups.joined(separator: ", "))")
        XCTAssertGreaterThan(seen["es"]?.count ?? 0, 100, "El dict es debería tener cientos de claves")
        _ = marks
    }

    /// Toda clave literal `tr("...")` del código existe en el dict `es`
    /// (fallback de `tr`). Las dinámicas (`\(...)`) se revisan a mano.
    func testLiteralTrKeysExistInSpanish() throws {
        let src = try stringsSource()
        let esKeys: Set<String> = {
            var out = Set<String>()
            let pat = try! NSRegularExpression(pattern: #""((?:set|perm|hk|cmd|srv|news|toast|clip|wthr|home|priv|deliver|task|act|term|focus|nav|menu|mac|agenda|launch|waiting|msg|shelf|note|mus|music|agents|tab|chart|hist|cloud|server|terms)\.[^"]+)"\s*:"#)
            let ns = src as NSString
            // Solo el bloque es: del primer `"es": [` a su cierre de idioma.
            guard let esStart = src.range(of: #""es": ["#) else { return out }
            let tail = String(src[esStart.upperBound...])
            // El bloque es termina donde empieza el siguiente idioma.
            let endIdx = tail.range(of: #""en": ["#)?.lowerBound ?? tail.endIndex
            let block = String(tail[..<endIdx]) as NSString
            for m in pat.matches(in: block as String, range: NSRange(location: 0, length: block.length)) {
                out.insert(block.substring(with: m.range(at: 1)))
            }
            return out
        }()
        let fm = FileManager.default
        let appDir = repoRoot.appendingPathComponent("Sources/NotchApp")
        let files = try fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        let callPat = try NSRegularExpression(pattern: #"tr\("([^"\\]+)"\)|tr\("([^"\\]+)","#)
        var missing: [String] = []
        for f in files {
            let text = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
            let ns = text as NSString
            for m in callPat.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let k = m.range(at: 1).location != NSNotFound
                    ? ns.substring(with: m.range(at: 1))
                    : ns.substring(with: m.range(at: 2))
                if k.contains("\\(") || k.contains("$") { continue } // interpolada: revisión manual
                if !esKeys.contains(k) { missing.append("\(f.lastPathComponent):\(k)") }
            }
        }
        XCTAssertTrue(missing.isEmpty, "tr() sin clave en es: \(missing.joined(separator: ", "))")
    }
}
