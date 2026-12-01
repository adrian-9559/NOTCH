import Foundation

/// Reglas del limpiador (§3 del plan «NOTCH Cleaner»): fuente única
/// de verdad, empaquetada en `Resources/cleaner-rules.json`.
///
/// Principio rector del plan: **la IA solo redacta y explica; las
/// rutas las decide este motor.** Por eso las rutas viven en un
/// fichero fijo y `expand` se niega a salirse de `$HOME`.
public enum CleanerRules {
    public enum Level: String, Codable, Sendable {
        /// Regenerable (cachés, DerivedData…): papelera directa.
        case safe
        /// Datos reales: borrado solo con confirmación explícita.
        case confirm
        /// Jamás se propone borrar (documentado, no accionable).
        case danger
    }

    public struct Rule: Codable, Identifiable, Equatable, Sendable {
        public let id: String
        /// Familia a la que pertenece (caches, xcode, docker…).
        public let focus: String
        /// Título para la UI (del propio fichero: la UI no traduce
        /// nombres de reglas, eso rompería la única fuente de verdad).
        public let title: String?
        public let level: Level
        public let paths: [String]
        public let note: String?
        /// true si medir/borrar esa ruta exige Full Disk Access.
        public let requiresFDA: Bool?
    }

    struct File: Codable {
        let version: String
        let source: String?
        let rules: [Rule]
    }

    // MARK: - Carga

    /// Reglas empaquetadas. Vacío si no están (no debería pasar).
    ///
    /// OJO: NO se usa `Bundle.module`: si el bundle de recursos no
    /// está en el `.app`, el accessor generado hace **fatal error**
    /// y tumba la app entera. Se busca el JSON a mano entre los
    /// bundles cargados: si no está, la app sigue viva y simplemente
    /// no muestra esas filas.
    public static func load() -> [Rule] {
        guard let url = rulesURL(), let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data)
        else { return [] }
        return file.rules
    }

    /// Dónde vive `cleaner-rules.json`: en el bundle de NotchCore
    /// (tests/build) o en el de la app. Se busca a mano en las rutas
    /// habituales: `Bundle.module` haría fatal error si el bundle no
    /// está, y eso tumba la app entera.
    private static func rulesURL() -> URL? {
        let fm = FileManager.default
        //1) Bundles ya cargados (app, tests).
        for b in [Bundle.main] + Bundle.allBundles + Bundle.allFrameworks {
            if let u = b.url(forResource: "cleaner-rules", withExtension: "json") { return u }
        }
        //2) `NOTCH_NotchCore.bundle` en disco: junto al bundle de la
        //    app (Contents/Resources), junto al ejecutable o en la
        //    carpeta de build (donde lo dejan los tests).
        var dirs: [String] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.path) }
        dirs.append(Bundle.main.bundleURL.path)
        dirs.append(Bundle.main.bundleURL.deletingLastPathComponent().path)
        for d in dirs {
            let path = (d as NSString).appendingPathComponent("NOTCH_NotchCore.bundle")
            guard fm.fileExists(atPath: path) else { continue }
            if let u = Bundle(path: path)?.url(forResource: "cleaner-rules", withExtension: "json") {
                return u
            }
        }
        //3) Tests: Bundle.main apunta al runner de tests y el bundle
        //    vive en .build/…; se deriva la raíz del paquete desde la
        //    propia fuente (#filePath) y se mira ahí.
        let pkg = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Sources/NotchCore
            .deletingLastPathComponent()   // Sources
            .deletingLastPathComponent()   // raíz del paquete
        let build = pkg.appendingPathComponent(".build")
        var subs = ["debug"]
        if let triples = try? fm.contentsOfDirectory(atPath: build.path) {
            subs += triples.filter { !$0.hasPrefix(".") }.map { "\($0)/debug" }
        }
        for s in subs {
            let p = build.appendingPathComponent(s)
                .appendingPathComponent("NOTCH_NotchCore.bundle").path
            if let u = Bundle(path: p)?.url(forResource: "cleaner-rules", withExtension: "json") {
                return u
            }
        }
        return nil
    }

    /// Reglas accionables (todo menos el listado «no tocar»).
    public static func actionable(_ rules: [Rule]) -> [Rule] {
        rules.filter { $0.level != .danger }
    }

    /// El listado de lo que NUNCA se toca (§3.2): solo informativo.
    public static func forbidden(_ rules: [Rule]) -> [Rule] {
        rules.filter { $0.level == .danger }
    }

    // MARK: - Expansión (la garantía de seguridad)

    /// Expande `~/…` y comodines **solo dentro de `home`**.
    ///
    /// - `..` → se rechaza.
    /// - Rutas fuera de `$HOME` (`/private/var/...`) → quedan fuera:
    ///   es el caso del listado `system-excluded`, que por diseño no
    ///   se puede ni medir ni borrar desde la app.
    /// - Comodines (`*`) → se resuelven contra el directorio padre,
    ///   que además tiene que estar dentro de `home`.
    public static func expand(_ raw: String, home: String) -> [String] {
        var p = raw
        if p == "~" { p = home }
        else if p.hasPrefix("~/") { p = home + String(p.dropFirst(1)) }
        guard !p.contains("..") else { return [] }
        guard p == home || p.hasPrefix(home + "/") else { return [] }

        guard p.contains("*") else { return [p] }
        let parent = (p as NSString).deletingLastPathComponent
        let pattern = (p as NSString).lastPathComponent
        guard parent.hasPrefix(home + "/") else { return [] }
        let kids = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
        let pred = NSPredicate(format: "SELF LIKE[c] %@", pattern)
        return kids.filter { pred.evaluate(with: $0) }
            .map { (parent as NSString).appendingPathComponent($0) }
            .filter { !$0.contains("..") && $0.hasPrefix(home + "/") }
    }

    /// Rutas de una regla ya expandidas (sin comprobar existencia).
    public static func paths(of rule: Rule, home: String) -> [String] {
        rule.paths.flatMap { expand($0, home: home) }
    }

    /// Dry-run agrupado: qué se borraría con cada nivel. Es lo que
    /// se enseña en la confirmación ANTES de tocar nada.
    public static func dryRun(_ rules: [Rule], home: String) -> [(rule: Rule, paths: [String])] {
        rules.map { ($0, paths(of: $0, home: home)) }
    }
}
