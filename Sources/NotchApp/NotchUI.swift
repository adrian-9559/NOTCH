#if os(macOS)
import AppKit
import Combine
import NotchCore
import SwiftUI
import UserNotifications

/// App mínima: icono en menu bar + ventana notch + polling cada 2s.
/// Shelf / mini-features cuelgan de `sessions` aquí.
final class NotchAppMain: NSObject {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var statusItem: NSStatusItem!
    private var store = SessionStore()
    private var windowController: NotchWindowController?
    private var lights = NotchLightsController()
    private var aura = NotchAuraController()
    private var toast = MusicToastController()
    private var agentToast = AgentToastController()
    /// Último estado visto por agente: para avisar al terminar.
    private var lastAgentStatus: [AgentID: AgentStatus] = [:]
    /// Cuándo empezó a trabajar (para ignorar parpadeos cortos).
    private var workingSince: [AgentID: Date] = [:]
    /// Generación por agente: un aviso viejo no pisa a uno nuevo.
    private var doneGen: [AgentID: Int] = [:]
    /// Generación de espera: la pregunta solo avisa una vez por episodio.
    private var waitGen: [AgentID: Int] = [:]
    /// Cuándo se avisó el último done: si vuelve a trabajar sin quietud
    /// de por medio es el MISMO request (subagente) → no re-avisar.
    private var lastDoneToast: [AgentID: Date] = [:]
    /// Hubo quietud (idle/crash/desapareció) desde el último done.
    private var quietSinceToast: [AgentID: Bool] = [:]
    /// Cola del aviso de agente: sale cuando ningún otro aviso está fuera.
    private var toastQueueGen = 0
    /// Avisos de fin encolados por agente: solo salen cuando YA NO
    /// trabaja nadie (una píldora para toda la petición, no por subagente).
    private var pendingDone: [AgentID: AgentSession] = [:]
    /// Reloj de persistencia en curso (agente → gen): el flush espera a
    /// que todos los dones confirmados terminen de comprobarse.
    private var awaitingPersistence: [AgentID: Int] = [:]
    /// Cuándo empezó a haber pendientes (válvula anti-bloqueo).
    private var pendingSince: Date?
    /// Generación del reintento de flush (cancela colgados).
    private var flushRetryGen = 0
    /// Cola del aviso de espera: igual, con su generación.
    private var waitQueueGen = 0
    private var waitToast = WaitingToastController()
    /// Píldora de recordatorios + planificador.
    private var reminderToast = ReminderToastController()
    private var msgToast = MsgToastController()
    private var reminderScheduler = ReminderScheduler()
    private var cancellables = Set<AnyCancellable>()
    private var hover = NotchHoverController()
    /// Poll del bocadillo de navbar (las tracking areas no llegan aquí).
    private var navPoll: Timer?
    /// Gestor de atajos globales configurables (⌘K, portapapeles, etc.).
    private let hotkeys = HotkeyManager.shared
    private var notchAnchorX: CGFloat?
    private var notchTopY: CGFloat?
    private var notchWidth: CGFloat?
    private var notchRect: CGRect?
    private var timer: Timer?
    /// Marcas de agentes ya avisadas por la auditoría (dedupe).
    private var unmappedLogged = Set<String>()
    /// Entregas ya avisadas a <24 h (persistido: no se repite al
    /// reiniciar la app).
    private var remindedDeliveries: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "notchDeliverReminded") ?? [])

    /// Al salir, mata las shells de la pestaña Terminal: sin esto
    /// los procesos zsh quedan huérfanos corriendo en segundo plano.
    func applicationWillTerminate(_ notification: Notification) {
        TerminalStore.shared.terminateAll()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "● NOTCH"
        buildMenu()
        // El menú sigue al idioma.
        NotchSettings.shared.$langCode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.buildMenu() }
            .store(in: &cancellables)

        NotchContext.shared.store = store
        store.onChange = { [weak self] fresh in
            HistoryStore.shared.record(fresh)
            self?.announceWaiting(fresh)
            self?.announceFinished(fresh)
        }
        // Auditoría: marcas de agentes que ningún detector reclama →
        // stderr una vez cada una (para añadirlas a la tabla).
        store.onSnapshot = { [weak self] snap in
            guard let self else { return }
            for line in ProcessMonitor.unmappedAgents(in: snap)
            where self.unmappedLogged.insert(line).inserted {
                fputs("NOTCH-UNMAPPED \(line)\n", stderr)
            }
        }
        AppFonts.register()
        MiniTabs.register()
        configureScreens()
        rebuildWindow()
        installHover()
        installNavHover()
        installHotkeys()
        installReminders()
        NotificationCenter.default.addObserver(forName: .notchRefreshAgents, object: nil, queue: .main) { [weak self] _ in self?.refreshNow() }
        NotificationCenter.default.addObserver(forName: .notchCheckUpdate, object: nil, queue: .main) { [weak self] _ in self?.checkUpdateFromMenu() }
        NotificationCenter.default.addObserver(forName: .notchOpenPanel, object: nil, queue: .main) { [weak self] _ in
            if self?.windowController?.isVisible != true { self?.showPanel() }
            self?.windowController?.takeFocus()
        }

        // Precargas fuera del hilo principal: el historial (JSONL) y el
        // clima con ciudad guardada. Así entrar en Actividad, Mac o el
        // notch no espera lecturas de disco (lag al cambiar de pestaña).
        DispatchQueue.global(qos: .utility).async { HistoryStore.shared.load() }
        WeatherStore.shared.silentRefresh()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refreshNow()
        }
        refreshNow()
        // Tocar una notificación del sistema abre el panel en Tareas.
        // (Solo empaquetada: sin bundle revienta, ver ReminderSystem.)
        if ReminderSystem.available {
            UNUserNotificationCenter.current().delegate = self
        }

        // Ajustes y el panel del notch pueden estar ABiertos a la vez:
        // si el panel está desplegado, Ajustes se baja por debajo
        // (si no, el panel —nivel screenSaver— la tapaba).
        SettingsWindowController.onShow = { [weak self] in
            guard let self, self.windowController?.isVisible == true else { return }
            SettingsWindowController.shared.moveBelow(panelBottom: self.windowController?.frame.minY)
        }
        // Ídem para los avisos del sistema (papelera, borrado
        // definitivo, terminar proceso): si no, el panel tapaba el
        // mensaje de macOS.
        NotificationCenter.default.addObserver(
            forName: .notchHidePanel, object: nil, queue: .main
        ) { [weak self] _ in self?.hidePanel() }

        // Depuración/atajos de lanzamiento: --settings abre el modal de
        // ajustes al arrancar (útil para capturas y para usuarios).
        if CommandLine.arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.openSettings()
            }
            // --settings-close: reproduce el cierre NATIVO (✕/⌘W) y
            // vuelve a leer `isVisible` (era el camino del SIGSEGV al
            // cerrar Ajustes y luego pasar por el notch).
            if CommandLine.arguments.contains("--settings-close") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    SettingsWindowController.shared.performNativeClose()
                    fputs("NOTCH-SET cerrado nativamente\n", stderr)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    fputs("NOTCH-SET tras-cierre isVisible=\(SettingsWindowController.shared.isVisible)\n", stderr)
                }
            }
            // --settings-page <id> además salta a esa página (apertura
            // directa de un apartado). Se espera a que la vista exista:
            // recién creada todavía no se ha suscrito al aviso.
            if let i = CommandLine.arguments.firstIndex(of: "--settings-page"),
               i + 1 < CommandLine.arguments.count {
                let id = CommandLine.arguments[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                    NotificationCenter.default.post(
                        name: .notchShowSettingsPage, object: id)
                }
            }
        }
        // Utilidad de diagnóstico: captura de pantalla bajo demanda
        // (ver ScreenGrab). `--screenshot <ruta>` al arrancar o aviso
        // distribuido `notch.screenshot` con userInfo["path"].
        if let i = CommandLine.arguments.firstIndex(of: "--screenshot"),
           i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                ScreenGrab.capture(to: path)
            }
        }
        // --check-update: comprueba GitHub por el MISMO camino que el
        // botón de Ajustes → Datos y deja el resultado en el log.
        if CommandLine.arguments.contains("--check-update") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NotchUpdater.check { outcome in
                    switch outcome {
                    case .upToDate:
                        fputs("NOTCH-UPD check=ultima-version\n", stderr)
                    case .release(let r):
                        fputs("NOTCH-UPD check=nueva tag=\(r.tag_name) zip=\(r.zipURL?.lastPathComponent ?? "sin-zip")\n", stderr)
                    case .commits(let d):
                        fputs("NOTCH-UPD check=commits-\(d)\n", stderr)
                    case .failure(let f):
                        fputs("NOTCH-UPD check=fallo \(f)\n", stderr)
                    }
                }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: ScreenGrab.note, object: nil, queue: .main
        ) { note in
            guard let path = note.userInfo?["path"] as? String else { return }
            ScreenGrab.capture(to: path)
        }
        // Depuración/visual: `notch.clipboard` alterna el popup del
        // portapapeles sin depender del atajo global (útil cuando el
        // monitor no recibe eventos: falta de foco, TCC, teclas
        // sintéticas de herramientas como cliclick, etc).
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("notch.clipboard"), object: nil, queue: .main
        ) { [weak self] _ in self?.toggleClipboard() }

        // --open abre el panel del notch al arrancar.
        // --tab <id> además selecciona esa pestaña (capturas/pruebas).
        if CommandLine.arguments.contains("--open") {            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.hover.disarm()
                self?.showPanel()
                if let i = CommandLine.arguments.firstIndex(of: "--tab"),
                   i + 1 < CommandLine.arguments.count {
                    let id = CommandLine.arguments[i + 1]
                    NotificationCenter.default.post(name: .notchShowTab, object: id)
                }
            }
        }
        // --clipboard abre el popup del portapapeles al arrancar
        // (capturas/pruebas sin depender del atajo global).
        if CommandLine.arguments.contains("--clipboard") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.toggleClipboard()
            }
        }
    }

    private func rebuildWindow() {
        // Si el panel estaba abierto (p. ej. reconfiguración de
        // pantallas en mitad del scroll), se reabre: antes se perdía en
        // silencio y aparecía el notch cerrado en su lugar.
        let wasVisible = windowController?.isVisible == true
        let root = NotchRootView(
            store: store,
            extraTabs: Self.extraTabs(),
            notchWidth: notchWidth,
            onAllow: { [weak self] s in self?.allow(session: s) },
            onReply: { [weak self] s, text in self?.reply(session: s, text: text) },
            onOpen: { [weak self] s in self?.open(session: s) }
        )
        windowController = NotchWindowController(content: root)
        fputs("NOTCH-PANEL rebuild wasVisible=\(wasVisible)\n", stderr)
        if wasVisible { showPanel() }
    }

    /// Los lotes 2-5 registran aquí sus vistas sin tocar NotchRootView.
    /// ExtraTabsProvider se define en archivos posteriores (todos compilan juntos).
    static func extraTabs() -> [(title: String, view: AnyView)] {
        ExtraTabsProvider.tabs()
    }

    @objc private func toggleNotch() {
        if windowController?.isVisible == true {
            hidePanel()
        } else {
            hover.disarm()
            showPanel()
            // Explícito (hotkey/menú): el panel coge foco para que
            // ⌘K y los campos respondan sin pinchar antes.
            windowController?.takeFocus()
        }
    }

    private func showPanel() {
        fputs("NOTCH-PANEL visible\n", stderr)
        toast.hide()
        agentToast.hide()
        waitToast.hide()
        reminderToast.hide()
        msgToast.hide()
        lights.setPanelOpen(true)
        windowController?.show(anchorX: notchAnchorX, topY: notchTopY)
        // Con Ajustes abierto, las dos conviven: Ajustes se baja
        // por debajo del panel para no quedar tapada.
        SettingsWindowController.shared.moveBelow(panelBottom: windowController?.frame.minY)
    }

    /// Avisa con píldora (como la de música) cuando un agente termina
    /// DE VERDAD. Endurecido contra subagentes: el done debe durar 45 s
    /// y, si ya se avisó sin quietud de por medio (mismo request),
    /// se suprime en vez de spamear.
    ///
    /// Además los avisos se AGRUPAN: un done no sale solo, se encola y
    /// el flush solo dispara cuando ya no trabaja ni espera nadie —
    /// una sola píldora al acabar toda la petición, no una por subagente.
    private func announceFinished(_ fresh: [AgentSession]) {
        let present = Set(fresh.map(\.agent))
        // Quietud o desaparición = fin del request: el próximo done avisa.
        for a in lastAgentStatus.keys where !present.contains(a) {
            quietSinceToast[a] = true
            lastAgentStatus.removeValue(forKey: a)
        }
        // Varias instancias del mismo agente: se agrega a su MEJOR
        // estado (working > waiting > done > resto) para que la
        // instancia quieta no tape ni dispare avisos de la activa.
        func rank(_ s: AgentStatus) -> Int {
            switch s {
            case .working: return 4
            case .waiting: return 3
            case .done: return 2
            default: return 1
            }
        }
        var best: [String: AgentSession] = [:]
        for s in fresh {
            if let b = best[s.agent.rawValue], rank(b.status) >= rank(s.status) { continue }
            best[s.agent.rawValue] = s
        }
        for s in best.values {
            let prev = lastAgentStatus[s.agent]
            lastAgentStatus[s.agent] = s.status
            if s.status == .working || s.status == .waiting {
                if prev != .working, prev != .waiting {
                    workingSince[s.agent] = Date()
                }
                continue
            }
            if s.status == .idle || s.status == .crashed {
                quietSinceToast[s.agent] = true
                continue
            }
            let worked = Date().timeIntervalSince(workingSince[s.agent] ?? Date())
            guard EpisodeJudge.shouldStartDoneClock(prev: prev, current: s.status, worked: worked) else { continue }
            if lastDoneToast[s.agent] != nil, quietSinceToast[s.agent] != true {
                fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) done-suppressed (mismo request)\n", stderr)
                continue
            }
            doneGen[s.agent, default: 0] += 1
            let gen = doneGen[s.agent]!
            awaitingPersistence[s.agent] = gen
            DispatchQueue.main.asyncAfter(deadline: .now() + EpisodeJudge.donePersistence) { [weak self] in
                guard let self else { return }
                if self.awaitingPersistence[s.agent] == gen {
                    self.awaitingPersistence.removeValue(forKey: s.agent)
                }
                guard self.doneGen[s.agent] == gen,
                      self.lastAgentStatus[s.agent] == .done else { return }
                // Calma: pausa explícita del usuario (chip de Agentes)
                // o enfriamiento tras el último aviso del mismo agente.
                guard !NotchSettings.shared.agentQuiet else {
                    fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) done-quiet (pausa)\n", stderr)
                    return
                }
                guard EpisodeJudge.allowsDoneNotice(
                    last: self.lastDoneToast[s.agent], now: Date(),
                    cooldown: NotchSettings.shared.agentCooldownSeconds) else {
                    fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) done-cooldown\n", stderr)
                    return
                }
                // Solo avisa si lo lanzó el USUARIO (terminal/NOTCH):
                // los procesos que arranca otra app o que corren en
                // segundo plano no deben soltar píldoras.
                guard self.store.shouldNotify(s) else {
                    fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) done-omitido (no lo lanzó el usuario)\n", stderr)
                    return
                }
                self.lastDoneToast[s.agent] = Date()
                self.quietSinceToast[s.agent] = false
                fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) done-pending\n", stderr)
                // En cola: el flush decide cuándo sale (al acabar todo).
                self.pendingDone[s.agent] = s
                if self.pendingSince == nil { self.pendingSince = Date() }
                self.flushPendingDone()
            }
        }
        // Si esto deja todo en quietud, aprovecha para flushear.
        flushPendingDone()
    }

    /// Dispara el aviso agrupado SOLO cuando ya no trabaja ni espera
    /// nadie. Si aún hay working/waiting, se queda a la espera (con
    /// válvula de seguridad por si un detector se queda clavado).
    private func flushPendingDone() {
        guard !pendingDone.isEmpty else { return }
        // Si el usuario pausó los avisos, lo pendiente caduca: al
        // reanudar no debe salir una ráfaga de «hecho» de hace una hora.
        if NotchSettings.shared.agentQuiet {
            fputs("NOTCH-EPISODE flush-quiet n=\(pendingDone.count) (descartado)\n", stderr)
            pendingDone = [:]
            pendingSince = nil
            flushRetryGen += 1
            return
        }
        let sessions = store.sessions
        let busy = sessions.contains { $0.status == .working || $0.status == .waiting }
        if busy {
            if let since = pendingSince, Date().timeIntervalSince(since) > 1800 {
                fputs("NOTCH-EPISODE flush por tiempo (bloqueado >30 min)\n", stderr)
            } else {
                // Reintenta: sin esto, si el estado deja de cambiar
                // (agente clavado en working) nadie volvería a llamar
                // y la válvula de seguridad nunca se dispararía.
                scheduleFlushRetry()
                return
            }
        }
        let done = Array(pendingDone.values)
        pendingDone = [:]
        pendingSince = nil
        flushRetryGen += 1 // cancela reintentos colgados
        fputs("NOTCH-EPISODE flush n=\(done.count) agentes=\(done.map { $0.agent.rawValue }.joined(separator: ","))\n", stderr)
        if done.count == 1, let only = done.first {
            requestAgentToast { [weak self] in self?.agentToast.show(session: only) }
            notifyDone(tr("toast.done", only.agent.displayName))
        } else {
            let names = done.map { $0.agent.displayName }
            let subtitle = String(format: tr("toast.allDoneSub"), names.count, names.joined(separator: ", "))
            requestAgentToast { [weak self] in self?.agentToast.showSummary(title: tr("toast.allDone"), subtitle: subtitle) }
            notifyDone(subtitle)
        }
    }

    /// Reintenta el flush en30 s si sigue bloqueado (un solo intento
    /// en vuelo: la generación cancela los colgados al flushear).
    private func scheduleFlushRetry() {
        flushRetryGen += 1
        let gen = flushRetryGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.flushRetryGen == gen, !self.pendingDone.isEmpty else { return }
            self.flushPendingDone()
        }
    }

    /// Aviso externo (Telegram + WhatsApp) de fin de tarea.
    private func notifyDone(_ msg: String) {
        // Modo examen y calma de agentes: ni Telegram ni WhatsApp. Se
        // corta aquí arriba para no duplicar el registro (notify()
        // también pregunta).
        guard !NotchSettings.shared.agentQuiet else { return }
        guard !ExamMode.shared.shouldMute(msg) else { return }
        ExternalNotify.shared.notify(msg, event: .done)
        if ExternalNotify.shared.waOpenDone {
            ExternalNotify.shared.openWhatsApp(msg)
        }
    }

    /// Avisa con píldora clicable cuando un agente PREGUNTA algo: una vez
    /// por episodio (entrar en waiting), si la pregunta persiste 5 s.
    private func announceWaiting(_ fresh: [AgentSession]) {
        for s in fresh where EpisodeJudge.shouldStartWaitClock(prev: lastAgentStatus[s.agent], current: s.status) {
            waitGen[s.agent, default: 0] += 1
            let gen = waitGen[s.agent]!
            DispatchQueue.main.asyncAfter(deadline: .now() + EpisodeJudge.waitPersistence) { [weak self] in
                guard let self,
                      self.waitGen[s.agent] == gen,
                      // La pregunta sigue viva en CUALQUIER instancia.
                      self.store.sessions.contains(where: { $0.agent == s.agent && $0.status == .waiting }) else { return }
                guard !NotchSettings.shared.agentQuiet else {
                    fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) wait-quiet (pausa)\n", stderr)
                    return
                }
                // Mismo criterio que el done: solo agentes lanzados
                // por el usuario (ni píldoras ni Telegram/WhatsApp).
                guard self.store.shouldNotify(s) else {
                    fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) wait-omitido (no lo lanzó el usuario)\n", stderr)
                    return
                }
                fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) wait-toast\n", stderr)
                self.requestWaitToast(s)
                ExternalNotify.shared.notify(
                    tr("toast.needsYou", s.agent.displayName) + (s.detail.map { "\n\($0)" } ?? ""),
                    event: .waiting)
            }
        }
    }

    /// Cola: el aviso de agente espera a que no haya otro aviso fuera
    /// (el de música dura 4.5 s, el de agente 5 s): salen uno detrás de otro.
    private func requestAgentToast(_ show: @escaping () -> Void) {
        toastQueueGen += 1
        pumpAgentToast(show, gen: toastQueueGen, attempt: 0)
    }

    private func pumpAgentToast(_ show: @escaping () -> Void, gen: Int, attempt: Int) {
        guard gen == toastQueueGen else { return }
        guard attempt < 36 else {
            fputs("NOTCH-EPISODE toast-dropped (cola llena 3 min)\n", stderr)
            return
        }
        if toast.state.visible || agentToast.state.visible || waitToast.state.visible || reminderToast.state.visible || msgToast.state.visible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.pumpAgentToast(show, gen: gen, attempt: attempt + 1)
            }
            return
        }
        show()
    }

    /// Cola del aviso de espera: igual que la de fin, con su generación.
    private func requestWaitToast(_ s: AgentSession) {
        waitQueueGen += 1
        pumpWaitToast(s, gen: waitQueueGen, attempt: 0)
    }

    private func pumpWaitToast(_ s: AgentSession, gen: Int, attempt: Int) {
        guard gen == waitQueueGen else { return }
        // Tres minutos de cola (36 × 5 s): la pregunta sigue viva en
        // la pestaña Agentes, pero si la píldora se pierde por estar
        // la cola saturada (música + dones + mensajes) se registra en
        // el log en vez de evaporarse sin dejar rastro.
        guard attempt < 36 else {
            fputs("NOTCH-EPISODE agent=\(s.agent.rawValue) wait-dropped (cola llena 3 min)\n", stderr)
            return
        }
        if toast.state.visible || agentToast.state.visible || waitToast.state.visible || reminderToast.state.visible || msgToast.state.visible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.pumpWaitToast(s, gen: gen, attempt: attempt + 1)
            }
            return
        }
        waitToast.show(session: s)
    }

    private func hidePanel() {
        fputs("NOTCH-PANEL oculto\n", stderr)
        lights.setPanelOpen(false)
        windowController?.hide()
        // El panel se retira: Ajustes vuelve a su sitio.
        SettingsWindowController.shared.restorePosition()
    }

    @objc private func refreshNow() {
        store.refresh()
        // El título del menú es FIJO («● NOTCH»): el contador de
        // agentes hacía cambiar el ancho de la barra de menús con
        // cada transición y era otro elemento que parpadear.
        checkDeliveryReminder()
    }

    /// Aviso de entrega/examen a menos de 24 h, una sola vez por
    /// evento (la marca se guarda en UserDefaults). Con el panel
    /// abierto no se avisa y no se marca: el próximo tick reintenta.
    private func checkDeliveryReminder() {
        guard NotchSettings.shared.remindersEnabled else { return }
        guard let e = DeliveryStore.shared.startsWithin24h() else { return }
        guard !remindedDeliveries.contains(e.id) else { return }
        guard windowController?.isVisible != true else { return }
        remindedDeliveries.insert(e.id)
        UserDefaults.standard.set(Array(remindedDeliveries), forKey: "notchDeliverReminded")
        fputs("NOTCH-DELIVER aviso id=\(e.id.prefix(12))\n", stderr)
        reminderToast.show(title: e.title, subtitle: tr("deliver.soon24"))
        ExternalNotify.shared.notify("⏳ \(e.title) — \(tr("deliver.soon24"))", event: .reminder)
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    /// Menú de barra: comprueba GitHub y ofrece instalar la nueva.
    @objc private func checkUpdateFromMenu() {
        NotchUpdater.check { outcome in
            DispatchQueue.main.async { [weak self] in
                self?.presentUpdateOutcome(outcome)
            }
        }
    }

    private func presentUpdateOutcome(_ outcome: NotchUpdater.Outcome) {
        let a = NSAlert()
        a.messageText = tr("set.update")
        switch outcome {
        case .upToDate:
            a.informativeText = tr("set.updateNone")
            a.addButton(withTitle: tr("set.ok"))
            a.runModal()
        case .release(let rel):
            guard NotchUpdater.canAutoInstall else {
                a.informativeText = tr("set.updateNoInstall")
                a.addButton(withTitle: tr("set.ok"))
                a.runModal()
                return
            }
            a.informativeText = tr("set.updateNew", rel.tag_name)
            a.addButton(withTitle: tr("set.updateDo"))
            a.addButton(withTitle: tr("mac.cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
            NotchUpdater.install(rel) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let app):
                        fputs("NOTCH-UPD menú instalada → \(app.path)\n", stderr)
                        NotchUpdater.relaunch(installing: app)
                        NSApp.terminate(nil)
                    case .failure:
                        fputs("NOTCH-UPD menú fallo\n", stderr)
                        let e = NSAlert()
                        e.messageText = tr("set.update")
                        e.informativeText = tr("set.updErr")
                        e.addButton(withTitle: tr("set.ok"))
                        e.runModal()
                    }
                }
            }
        case .commits(let date):
            a.informativeText = tr("set.updateCommits", NotchUpdater.dateLabel(date))
            a.addButton(withTitle: tr("set.updateSee"))
            a.addButton(withTitle: tr("set.ok"))
            if a.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(NotchUpdater.repoURL)
            }
        case .failure:
            a.informativeText = tr("set.updErr")
            a.addButton(withTitle: tr("set.ok"))
            a.runModal()
        }
    }

    // MARK: - Acciones (lote reply-in-notch las enriquece)

    private func allow(session: AgentSession) {
        ReplyService.shared.allow(session: session)
    }

    private func reply(session: AgentSession, text: String) {
        guard !text.isEmpty else { return }
        ReplyService.shared.reply(session: session, text: text)
    }

    private func open(session: AgentSession) {
        ReplyService.shared.open(session: session)
    }

    // MARK: - Integración 100% notch (físico o nada)

    /// Recalcula ancla + pestaña + luces para las pantallas actuales.
    @objc private func screensChanged() {
        configureScreens()
        rebuildWindow()
    }

    private func configureScreens() {
        let notches = currentScreenNotches()
        let main = notches.first(where: { $0.screen == NSScreen.main }) ?? notches.first
        if let m = main, m.layout.hasNotch {
            let n = m.layout.notchRect
            notchRect = n
            notchAnchorX = n.midX
            // 8px por debajo del filo.
            notchTopY = m.screen.frame.maxY - 8
            notchWidth = n.width
        } else {
            notchRect = nil
            notchAnchorX = nil
            notchTopY = nil
            notchWidth = nil
        }
        lights.rebuild(notches: notches) { [weak self] in
            self?.toggleNotch()
        }
        // El aura va detrás: se ordena primero y el panel queda delante.
        aura.rebuild(notches: notches)
        // El aviso de canción nueva sale del notch si el panel no está abierto.
        toast.isPanelVisible = { [weak self] in self?.windowController?.isVisible == true }
        toast.rebuild(notches: notches)
        agentToast.isPanelVisible = { [weak self] in self?.windowController?.isVisible == true }
        agentToast.rebuild(notches: notches)
        // La espera entra en la misma cola; al pulsarla se abre el panel
        // en el apartado Agentes, con la pregunta expandida.
        waitToast.isPanelVisible = { [weak self] in self?.windowController?.isVisible == true }
        waitToast.rebuild(notches: notches)
        waitToast.onTap = { [weak self] in
            self?.waitToast.hide()
            self?.hover.disarm()
            self?.showPanel()
            NotificationCenter.default.post(name: .notchShowAgents, object: nil)
        }
        // El recordatorio abre el panel en Tareas.
        reminderToast.isPanelVisible = { [weak self] in self?.windowController?.isVisible == true }
        reminderToast.rebuild(notches: notches)
        reminderToast.onTap = { [weak self] in
            self?.reminderToast.hide()
            self?.hover.disarm()
            self?.showPanel()
            NotificationCenter.default.post(name: .notchShowTasks, object: nil)
        }
        // Píldora de mensajes (WhatsApp/Telegram) leídos por AX.
        msgToast.isPanelVisible = { [weak self] in self?.windowController?.isVisible == true }
        msgToast.rebuild(notches: notches)
        msgToast.isBlocked = { [weak self] in
            self?.toast.state.visible == true
                || self?.agentToast.state.visible == true
                || self?.waitToast.state.visible == true
                || self?.reminderToast.state.visible == true
        }
        MsgSniffer.shared.onMessage = { [weak self] app, tint, icon, text in
            guard NotchSettings.shared.msgToastEnabled else { return }
            self?.msgToast.show(app: app, tint: tint, icon: icon, text: text)
        }
        MsgSniffer.shared.start()
        // Mientras sale el aviso de canción, la píldora se quita y vuelve al irse.
        // OJO: solo cuenta si el aviso se ve DE VERDAD: la vista del aviso
        // no pinta nada sin título, y con `visible` huérfano la tira de
        // clima del notch quedaba escondida sin ningún aviso en pantalla.
        toast.state.$visible
            .combineLatest(NotchContext.shared.music.$title)
            .map { visible, title in visible && !title.isEmpty }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.lights.setToastShowing($0) }
            .store(in: &cancellables)
        // La música espera si algún aviso está fuera (y viceversa).
        toast.isBlocked = { [weak self] in
            self?.agentToast.state.visible == true
                || self?.waitToast.state.visible == true
                || self?.reminderToast.state.visible == true
                || self?.msgToast.state.visible == true
        }
    }

    // MARK: - Hover: abrir al subir el ratón, cerrar al sacarlo

    private func installHover() {
        hover.zoneProvider = { [weak self] in
            // La zona incluye la píldora de música (más ancha que el
            // notch): pasar por la carátula o el EQ también abre.
            var nz = self?.notchRect
            for pill in self?.lights.visiblePillFrames ?? [] {
                nz = nz?.union(pill) ?? pill
            }
            return (notch: nz,
                    panel: self?.windowController?.isVisible == true ? self?.windowController?.frame : nil,
                    visible: self?.windowController?.isVisible ?? false)
        }
        hover.onEnter = { [weak self] in
            // Se puede abrir el panel CON Ajustes abierto: en ese
            // caso Ajustes se baja para no quedar tapado (ver
            // SettingsWindowController.moveBelow).
            self?.showPanel()
        }
        hover.onLeave = { [weak self] in self?.hidePanel() }
        hover.start()
    }

    /// Bocadillo de navbar por polling (A): hit-test del ratón contra
    /// los frames de las píldoras (coords de pantalla, como el ratón).
    private func installNavHover() {
        navPoll?.invalidate()
        navPoll = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            let store = NotchContext.shared.navHover
            guard let win = self.windowController, win.isVisible else {
                if store.tab != nil { store.tab = nil }
                return
            }
            let m = NSEvent.mouseLocation
            var hit: String?
            if let win = self.windowController, win.isVisible {
                // Frames SwiftUI (origen: esq. sup-izq del VStack, que
                // coincide con la ventana) → coords de pantalla.
                let f = win.frame
                for (id, r) in store.frames {
                    let pill = NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY,
                                      width: r.width, height: r.height)
                    if pill.insetBy(dx: -4, dy: -6).contains(m) { hit = id; break }
                }
            }
            if store.tab != hit {
                store.tab = hit
            }
        }
    }

    /// Atajos globales: portapapeles, panel, paleta, examen, foco, etc.
    private func installHotkeys() {
        NotchContext.shared.clips.start()
        hotkeys.handlers[.clipboard] = { [weak self] in self?.toggleClipboard() }
        hotkeys.handlers[.togglePanel] = { [weak self] in self?.toggleNotch() }
        hotkeys.handlers[.commandPalette] = { [weak self] in self?.toggleCommandPalette() }
        hotkeys.handlers[.examMode] = { ExamMode.shared.toggle() }
        hotkeys.handlers[.focusTimer] = {
            let t = NotchContext.shared.focusTimer
            if !t.running { t.start() }
            else if t.paused { t.resume() }
            else { t.pause() }
        }
        hotkeys.handlers[.toggleAwake] = {
            let a = NotchContext.shared.awake
            if a.active { a.stop() } else { a.set("forever") }
        }
        hotkeys.handlers[.openSettings] = { [weak self] in self?.openSettings() }
        // Nota rápida con ⌥ derecho (QuickNoteStore.installHotKey):
        // abre el panel en la pestaña de notas. El monitor solo
        // dispara al pulsar (el release llega sin el flag .option).
        NotchContext.shared.quickNote.installHotKey { [weak self] in
            if self?.windowController?.isVisible != true { self?.showPanel() }
            self?.windowController?.takeFocus()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NotificationCenter.default.post(name: .notchShowTab, object: "notes")
            }
        }
        hotkeys.start()
    }

    private func toggleClipboard() {
        ClipPopupCenter.shared.toggle(store: NotchContext.shared.clips)
    }

    private func toggleCommandPalette() {
        if windowController?.isVisible != true { showPanel() }
        windowController?.takeFocus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NotificationCenter.default.post(name: .notchToggleCommandPalette, object: nil)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.identifier.hasPrefix("notch-reminder-") {
            hover.disarm()
            showPanel()
            NotificationCenter.default.post(name: .notchShowTasks, object: nil)
        }
        completionHandler()
    }

    // MARK: - Recordatorios de tareas (píldora + sistema por evento)

    private func installReminders() {
        // Carga ya (la pestaña carga perezosa y el planificador no la abre).
        NotchContext.shared.tasks.load()
        reminderScheduler.start(tasks: NotchContext.shared.tasks) { [weak self] due in
            self?.fireReminders(due)
        }
    }

    private func fireReminders(_ due: [AgentTask]) {
        guard NotchSettings.shared.remindersEnabled else { return }
        let panelOpen = windowController?.isVisible == true
        var notified: [UUID] = []
        for t in due {
            // Modo examen: no se avisa, pero SÍ se marca. Si no, el
            // scheduler la volvería a disparar cada 30 s y la cuenta de
            // suprimidos se dispararía con el mismo recordatorio.
            let muted = ExamMode.shared.active
            // Aviso externo del recordatorio (Telegram, si está activo).
            ExternalNotify.shared.notify("⏰ \(t.title)", event: .reminder)
            // Con el panel abierto ya ves las tareas: sin píldora (pero el
            // sistema sí suena) y no se marca hasta avisar de verdad.
            let pill = (t.notifyMode == .pill || t.notifyMode == .both) && !panelOpen && !muted
            let system = (t.notifyMode == .system || t.notifyMode == .both) && !muted
            if pill {
                reminderToast.show(title: t.title, subtitle: ReminderText.subtitle(for: t))
                notified.append(t.id)
            }
            if system && ReminderSystem.available {
                ReminderSystem.send(t)
                if !notified.contains(t.id) { notified.append(t.id) }
            }
            if muted { notified.append(t.id) }
            if pill || system {
                fputs("NOTCH-EPISODE reminder task=\(t.title.prefix(40)) mode=\(t.notifyMode.rawValue)\n", stderr)
            }
        }
        // pill-only con panel abierto: reintenta en 30 s (no se marca).
        NotchContext.shared.tasks.markReminded(notified)
    }

    /// Menú del icono (se reconstruye al cambiar el idioma).
    private func buildMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: tr("menu.open"), action: #selector(toggleNotch), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: tr("menu.settings"), action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: tr("menu.refresh"), action: #selector(refreshNow), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: tr("set.updateCheck"), action: #selector(checkUpdateFromMenu), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: tr("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        installMenuHoverToggle()
    }

    private func installMenuHoverToggle() {
        let item = NSMenuItem(
            title: tr("menu.hover"),
            action: #selector(toggleHover),
            keyEquivalent: ""
        )
        item.state = hover.isEnabled ? .on : .off
        item.tag = 99
        statusItem.menu?.insertItem(item, at: 0)
    }

    @objc private func toggleHover(_ sender: NSMenuItem) {
        hover.isEnabled.toggle()
        sender.state = hover.isEnabled ? .on : .off
    }

}

/// Punto de extensión para los siguientes lotes. Si ningún lote lo
/// implementa, el notch muestra solo estado + avisos.
enum ExtraTabsProvider {
    static var makeTabs: (() -> [(title: String, view: AnyView)])?
    static func tabs() -> [(title: String, view: AnyView)] { makeTabs?() ?? [] }
}

extension Notification.Name {
    static let notchToggleCommandPalette = Notification.Name("notchToggleCommandPalette")
    static let notchRefreshAgents = Notification.Name("notchRefreshAgents")
    static let notchCheckUpdate = Notification.Name("notchCheckUpdate")
    static let notchOpenPanel = Notification.Name("notchOpenPanel")
}
#endif
