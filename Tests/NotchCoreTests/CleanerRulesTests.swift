import XCTest
@testable import NotchCore

/// Motor de reglas del limpiador: carga, expansión y garantías.
/// El plan prohíbe que un LLM invente rutas, así que lo que se
/// comprueba aquí es que el motor NO puede salirse de `$HOME`.
final class CleanerRulesTests: XCTestCase {

    func testLoadsPackagedRules() {
        let rules = CleanerRules.load()
        XCTAssertFalse(rules.isEmpty, "las reglas empaquetadas deben cargar")
        XCTAssertGreaterThanOrEqual(rules.count, 10)
        // Los tres niveles del plan tienen que estar representados.
        XCTAssertTrue(rules.contains { $0.level == .safe })
        XCTAssertTrue(rules.contains { $0.level == .confirm })
        XCTAssertTrue(rules.contains { $0.level == .danger })
        // Y ningún id repetido (el id es la clave de cada regla).
        XCTAssertEqual(Set(rules.map(\.id)).count, rules.count)
    }

    func testForbiddenListIsNotActionable() {
        let rules = CleanerRules.load()
        let forbidden = CleanerRules.forbidden(rules).map(\.id)
        XCTAssertTrue(forbidden.contains("opencode-db"))
        XCTAssertTrue(forbidden.contains("system-excluded"))
        for r in CleanerRules.actionable(rules) {
            XCTAssertNotEqual(r.level, .danger, "\(r.id) no debe ser accionable")
        }
    }

    func testExpandHomeRelative() {
        let home = "/Users/tester"
        XCTAssertEqual(CleanerRules.expand("~/Library/Caches/uv", home: home),
                       ["/Users/tester/Library/Caches/uv"])
        XCTAssertEqual(CleanerRules.expand("~", home: home), [home])
    }

    func testExpandRejectsTraversalAndSystemPaths() {
        let home = "/Users/tester"
        // Nada de ".."
        XCTAssertEqual(CleanerRules.expand("~/../etc/passwd", home: home), [])
        XCTAssertEqual(CleanerRules.expand("/Users/tester/../etc", home: home), [])
        // Rutas del sistema (§3.2) fuera del home: no se expanden,
        // luego ni se miden ni se borran desde la app.
        XCTAssertEqual(CleanerRules.expand("/private/var/vm", home: home), [])
        XCTAssertEqual(CleanerRules.expand("/private/var/run/com.apple.security.cryptexd", home: home), [])
    }

    func testExpandGlobOnlyInsideHome() throws {
        let home = NSTemporaryDirectory().appending("cleaner-test-\(UUID().uuidString)")
        let caches = home + "/Library/Caches"
        try FileManager.default.createDirectory(atPath: caches, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        for name in ["ms-playwright", "ms-playwright-mcp", "otro"] {
            try FileManager.default.createDirectory(atPath: caches + "/" + name,
                                                    withIntermediateDirectories: true)
        }
        let got = CleanerRules.expand("~/Library/Caches/ms-playwright*", home: home)
        XCTAssertEqual(Set(got), [caches + "/ms-playwright", caches + "/ms-playwright-mcp"])
        // Un comodín NO puede escapar del home.
        XCTAssertEqual(CleanerRules.expand("/private/var/*", home: home), [])
    }

    func testDryRunKeepsLevelsApart() {
        let home = NSTemporaryDirectory().appending("cleaner-dry-\(UUID().uuidString)")
        let rules = [
            CleanerRules.Rule(id: "a", focus: "caches", title: "A", level: .safe,
                              paths: ["~/a"], note: nil, requiresFDA: nil),
            CleanerRules.Rule(id: "b", focus: "no-toque", title: "B", level: .danger,
                              paths: ["/private/var/vm"], note: nil, requiresFDA: nil),
        ]
        let plan = CleanerRules.dryRun(rules, home: home)
        // La regla segura expande dentro del home…
        XCTAssertEqual(plan[0].paths, [home + "/a"])
        // …y la del sistema se queda vacía: dry-run jamás la propondría.
        XCTAssertTrue(plan[1].paths.isEmpty)
    }
}
