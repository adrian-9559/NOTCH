import XCTest
@testable import NotchCore

/// Avisos SOLO de agentes lanzados por el usuario: la cadena de
/// padres decide. Un agente que cuelga de launchd o de otra app
/// (extensión, helper, daemon) no debe soltar píldoras.
final class UserLaunchedTests: XCTestCase {

    func testShellAncestorMeansUserLaunched() {
        // Terminal → zsh → claude: el usuario lo puso a correr.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 300, command: "/opt/homebrew/bin/claude --resume", cpu: 4.0, ppid: 200),
            LiveProcess(pid: 200, command: "/bin/zsh -il", cpu: 0.2, ppid: 100),
            LiveProcess(pid: 100, command: "/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", cpu: 0.1, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertTrue(ProcessMonitor.userLaunched(pid: 300, in: snap))
    }

    func testLoginShellWithDashPrefixCounts() {
        // Un shell de login aparece en `ps` como "-zsh": sin quitar
        // el guion el abuelo no matcheaba y se perdían avisos reales.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 310, command: "opencode", cpu: 4.0, ppid: 210),
            LiveProcess(pid: 210, command: "-zsh", cpu: 0.2, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertTrue(ProcessMonitor.userLaunched(pid: 310, in: snap))
    }

    func testTmuxAncestorMeansUserLaunched() {
        // tmux dentro de launchd-sin-shell también vale: el usuario
        // abrió la sesión (muxer = terminal persistente).
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 400, command: "/opt/homebrew/bin/opencode", cpu: 4.0, ppid: 300),
            LiveProcess(pid: 300, command: "/opt/homebrew/bin/tmux new -s x", cpu: 0.2, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertTrue(ProcessMonitor.userLaunched(pid: 400, in: snap))
    }

    func testNotchOwnProcessMeansUserLaunched() {
        // Lanzado desde la pestaña Terminal / Lanzador de NOTCH.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 500, command: "/usr/local/bin/codex", cpu: 4.0, ppid: 400),
            LiveProcess(pid: 400, command: "/Apps/NotchApp.app/Contents/MacOS/NotchApp", cpu: 1.0, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertTrue(ProcessMonitor.userLaunched(pid: 500, in: snap))
    }

    func testAppSpawnedAgentIsNotUserLaunched() {
        // Helper de VS Code: lo arranca la app, no la persona.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 600, command: "/code helper --agent", cpu: 4.0, ppid: 500),
            LiveProcess(pid: 500, command: "/applications/visual studio code.app/contents/macos/code", cpu: 1.0, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertFalse(ProcessMonitor.userLaunched(pid: 600, in: snap))
    }

    func testLaunchdOrphanAndNilPidAreNotUserLaunched() {
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 700, command: "/usr/local/bin/claude", cpu: 4.0, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertFalse(ProcessMonitor.userLaunched(pid: 700, in: snap))
        XCTAssertFalse(ProcessMonitor.userLaunched(pid: nil, in: snap))
        XCTAssertFalse(ProcessMonitor.userLaunched(pid: 0, in: snap))
    }

    func testUnknownAncestorIsConservative() {
        // Sin dato del padre no se puede demostrar nada → sin avisos.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 800, command: "/usr/local/bin/claude", cpu: 4.0, ppid: 799),
        ])
        XCTAssertFalse(ProcessMonitor.userLaunched(pid: 800, in: snap))
    }

    func testAgentEligibilityUsesAnyUserInstance() {
        // El detector reporta un pid arbitrario entre instancias: si
        // el usuario tiene el agente en una terminal (y además corre
        // un daemon de fondo), el agente SÍ puede avisar.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 300, command: "/opt/homebrew/bin/opencode", cpu: 4.0, ppid: 200),
            LiveProcess(pid: 200, command: "-zsh", cpu: 0.2, ppid: 1),
            LiveProcess(pid: 400, command: "/opt/homebrew/bin/opencode serve --service", cpu: 6.0, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertTrue(ProcessMonitor.userLaunched(agent: .opencode, in: snap))
    }

    func testAgentOnlyInBackgroundCannotNotify() {
        // Todo de fondo (launchd / otra app): ni píldoras ni Telegram.
        let snap = SystemSnapshot(processes: [
            LiveProcess(pid: 400, command: "/opt/homebrew/bin/opencode serve --service", cpu: 6.0, ppid: 1),
            LiveProcess(pid: 500, command: "/code helper --agent", cpu: 4.0, ppid: 501),
            LiveProcess(pid: 501, command: "/applications/visual studio code.app/contents/macos/code", cpu: 1.0, ppid: 1),
            LiveProcess(pid: 1, command: "/sbin/launchd", cpu: 0.1, ppid: 0),
        ])
        XCTAssertFalse(ProcessMonitor.userLaunched(agent: .opencode, in: snap))
        XCTAssertFalse(ProcessMonitor.userLaunched(agent: .claudeCode, in: snap))
        XCTAssertFalse(ProcessMonitor.userLaunched(agent: .codex, in: snap))
    }
}
