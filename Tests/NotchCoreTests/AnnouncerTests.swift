import XCTest
@testable import NotchCore

final class AnnouncerTests: XCTestCase {
    func testDoneNeedsRealWork() {
        XCTAssertTrue(EpisodeJudge.shouldStartDoneClock(prev: .working, current: .done, worked: 25))
        XCTAssertFalse(EpisodeJudge.shouldStartDoneClock(prev: .working, current: .done, worked: 5))
    }

    func testDoneOnlyFromActivity() {
        XCTAssertFalse(EpisodeJudge.shouldStartDoneClock(prev: .idle, current: .done, worked: 99))
        XCTAssertFalse(EpisodeJudge.shouldStartDoneClock(prev: .done, current: .done, worked: 99))
        XCTAssertFalse(EpisodeJudge.shouldStartDoneClock(prev: nil, current: .done, worked: 99))
        XCTAssertFalse(EpisodeJudge.shouldStartDoneClock(prev: .working, current: .working, worked: 99))
    }

    func testSameRequestSuppression() {
        XCTAssertTrue(EpisodeJudge.shouldToastDone(stillDone: true, sameRequestNotified: false))
        // El subagente termina pero la petición sigue: no re-avisar.
        XCTAssertFalse(EpisodeJudge.shouldToastDone(stillDone: true, sameRequestNotified: true))
        XCTAssertFalse(EpisodeJudge.shouldToastDone(stillDone: false, sameRequestNotified: false))
    }

    func testWaitFiresOncePerEpisode() {
        XCTAssertTrue(EpisodeJudge.shouldStartWaitClock(prev: .working, current: .waiting))
        XCTAssertTrue(EpisodeJudge.shouldStartWaitClock(prev: nil, current: .waiting))
        // Mismo episodio esperando: no re-dispara.
        XCTAssertFalse(EpisodeJudge.shouldStartWaitClock(prev: .waiting, current: .waiting))
        XCTAssertFalse(EpisodeJudge.shouldStartWaitClock(prev: .waiting, current: .done))
    }

    /// Enfriamiento: un agente que encadena peticiones cortas no puede
    /// soltar una píldora en cada una. Sin píldora previa, siempre pasa.
    func testDoneCooldownBetweenNotices() {
        let now = Date()
        XCTAssertTrue(EpisodeJudge.allowsDoneNotice(last: nil, now: now,
                                                    cooldown: 180))
        // Acaba de avisar: dentro del enfriamiento, no.
        XCTAssertFalse(EpisodeJudge.allowsDoneNotice(
            last: now.addingTimeInterval(-179), now: now, cooldown: 180))
        // Justo pasado el enfriamiento: sí.
        XCTAssertTrue(EpisodeJudge.allowsDoneNotice(
            last: now.addingTimeInterval(-180), now: now, cooldown: 180))
        // 0 = sin enfriamiento (modo «todo»).
        XCTAssertTrue(EpisodeJudge.allowsDoneNotice(
            last: now.addingTimeInterval(-1), now: now, cooldown: 0))
    }

    func testQuestionLineExtractsTheQuestion() {
        struct Stub: AgentDetector {
            var agent: AgentID { .pi }
            var processHints: [String] { [] }
            var sessionPaths: [String] { [] }
        }
        let raw = "do stuff\nDo you approve running tests? [y/n]\nmore"
        let idx = raw.range(of: "[y/n]")!.lowerBound
        XCTAssertEqual(
            Stub.questionLine(around: idx, in: raw),
            "Do you approve running tests? [y/n]"
        )
    }

    func testQuestionLineRejectsBinary() {
        struct Stub: AgentDetector {
            var agent: AgentID { .pi }
            var processHints: [String] { [] }
            var sessionPaths: [String] { [] }
        }
        let raw = "SQLite\u{0}format\u{3}do you approve?\u{0}\u{1}\u{2}"
        let idx = raw.range(of: "approve")!.lowerBound
        XCTAssertNil(Stub.questionLine(around: idx, in: raw))
    }

    func testWaitingCarriesQuestionLine() {        struct Stub: AgentDetector {
            var agent: AgentID { .pi }
            var processHints: [String] { ["__notch_fake_agent__"] }
            var sessionPaths: [String] { ["/tmp/__notch_wait_test__.log"] }
        }
        try? "log line\nShould I proceed with the deploy? confirm [y/n]\n"
            .write(toFile: "/tmp/__notch_wait_test__.log", atomically: true, encoding: .utf8)
        let snap = SystemSnapshot(tuples: [("/usr/bin/__notch_fake_agent__ --serve", 999, 1.0)])
        let s = MonitorEngine(detectors: [Stub()]).poll(snapshot: snap).first
        XCTAssertEqual(s?.status, .waiting)
        XCTAssertTrue(s?.detail?.contains("Should I proceed with the deploy?") ?? false)
        try? FileManager.default.removeItem(atPath: "/tmp/__notch_wait_test__.log")
    }

    /// Agujas con las redacciones reales de cada CLI (EN + ES), en su
    /// caso original para pintar la línea tal cual.
    func testWaitingNeedleMatchesRealPrompts() {
        struct Stub: AgentDetector {
            var agent: AgentID { .pi }
            var processHints: [String] { [] }
            var sessionPaths: [String] { [] }
        }
        let prompts = [
            "Do you want to proceed? (y/n)",
            "Shall I continue with the refactor?",
            "Permission required to run tests",
            "Awaiting your approval to deploy",
            "Allow this action? [Y/n]",
            "Press Enter to continue",
            "¿Confirmas que sigo con el deploy?",
            "Necesito tu permiso para ejecutar",
        ]
        for p in prompts {
            let raw = "log previo\n\(p)\ncola"
            guard let r = Stub.waitingNeedle(in: raw) else {
                return XCTFail("sin aguja para: \(p)")
            }
            XCTAssertTrue(String(raw[r]).count > 3, "rango enano para: \(p)")
            XCTAssertNotNil(Stub.questionLine(around: r.lowerBound, in: raw))
        }
    }

    /// Un log normal no dispara: "waiting" a secas era demasiado
    /// genérico ("waiting for server…") y colaba falsos positivos.
    func testWaitingNeedleIgnoresOrdinaryLogs() {
        struct Stub: AgentDetector {
            var agent: AgentID { .pi }
            var processHints: [String] { [] }
            var sessionPaths: [String] { [] }
        }
        XCTAssertNil(Stub.waitingNeedle(in: "thinking…\nwaiting for server response\nretry 3/5"))
        XCTAssertNil(Stub.waitingNeedle(in: "Build succeeded in 412ms"))
    }

    /// Binario (sqlite/wal con texto embebido): el tail con pérdidas
    /// deja que las agujas lo encuentren igual.
    func testWaitingFromBinaryTail() throws {
        struct Stub: AgentDetector {
            var agent: AgentID { .codex }
            var processHints: [String] { ["__notch_fake_proc__"] }
            var sessionPaths: [String] { ["/tmp/__notch_wait_bin_test__.sqlite"] }
        }
        var blob = Data("SQLite format 3\u{0}\u{1}\u{2}".utf8)
        blob.append(contentsOf: "…\u{0}Do you want to proceed with the deploy? (y/n)\u{0}\u{3}".utf8)
        try blob.write(to: URL(fileURLWithPath: "/tmp/__notch_wait_bin_test__.sqlite"))
        defer { try? FileManager.default.removeItem(atPath: "/tmp/__notch_wait_bin_test__.sqlite") }
        let snap = SystemSnapshot(tuples: [("/usr/bin/__notch_fake_proc__ --x", 998, 1.0)])
        let s = MonitorEngine(detectors: [Stub()]).poll(snapshot: snap).first
        XCTAssertEqual(s?.status, .waiting)
        XCTAssertTrue(s?.detail?.contains("Do you want to proceed") ?? false)
    }

    /// Carpeta grande (shell/ de OpenCode, cientos de .out): el más
    /// nuevo debe encontrarse aunque no esté entre los primeros del
    /// listado (el `prefix(40)` previo lo dejaba fuera y el waiting
    /// no se detectaba nunca).
    func testWaitingFoundInBigDirectory() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notch-bigdir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 60 antiguos sin pregunta…
        for i in 0..<60 {
            let u = dir.appendingPathComponent("old-\(i).out")
            try "nada\n".write(to: u, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-3600 - Double(i))],
                ofItemAtPath: u.path)
        }
        // …y el más nuevo, con la pregunta al final del listado.
        let fresh = dir.appendingPathComponent("zzz-new.out")
        try "salida del comando\nShould I proceed with the deploy? (y/n)\n"
            .write(to: fresh, atomically: true, encoding: .utf8)
        struct DirStub: AgentDetector {
            var agent: AgentID { .opencode }
            var processHints: [String] { ["__notch_fake_proc__"] }
            var sessionPaths: [String]
        }
        let snap = SystemSnapshot(tuples: [("/usr/bin/__notch_fake_proc__ --x", 997, 1.0)])
        let s = MonitorEngine(detectors: [DirStub(sessionPaths: [dir.path])])
            .poll(snapshot: snap).first
        XCTAssertEqual(s?.status, .waiting)
        XCTAssertTrue(s?.detail?.contains("Should I proceed") ?? false)
    }
}
