import XCTest
@testable import NotchCore

final class PerfDiagTests: XCTestCase {
    func testDesglose() throws {
        // Snapshot sintético:700 procesos con comandos realistas.
        var procs: [LiveProcess] = []
        for i in 0..<700 {
            procs.append(LiveProcess(
                pid: Int32(1000 + i),
                command: "/usr/local/bin/node /Users/x/.claude/sessions/session-\(i).js --model sonnet --verbose",
                cpu: Double(i % 10), ppid: Int32(500 + (i % 50))))
        }
        let ms: (Date, Date) -> Double = { ($1.timeIntervalSince($0)) * 1000 }

        let tBuild = Date()
        let snap = SystemSnapshot(processes: procs)
        print(String(format: "PERF construcción snapshot (byPid): %.1f ms", ms(tBuild, Date())))

        let tInit = Date()
        for i in 0..<700 { _ = LiveProcess(pid: Int32(i), command: "/usr/bin/FOO Bar", cpu: 1) }
        print(String(format: "PERF700 LiveProcess init: %.1f ms", ms(tInit, Date())))

        for _ in 0..<3 { // calentar (cachés de ficheros)
            for d in AllDetectors.all { _ = d.detect(with: snap) }
        }
        let tDet = Date()
        for d in AllDetectors.all { _ = d.detect(with: snap) }
        print(String(format: "PERF detect×16 (caliente): %.1f ms", ms(tDet, Date())))

        for d in AllDetectors.all {
            let t = Date(); _ = d.detect(with: snap)
            print(String(format: "PERF   %-12s %.1f ms", (d.agent.rawValue as NSString).utf8String!, ms(t, Date())))
        }
        let tUn = Date(); _ = ProcessMonitor.unmappedAgents(in: snap)
        print(String(format: "PERF unmappedAgents: %.1f ms", ms(tUn, Date())))

        var ok: Set<String> = []
        let tUL = Date()
        for a in AgentID.allCases { if ProcessMonitor.userLaunched(agent: a, in: snap) { ok.insert(a.rawValue) } }
        print(String(format: "PERF userLaunched×16: %.1f ms", ms(tUL, Date())))
    }
}
