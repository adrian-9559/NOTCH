import Combine
import Foundation
import NotchCore

/// Fuente única de verdad para la UI. El motor expone sesiones;
/// este store publica y detecta transiciones. Usar solo desde el hilo principal.
public final class SessionStore: ObservableObject {
    @Published public private(set) var sessions: [AgentSession] = []
    @Published public private(set) var lastUpdate = Date()

    /// Hook para historial (lo usa HistoryStore en el lote de mini-features).
    public var onChange: ([AgentSession]) -> Void = { _ in }
    /// Snapshot crudo de procesos (auditoría de agentes sin mapear).
    public var onSnapshot: ((SystemSnapshot) -> Void)?

    /// Claves (agente#pid) de las sesiones que SÍ pueden avisar: las
    /// que lanzó el usuario (shell/NOTCH). Las de segundo plano no.
    private var notifyAllowed: Set<String> = []
    /// ¿Se ha logueado ya la primera pasada?
    private var notifyLogged = false

    private let engine: MonitorEngine
    /// Evita solapar pasadas (el poll tarda y llega cada2 s).
    private var refreshing = false

    public init(engine: MonitorEngine = MonitorEngine()) {
        self.engine = engine
    }

    /// Una pasada del motor. `engine.poll()` lanza `ps` y lee logs de
    /// los agentes: se ejecuta en background — en el hilo principal
    /// cada2 s producía tirones al usar el panel.
    ///
    /// Con `NOTCH_PERF=1` se loguea el desglose de cada pasada (ps,
    /// detectores, auditoría) para orientar la optimización sin
    /// instrumentar a mano.
    public func refresh() {
        guard !refreshing else { return }
        refreshing = true
        let perf = ProcessInfo.processInfo.environment["NOTCH_PERF"] != nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let t0 = Date()
            // Un solo `ps` para detectar Y auditar (sin lanzarlo dos veces).
            let snap = ProcessMonitor.snapshot()
            let t1 = Date()
            let fresh = self.engine.poll(snapshot: snap)
            let t2 = Date()
            self.onSnapshot?(snap)
            // ¿Quién de estos lo lanzó a ÉL? (los avisos solo salen
            // de los que el usuario puso a correr en una terminal).
            // Por AGENTE y no por pid: el detector reporta un pid
            // arbitrario entre instancias (TUI vs. daemon de fondo).
            let ok = Set(fresh.filter { ProcessMonitor.userLaunched(agent: $0.agent, in: snap) }
                .map { Self.key($0) })
            let t3 = Date()
            if perf {
                let ms: (Date, Date) -> Int = { Int(($1.timeIntervalSince($0)) * 1000) }
                fputs("NOTCH-REFRESH ps=\(ms(t0, t1))ms poll=\(ms(t1, t2))ms audit=\(ms(t2, t3))ms n=\(fresh.count) procs=\(snap.processes.count)\n", stderr)
            }
            DispatchQueue.main.async {
                self.refreshing = false
                self.apply(fresh, notifyOK: ok)
            }
        }
    }

    private func apply(_ fresh: [AgentSession], notifyOK: Set<String>) {
        // Log de transición + primera pasada (así se ve siempre qué
        // agentes pueden avisar, aunque la primera sea vacía).
        if !notifyLogged || notifyOK != notifyAllowed {
            notifyLogged = true
            fputs("NOTCH-EPISODE aviso-ok=\(notifyOK.sorted().joined(separator: ","))\n", stderr)
        }
        notifyAllowed = notifyOK
        // Clave agente+pid: puede haber varias instancias del mismo
        // agente (varias TUIs) y la clave por agente solo chocaría.
        var old: [String: AgentStatus] = [:]
        for s in sessions { old[Self.key(s)] = s.status }
        var changed = fresh.count != sessions.count
        if !changed {
            for s in fresh where old[Self.key(s)] != s.status { changed = true; break }
        }
        if changed {
            sessions = fresh
            onChange(fresh)
        } else {
            sessions = fresh
        }
        lastUpdate = Date()
    }

    private static func key(_ s: AgentSession) -> String { "\(s.agent.rawValue)#\(s.pid ?? -1)" }

    /// ¿Se le puede avisar? Solo a procesos lanzados por el usuario
    /// (terminal, tmux o la propia NOTCH): los que arranca otra app o
    /// corren en segundo plano no generan notificaciones. Sin pid
    /// (detectado solo por logs) tampoco: no hay cadena que trazar.
    public func shouldNotify(_ s: AgentSession) -> Bool {
        notifyAllowed.contains(Self.key(s))
    }

    public var active: [AgentSession] {
        sessions.filter { $0.status == .working || $0.status == .waiting }
    }

    public var waiting: [AgentSession] {
        sessions.filter { $0.status == .waiting }
    }

    public func session(for agent: AgentID) -> AgentSession? {
        sessions.first { $0.agent == agent }
    }
}
