#if os(macOS)
import AppKit
import ApplicationServices
import NotchCore
import SwiftUI
import UserNotifications

/// Modal de ajustes rediseñado: ventana lateral (sidebar + contenido),
/// estilo macOS Ajustes con acento de NOTCH. Todo se aplica al instante.
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    /// Se ejecuta cada vez que Ajustes se abre: sirve para retirar el
    /// panel del notch (si no, el panel —nivel screenSaver— tapaba
    /// la ventana de Ajustes).
    static var onShow: (() -> Void)?

    func show() {
        if window == nil {
            // --settings-tall: ventana alta (una sola captura ve la
            // página entera, sin tener que simular scroll).
            let tall = CommandLine.arguments.contains("--settings-tall")
            let h: CGFloat = tall ? 1180 : 600
            let view = SettingsModalView()
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: h),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.backgroundColor = .clear
            w.isOpaque = false
            w.hasShadow = true
            // IMPRESCINDIBLE: cerrar con el ✕ nativo o con ⌘W llama a
            // `close()`, y con `releasedWhenClosed` (true por defecto
            // en ventanas creadas por código) la ventana se LIBERA
            // mientras aquí sigue la referencia → el siguiente hover
            // leía `isVisible` sobre memoria liberada y la app entera
            // moría con SIGSEGV (era el «se cierra todo NOTCH»).
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(
                rootView: view.environment(\.colorScheme, .dark)
            )
            if tall, let s = NSScreen.main {
                w.setFrameOrigin(NSPoint(x: s.frame.midX - 410, y: s.frame.maxY - h - 4))
            } else {
                w.center()
            }
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Self.onShow?()
    }

    func hide() {
        window?.orderOut(nil)
    }

    /// ¿Está visible? Mientras lo esté, el hover del notch no debe
    /// reabrir el panel por encima de esta ventana.
    var isVisible: Bool { window?.isVisible == true }

    /// Frame actual (para recortar la captura en el instante exacto:
    /// la ventana se mueve sola al desplegarse el panel).
    var currentFrame: NSRect? { window?.frame }

    /// Posición guardada para volver atrás cuando el panel se cierra.
    private var savedOrigin: NSPoint?

    /// Baja la ventana por debajo del panel desplegado (que cuelga
    /// del notch). `panelBottom` en coordenadas AppKit; se ignora si
    /// la ventana no está visible o si ya está por debajo.
    func moveBelow(panelBottom: CGFloat?) {
        guard let w = window, w.isVisible, let bottom = panelBottom else { return }
        if savedOrigin == nil { savedOrigin = w.frame.origin }
        // Nunca por debajo del borde inferior de la pantalla.
        let target = max(0, bottom - 12 - w.frame.height)
        if w.frame.origin.y > target {
            fputs("NOTCH-SET baja y=\(w.frame.origin.y) → \(target) (panelBottom=\(bottom))\n", stderr)
            w.setFrameOrigin(NSPoint(x: w.frame.origin.x, y: target))
        }
    }

    /// Vuelve a la posición original cuando el panel se retira.
    func restorePosition() {
        guard let w = window, let origin = savedOrigin else { return }
        savedOrigin = nil
        if w.isVisible {
            fputs("NOTCH-SET vuelve y=\(w.frame.origin.y) → \(origin.y)\n", stderr)
            w.setFrameOrigin(origin)
        }
    }

    /// Cierra como el ✕ nativo o ⌘W (`performClose`): es el camino
    /// que liberaba la ventana. Solo lo usan las pruebas de crash.
    func performNativeClose() { window?.performClose(nil) }
}

/// Páginas del sidebar: 8 apartados temáticos. Orden: lo esencial →
/// lo visible → lo que hace → lo que avisa → lo que se conecta → lo
/// que guarda./// Abrir una página concreta de Ajustes (la usa `--settings-page`
/// para las capturas de verificación).
extension Notification.Name {
    static let notchShowSettingsPage = Notification.Name("notchShowSettingsPage")
}

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general, permissions, appearance, behavior, shortcuts, alerts, connections, data, news
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "house.fill"
        case .permissions: return "checkmark.shield.fill"
        case .appearance: return "paintpalette.fill"
        case .behavior: return "cursorarrow.click.2"
        case .shortcuts: return "keyboard"
        case .alerts: return "bell.fill"
        case .connections: return "link"
        case .data: return "externaldrive.fill"
        case .news: return "newspaper.fill"
        }
    }

    var titleKey: String {
        switch self {
        case .general: return "set.general"
        case .permissions: return "perm.guide"
        case .appearance: return "set.appearance"
        case .behavior: return "set.behavior"
        case .shortcuts: return "set.shortcuts"
        case .alerts: return "set.alerts"
        case .connections: return "set.connections"
        case .data: return "set.data"
        case .news: return "set.news"
        }
    }
}

struct SettingsModalView: View {
    @ObservedObject var settings = NotchSettings.shared
    @State private var page: SettingsPage = .general
    @State private var hoveredPage: SettingsPage? = nil
    @State private var hoverClose = false
    @State private var hoverOpen = UserDefaults.standard.object(forKey: "notchHoverOpen") as? Bool ?? true
    @State private var autoSend = ReplyService.shared.autoSendEnabled
    @State private var trustState = ReplyService.shared.isTrusted
    @State private var vaultPath: String = UserDefaults.standard.string(forKey: "notchObsidianVault") ?? ""
    @State private var launchLogin = false
    @State private var storageSize = "—"
    @ObservedObject private var calService = CalService.shared
    @State private var tgToken = ""
    @State private var tgChat = ""
    @State private var tgStatus = ""
    @State private var tgOk = false
    @State private var waOpen = false
    /// Grabador de teclas de la página Atajos (acción en grabación).
    @State private var recordingAction: HotkeyAction? = nil
    @State private var keyMonitor: Any?
    /// Asistente guiado de permisos (hoja sobre Ajustes).
    @State private var showPermWizard = false
    @StateObject private var permWizard = PermWizardStore()
    /// Texto del buscador del sidebar.
    @State private var search = ""
    /// Estado del comprobador de actualizaciones (GitHub).
    private enum UpdateState: Equatable {
        case idle, checking, working, upToDate, noInstall
        case release(String)   // tag listo para instalar
        case commits(String)   // fecha legible, sin release
        case failed(String)
    }
    @State private var update: UpdateState = .idle
    @State private var pendingRelease: NotchUpdater.Release?
    /// Accesibilidad concedida (vive en vivo en la fila de Avisos).
    @State private var axTrusted = ReplyService.shared.isTrusted
    /// Estado de notificaciones del sistema (para guía de permisos).
    @State private var notifGranted: Bool? = nil
    /// Input Monitoring concedido.
    @State private var inputMonitoringOk = CGPreflightListenEventAccess()
    /// Foco de teclado en el sidebar (anillo visible al pulsar Tab).
    @FocusState private var focusedNav: SettingsPage?

    /// Índice de búsqueda: palabra → apartado. No busca dentro de los
    /// valores sino en lo que el usuario suele llamar a cada cosa:
    /// «telegram» vive en Avisos, «opacidad» en Apariencia, «atajo»
    /// en Atajos… así no hace falta recordar dónde vive cada cosa.
    private static let searchIndex: [(SettingsPage, [String])] = [
        (.general, ["inicio", "home", "marca", "enlaces", "idioma", "language",
                    "español", "english", "arranque", "login", "versión", "version",
                    "salir", "cerrar", "quit", "terminar", "proceso", "kill",
                    "github", "incidencias", "issues"]),
        (.permissions, ["permiso", "permisos", "accesibilidad", "accessibility",
                        "input monitoring", "calendario", "ubicación", "notificaciones",
                        "privacidad", "onboarding", "guía", "guide"]),
        (.appearance, ["color", "colores", "tema", "acento", "opacidad", "vidrio",
                       "liquid", "glass", "pestañas", "pestaña", "orden", "navbar"]),
        (.behavior, ["comportamiento", "clic", "ratón", "hover", "obsidian",
                     "vault", "nota", "retardo", "altura", "panel"]),
        (.shortcuts, ["atajo", "atajos", "shortcut", "teclado", "tecla", "hotkey", "⌘",
                      "portapapeles", "clipboard", "copiar", "pegar", "paste",
                      "historial", "win+v"]),
        (.alerts, ["aviso", "avisos", "alerta", "notificación", "notificaciones",
                   "toast", "recordatorio", "telegram", "whatsapp", "duración", "duracion"]),
        (.connections, ["conexión", "conexion", "calendario", "agenda", "google",
                        "outlook", "ubicación", "ubicacion", "clima", "música",
                        "musica", "music", "spotify", "fuente"]),
        (.data, ["datos", "borrar", "exportar", "retención", "retencion",
                 "almacenamiento", "disco", "actualizar", "desinstalar",
                 "términos", "terminos", "legal"]),
        (.news, ["novedades", "news", "cambio", "qué hay de nuevo"]),
    ]

    /// Apartados que responden a la búsqueda (vacío = todos).
    private var searchResults: [SettingsPage] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return SettingsPage.allCases }
        return Self.searchIndex.filter { _, keys in
            keys.contains { $0.lowercased().contains(q) || q.contains($0.lowercased()) }
        }.map(\.0)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
            content
        }
        // La ventana manda: el contenido llena (820 de ancho, 600 de
        // alto; con --settings-tall, más alto para capturas).
        .frame(minWidth: 820, minHeight: 560)
        .background(SettingsCardBackground(liquid: settings.liquidGlass))
        .onAppear {
            launchLogin = LaunchAtLogin.isEnabled()
            refreshStorageSize()
            maybeOfferPermWizard()
        }
        .sheet(isPresented: $showPermWizard) {
            PermWizardView(store: permWizard)
        }
        // Los permisos se conceden FUERA de la app (Ajustes del
        // sistema): se releen aquí para que las píldoras del sidebar
        // y la fila de Avisos se actualicen sin reabrir nada.
        .task {
            while !Task.isCancelled {
                let t = ReplyService.shared.isTrusted
                if t != axTrusted { axTrusted = t; fputs("NOTCH-SNIFF permiso=\(t)\n", stderr) }
                let im = CGPreflightListenEventAccess()
                if im != inputMonitoringOk { inputMonitoringOk = im }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        // --settings-page <id> (capturas de verificación).
        .onReceive(NotificationCenter.default.publisher(for: .notchShowSettingsPage)) { note in
            if let id = note.object as? String, let p = SettingsPage(rawValue: id) {
                page = p
                fputs("NOTCH-SET página=\(p.rawValue)\n", stderr)
            }
        }
    }

    // MARK: - Sidebar

    /// Grupos del sidebar, en orden de uso: lo que se toca cada día
    /// (Principal), el teclado y los avisos (Control), lo que conecta
    /// con el sistema (Sistema) y, al final, qué hay de nuevo.
    private enum NavGroup: CaseIterable {
        case main, control, system, info
        var pages: [SettingsPage] {
            switch self {
            case .main: return [.general, .appearance, .behavior]
            case .control: return [.shortcuts, .alerts]
            case .system: return [.permissions, .connections, .data]
            case .info: return [.news]
            }
        }
        var titleKey: String {
            switch self {
            case .main: return "set.grp.main"
            case .control: return "set.grp.control"
            case .system: return "set.grp.system"
            case .info: return "set.grp.info"
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
            searchField
            if searchResults.isEmpty {
                Text(tr("set.searchNone"))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        if search.isEmpty {
                            // Navegación agrupada con índice numerado:
                            // cada grupo es un módulo del «rack».
                            ForEach(Array(NavGroup.allCases.enumerated()), id: \.offset) { i, g in
                                groupHeader(g, index: i + 1)
                                ForEach(g.pages.filter { searchResults.contains($0) }) { p in
                                    navRow(p)
                                }
                            }
                        } else {
                            // Buscando: resultados planos, sin grupos.
                            ForEach(searchResults) { p in navRow(p) }
                        }
                    }
                    .padding(.bottom, Theme.space.m)
                }
                // La lista ocupa el hueco que hay; el pie queda
                // siempre abajo (si no, crecía con el contenido).
                .frame(maxHeight: .infinity)
            }
            Spacer(minLength: 0)
            statusFooter
        }
        .frame(width: 236)
        .background(Theme.surface)
    }

    // MARK: - Piezas del sidebar

    private var brand: some View {
        HStack(spacing: 10) {
            // Bloque de acento plano: sin degradado ni sombra.
            ZStack {
                RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: 30, height: 30)
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.base)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("NOTCH")
                    .font(Theme.label(12))
                    .foregroundStyle(Theme.ink)
                    .kerning(1.5)
                Text(tr("set.subtitle"))
                    .font(Theme.label(8))
                    .foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 0)
            Text(NotchNews.version)
                .font(Theme.label(9))
                .foregroundStyle(Theme.ink3)
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    /// Búsqueda: mientras se escribe, el sidebar se queda solo con
    /// los apartados que responden; Intro abre el primero y Esc
    /// limpia (flujo de teclado sin tocar el ratón).
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.ink3)
            TextField("", text: $search,
                      prompt: Text(tr("set.search"))
                        .foregroundStyle(Theme.ink3))
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(Theme.ink)
                .onSubmit {
                    if let first = searchResults.first { page = first }
                }
                .onExitCommand { search = "" }
                .accessibilityLabel(tr("set.search"))
                .accessibilityHint(tr("set.searchHint"))
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("set.searchClear"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                .fill(search.isEmpty ? Theme.surfaceHi.opacity(0.6) : Theme.surfaceHi)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                .stroke(Theme.hairlineStrong, lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .onChange(of: search) { _, _ in
            let r = searchResults
            if !r.isEmpty && !r.contains(page) { page = r[0] }
        }
    }

    /// Cabecera de grupo: número de módulo del «rack» + etiqueta y
    /// filete. En gris: el acento se reserva a la fila activa.
    private func groupHeader(_ g: NavGroup, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(String(format: "%02d", index))
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.ink3)
                    .monospacedDigit()
                Text(tr(g.titleKey).uppercased())
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.ink2)
                    .kerning(1.4)
                Spacer(minLength: 0)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }

    /// Fila de una página: barra de acento a la izquierda cuando está
    /// activa, icono y título; con foco de teclado visible.
    private func navRow(_ p: SettingsPage) -> some View {
        let sel = page == p
        let hot = hoveredPage == p
        return Button {
            page = p
        } label: {
            HStack(spacing: 9) {
                // Barra de acento: 3×18, el único indicador de selección.
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(sel ? Theme.accent : Color.clear)
                    .frame(width: 3, height: 18)
                Image(systemName: p.icon)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(sel ? Theme.accent : Theme.ink3)
                Text(tr(p.titleKey))
                    .font(.system(size: 12, weight: sel ? .semibold : .regular))
                    .foregroundStyle(sel ? Theme.ink : Theme.ink2)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    .fill(hot && !sel ? Theme.surfaceHi : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(NavRowStyle(selected: sel, accent: settings.accent))
        .focused($focusedNav, equals: p)
        // Anillo de foco: Tab navega entre apartados y se VE dónde
        // estás (sin esto la navegación por teclado era invisible).
        .overlay {
            if focusedNav == p {
                RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    .stroke(Theme.accent, lineWidth: 2)
                    .padding(-2)
                    .allowsHitTesting(false)
            }
        }
        .onHover { h in if h { hoveredPage = p } else if hoveredPage == p { hoveredPage = nil } }
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
        .accessibilityLabel(tr(p.titleKey))
        .accessibilityAddTraits(sel ? [.isSelected] : [])
    }

    /// Pie: permisos a la vista (clic = ir a su apartado), salida y
    /// garantía local. Filas planas separadas por filetes.
    private var statusFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusRow(ok: axTrusted, label: tr("set.stAx"), target: .alerts)
            statusRow(ok: calService.auth == .granted, label: tr("set.stCal"),
                      target: .connections)
            // Actualizar SIEMPRE a la vista: comprueba GitHub y, si
            // hay un zip más nuevo, lo instala.
            Button {
                checkForUpdate(autoInstall: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: updateIcon)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(updateTint)
                        .frame(width: 14)
                    Text(quickLabel)
                        .font(Theme.label(9))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    // Hueco fijo: el spinner aparece/desaparece sin
                    // que la fila salte de ancho.
                    Group {
                        if update == .checking || update == .working {
                            ProgressView().scaleEffect(0.55)
                        }
                    }
                    .frame(width: 14, height: 14)
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(update == .checking || update == .working)
            .accessibilityLabel(tr("set.updateCheck"))
            .accessibilityHint(updateStatusText)
            Button { confirmQuit() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(hex: "E0574B"))
                        .frame(width: 14)
                    Text(tr("set.quit"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer()
                    // El punto verde de «100% local» comparte la fila
                    // de Terminar (con su ayuda al pasar el ratón).
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                        .help(tr("set.local"))
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("set.quit"))
            .accessibilityHint(tr("set.quitSub"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }

    /// Fila de estado plana: punto, etiqueta y estado a la derecha.
    private func statusRow(ok: Bool, label: String, target: SettingsPage) -> some View {
        let tint = ok ? Color.green : Color(hex: "F2B33D")
        return Button { page = target } label: {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 6, height: 6)
                    .frame(width: 14)
                Text(label)
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Text(ok ? tr("set.stOk") : tr("set.stNeed"))
                    .font(Theme.label(9))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label): \(ok ? tr("set.stOk") : tr("set.stNeed"))")
        .accessibilityHint(tr("set.stHint"))
    }

    // MARK: - Contenido

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThemeModuleHeader(
                index: pageIndex,
                title: tr(page.titleKey),
                subtitle: pageSubtitle,
                trailing: AnyView(closeButton)
            )
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 14)
            ScrollViewReader { sv in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch page {
                        case .general: generalPage
                        case .permissions: permissionsPage
                        case .appearance: appearancePage
                        case .behavior: behaviorPage
                        case .shortcuts: shortcutsPage
                        case .alerts: alertsPage
                        case .connections: connectionsPage
                        case .data: dataPage
                        case .news: newsPage
                        }
                    }
                    // Ancho de lectura: nunca una línea de 800 pt.
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 28)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                    .id(page)
                }
                // Cambiar de apartado vuelve arriba: si no, se quedaba
                // donde había quedado el anterior (y parecía vacío).
                .onChange(of: page) { _, _ in
                    withAnimation(.snappy(duration: 0.2)) { sv.scrollTo(page, anchor: .top) }
                }
            }
        }
    }

    /// Número de módulo (01–09) para el encabezado de la página.
    private var pageIndex: String {
        let i = (SettingsPage.allCases.firstIndex(of: page) ?? 0) + 1
        return String(format: "%02d", i)
    }

    private var closeButton: some View {
        Button {
            SettingsWindowController.shared.hide()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(hoverClose ? Theme.ink : Theme.ink2)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                        .fill(Theme.surfaceHi)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                        .stroke(Theme.hairlineStrong, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoverClose = $0 }
        .accessibilityLabel(tr("set.close"))
        .help(tr("set.close"))
    }

    private var pageSubtitle: String {
        // General lleva la versión; el resto, qué hay en la página
        // (antes todas decían «Todo se aplica al instante»).
        page == .general ? NotchNews.version : tr("set.sub.\(page.rawValue)")
    }

    // MARK: - General

    /// Lo esencial junto: presentación, idioma y arranque. La
    /// fuente de música vive en Conexiones (es una conexión, no una
    /// preferencia general); «Terminar NOTCH» está en el pie del
    /// sidebar, visible siempre.
    private var generalPage: some View {
        VStack(spacing: 12) {
            homePage
            languagePage
            SettingsCard(label: tr("set.startup"), icon: "power", accent: settings.accent) {
                IconToggleRow(icon: "power", label: tr("set.login"), subtitle: tr("set.loginSub"),
                              isOn: $launchLogin, accent: settings.accent) {
                    LaunchAtLogin.set(launchLogin)
                    launchLogin = LaunchAtLogin.isEnabled()
                }
            }
        }
    }

    // MARK: - Permisos (onboarding guiado)

    /// Lo ofrece UNA vez, al abrir Ajustes con algo pendiente de lo
    /// que gating los atajos (Accesibilidad/Input Monitoring). En modo
    /// captura (--screenshot) no se molesta; el botón de la tarjeta lo
    /// abre siempre a mano.
    private func maybeOfferPermWizard() {
        guard !UserDefaults.standard.bool(forKey: "notchPermWizardSeen") else { return }
        guard !CommandLine.arguments.contains("--screenshot") else { return }
        let pending = !ReplyService.shared.isTrusted || !CGPreflightListenEventAccess()
        guard pending else { return }
        UserDefaults.standard.set(true, forKey: "notchPermWizardSeen")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            fputs("NOTCH-WIZARD auto\n", stderr)
            showPermWizard = true
        }
    }

    private var permissionsPage: some View {
        VStack(spacing: 12) {
            SettingsCard(label: tr("perm.wizard"), icon: "wand.and.stars", accent: settings.accent) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("perm.wizardSub"))
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(tr("perm.wizardGo")) { showPermWizard = true }
                        .buttonStyle(NotchPrimaryButton(size: .small, color: settings.accent))
                        .frame(width: SetL.actionW, alignment: .trailing)
                }
                .padding(.horizontal, SetL.rowH).padding(.vertical, 2)
            }
            SettingsCard(label: tr("perm.guide"), icon: "checkmark.shield.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    Text(tr("perm.guideSub"))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, SetL.rowH)
                        .padding(.bottom, 4)
                    let allOk = axTrusted && inputMonitoringOk
                        && (calService.auth == .granted || !settings.useSystemCalendar)
                        && (settings.useLocation || true) // location is optional
                        && (notifGranted == true || !settings.remindersEnabled)
                    HStack(spacing: 10) {
                        Image(systemName: allOk ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(allOk ? Color(hex: "2FBF71") : .orange)
                            .frame(width: SetL.icon, alignment: .center)
                        Text(allOk ? tr("perm.allOk") : tr("perm.somePending"))
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.7))
                        Spacer()
                    }
                    .padding(.horizontal, SetL.rowH)
                    .padding(.bottom, 6)
                    Divider().background(Color.white.opacity(0.07))
                    permRow(icon: "accessibility", title: tr("perm.ax"), desc: tr("perm.axDesc"),
                            ok: axTrusted, action: tr("set.openSettings")) {
                        openPrivacyPane("Privacy_Accessibility")
                    }
                    Divider().background(Color.white.opacity(0.07))
                    permRow(icon: "keyboard.badge.eye", title: tr("perm.input"), desc: tr("perm.inputDesc"),
                            ok: inputMonitoringOk, action: tr("set.openSettings")) {
                        openPrivacyPane("Privacy_ListenEvent")
                    }
                    Divider().background(Color.white.opacity(0.07))
                    permRow(icon: "calendar", title: tr("perm.cal"), desc: tr("perm.calDesc"),
                            ok: calService.auth == .granted,
                            action: calService.auth == .granted ? tr("set.openSettings") : tr("perm.request")) {
                        if calService.auth == .granted { openPrivacyPane("Privacy_Calendars") }
                        else { CalService.shared.requestAccess() }
                    }
                    Divider().background(Color.white.opacity(0.07))
                    permRow(icon: "location.fill", title: tr("perm.loc"), desc: tr("perm.locDesc"),
                            ok: settings.useLocation,
                            action: settings.useLocation ? tr("set.openSettings") : tr("set.on")) {
                        if settings.useLocation { openPrivacyPane("Privacy_LocationServices") }
                        else { settings.useLocation = true }
                    }
                    Divider().background(Color.white.opacity(0.07))
                    permRow(icon: "bell.badge.fill", title: tr("perm.notif"), desc: tr("perm.notifDesc"),
                            ok: notifGranted == true, action: tr("set.openSettings")) {
                        openPrivacyPane("Notifications")
                    }
                }
            }
            // La privacidad se explica junto a los permisos que la tocan.
            aboutPage
        }
        .onAppear { refreshPermissionStatuses() }
    }

    /// Fila de permiso con la retícula común: icono, título+descripción,
    /// estado (columna fija) y botón (columna fija a la derecha).
    private func permRow(icon: String, title: String, desc: String, ok: Bool,
                         action: String, actionFn: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            SetIconBox(icon: icon, accent: settings.accent, on: ok)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.9))
                Text(desc)
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(ok ? tr("perm.status.ok") : tr("perm.status.pending"))
                .font(.notchMono(9))
                .foregroundStyle(ok ? Color(hex: "2FBF71") : .orange)
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(ok ? Color(hex: "2FBF71").opacity(0.12) : Color.orange.opacity(0.12)))
                .frame(width: SetL.statusW, alignment: .center)
            Button(action: actionFn) {
                Text(action).lineLimit(1).minimumScaleFactor(0.8)
            }
            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                .frame(width: SetL.actionW, alignment: .trailing)
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(ok ? tr("perm.status.ok") : tr("perm.status.pending"))")
    }

    private func refreshPermissionStatuses() {
        axTrusted = ReplyService.shared.isTrusted
        inputMonitoringOk = CGPreflightListenEventAccess()
        CalService.shared.refreshStatus()
        if ReminderSystem.available {
            UNUserNotificationCenter.current().getNotificationSettings { s in
                DispatchQueue.main.async { notifGranted = s.authorizationStatus == .authorized }
            }
        } else {
            notifGranted = false
        }
    }

    private func openPrivacyPane(_ pane: String) {
        let urlStr: String
        if pane == "Notifications" {
            urlStr = "x-apple.systempreferences:com.apple.preference.notifications"
        } else {
            urlStr = "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        }
        if let url = URL(string: urlStr) { NSWorkspace.shared.open(url) }
    }

    // MARK: - Apariencia

    private var appearancePage: some View {
        VStack(spacing: 12) {
            SettingsCard(label: tr("set.color"), icon: "paintpalette.fill", accent: settings.accent) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 10) {
                    ForEach(Self.palette, id: \.self) { hex in
                        let sel = settings.accentHex.uppercased() == hex
                        Button {
                            settings.accentHex = hex
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 34, height: 34)
                                    .shadow(color: sel ? Color(hex: hex).opacity(0.7) : .clear, radius: sel ? 8 : 0)
                                if sel {
                                    Circle().stroke(.white, lineWidth: 2).frame(width: 34, height: 34)
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 10) {
                    ZStack {
                        ColorPicker("", selection: Binding(
                            get: { Color(hex: settings.accentHex) },
                            set: { settings.accentHex = $0.hexString }
                        ))
                        .labelsHidden()
                        .frame(width: 34, height: 34)
                        .opacity(0.02)
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Color.white.opacity(0.5))
                            .allowsHitTesting(false)
                    }
                    .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("#" + settings.accentHex.uppercased())
                            .font(.notchMono(12)).foregroundStyle(.white).monospacedDigit()
                        Text(tr("set.color"))
                            .font(.caption2).foregroundStyle(Color.white.opacity(0.4))
                    }
                    Spacer()
                    // Mini-preview del notch con el acento.
                    HStack(spacing: 4) {
                        Circle().fill(settings.accent).frame(width: 8, height: 8)
                        RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.25)).frame(width: 34, height: 6)
                        RoundedRectangle(cornerRadius: 3).fill(settings.accent.opacity(0.7)).frame(width: 20, height: 6)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.5)).stroke(Color.white.opacity(0.12), lineWidth: 1))
                }
                .padding(.top, 8).padding(.horizontal, SetL.rowH)
            }
            SettingsCard(label: tr("set.opacity"), icon: "circle.lefthalf.filled", accent: settings.accent) {
                VStack(spacing: 2) {
                    HStack(spacing: 10) {
                        Text("\(Int(settings.panelOpacity * 100))%")
                            .font(.notchMono(16)).foregroundStyle(settings.accent).monospacedDigit()
                            .frame(width: 56, alignment: .leading)
                        Slider(value: $settings.panelOpacity, in: 0.55...0.95, step: 0.01)
                            .tint(settings.accent)
                    }
                    .padding(.horizontal, SetL.rowH)
                    HStack(spacing: 6) {
                        ForEach(opacityPresets, id: \.self) { v in
                            PresetPill(label: opacityLabel(v), selected: isOpacityPreset(v), accent: settings.accent) {
                                settings.panelOpacity = v
                            }
                        }
                        Spacer()
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.white.opacity(0.45))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.black.opacity(settings.panelOpacity))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.white.opacity(0.2), lineWidth: 1)
                            )
                            .frame(width: 90, height: 18)
                            .overlay(Text("abc").font(.notchMono(8)).foregroundStyle(.white.opacity(0.8)))
                    }
                    .padding(.horizontal, SetL.rowH)
                    .padding(.vertical, SetL.rowV)
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "drop.halffull",
                                  label: tr("set.liquid").capitalized,
                                  subtitle: tr("set.liquidSub"),
                                  isOn: $settings.liquidGlass, accent: settings.accent) {}
                }
            }
            tabsPage
        }
    }

    // MARK: - Pestañas

    private var tabsPage: some View {
        SettingsCard(label: tabsProgressLabel, icon: "menubar.rectangle", accent: settings.accent) {
            VStack(spacing: 6) {
                // Progreso de visibles.
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1)).frame(height: 5)
                        Capsule().fill(settings.accent)
                            .frame(width: geo.size.width * tabsFraction, height: 5)
                    }
                }
                .frame(height: 5)
                .padding(.bottom, 4)
                ForEach(settings.tabOrder, id: \.self) { id in
                    let visible = !settings.hiddenTabs.contains(id)
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(visible ? settings.accent.opacity(0.2) : Color.white.opacity(0.06))
                                .frame(width: 28, height: 28)
                            Image(systemName: NotchTab(rawValue: id)?.icon ?? "gearshape")
                                .font(.system(size: 12))
                                .foregroundStyle(visible ? settings.accent : Color.white.opacity(0.3))
                        }
                        Text(NotchTab(rawValue: id)?.title ?? id)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(visible ? Color.white.opacity(0.9) : Color.white.opacity(0.35))
                            .strikethrough(!visible)
                        Spacer()
                        Button {
                            settings.move(id, by: -1)
                        } label: {
                            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.5))
                        .disabled(settings.tabOrder.first == id)
                        Button {
                            settings.move(id, by: 1)
                        } label: {
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.5))
                        .disabled(settings.tabOrder.last == id)
                        Toggle("", isOn: Binding(
                            get: { visible },
                            set: { settings.setVisible(id, $0) }
                        ))
                        .toggleStyle(NotchToggleStyle(color: settings.accent, mini: true))
                        .labelsHidden()
                    }
                    .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(visible ? 0.05 : 0.02)))
                }
            }
        }
    }

    // MARK: - Comportamiento

    /// Comportamiento: cómo reacciona el panel (ratón, retardo,
    /// tamaño), qué contesta solo y el vault de notas. El arranque
    /// vive en General y el portapapeles en Atajos, junto a su atajo.
    private var behaviorPage: some View {
        VStack(spacing: 12) {
            //1 · Interacción con el notch.
            SettingsCard(label: tr("set.interaction"), icon: "cursorarrow.click.2", accent: settings.accent) {
                VStack(spacing: 2) {
                    IconToggleRow(icon: "cursorarrow.motionlines", label: tr("set.hover"),
                                  subtitle: tr("set.hoverSub"), isOn: $hoverOpen, accent: settings.accent) {
                        UserDefaults.standard.set(hoverOpen, forKey: "notchHoverOpen")
                    }
                    Divider().background(Color.white.opacity(0.07))
                    // Cuánto debe quedarse el ratón antes de abrir
                    // (0 = el histéresis base de0,24 s).
                    DurationRow(icon: "timer", label: tr("set.hoverDelay"), value: $settings.hoverDelay,
                                range: 0...3, step: 1, accent: settings.accent, suffix: " s")
                    Divider().background(Color.white.opacity(0.07))
                    // Por encima de esta altura el contenido hace scroll.
                    DurationRow(icon: "rectangle.topthird.inset.filled", label: tr("set.panelMax"), value: $settings.panelMaxHeight,
                                range: 240...560, step: 20, accent: settings.accent, suffix: " pt")
                }
            }
            //2 · Respuesta automática a los agentes.
            SettingsCard(label: tr("set.autosend"), icon: "paperplane.fill", accent: settings.accent) {
                VStack(spacing: 6) {
                    IconToggleRow(icon: "bolt.fill", label: tr("set.autosend"), subtitle: tr("set.autosendSub"), isOn: $autoSend, accent: settings.accent) {
                        if autoSend, !ReplyService.shared.isTrusted {
                            ReplyService.shared.requestTrust()
                        }
                        ReplyService.shared.autoSendEnabled = autoSend
                        trustState = ReplyService.shared.isTrusted
                    }
                    TrustStatusRow(ok: trustState)
                }
            }
            //3 · Notas: vault de Obsidian.
            SettingsCard(label: tr("set.vault"), icon: "folder.fill", accent: settings.accent) {
                NotchTextField(
                    placeholder: tr("set.vaultPh"), text: $vaultPath,
                    icon: "folder", color: settings.accent, font: .callout,
                    onCommit: {
                        UserDefaults.standard.set(vaultPath, forKey: "notchObsidianVault")
                    }
                )
            }
        }
    }

    // MARK: - Avisos

    /// Todo el ruido en un solo sitio: qué se avisa, cuánto dura y
    /// hacia fuera (Telegram/WhatsApp). Antes repartido entre
    /// Comportamiento y Conexiones.
    private var alertsPage: some View {
        VStack(spacing: 12) {
            // Apartado: qué avisos (sin duraciones mezcladas).
            SettingsCard(label: tr("set.alerts"), icon: "bell.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    IconToggleRow(icon: "music.note", label: tr("set.songToast"), subtitle: tr("set.songToastSub"), isOn: $settings.songToastEnabled, accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "person.fill.checkmark", label: tr("set.agentToast"), subtitle: tr("set.agentToastSub"), isOn: $settings.agentToastEnabled, accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "hand.raised.fill", label: tr("set.waitToast"), subtitle: tr("set.waitToastSub"), isOn: $settings.waitToastEnabled, accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "bell.badge.fill", label: tr("set.reminders"), subtitle: tr("set.remindersSub"), isOn: $settings.remindersEnabled, accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "bubble.left.fill", label: tr("set.msgToast"), subtitle: tr("set.msgToastSub"), isOn: $settings.msgToastEnabled, accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    axRow
                }
            }
            // Apartado: calma. El mismo enfriamiento que usa la píldora
            // de fin y una pausa explícita para toda la sesión.
            SettingsCard(label: tr("set.calm"), icon: "bell.slash.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    AgentCalmRow(accent: settings.accent)
                    Divider().background(Color.white.opacity(0.07))
                    PresetRow(icon: "hourglass", label: tr("set.calmCooldown"),
                              subtitle: tr("set.calmCooldownSub"),
                              options: [("—", 0), ("1 min", 60),
                                        ("3 min", 180), ("10 min", 600)],
                              value: $settings.agentCooldownSeconds,
                              accent: settings.accent)
                }
            }
            // Apartado: cuánto dura cada aviso.
            SettingsCard(label: tr("set.durations"), icon: "stopwatch.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    DurationRow(icon: "music.note", label: tr("set.durSong"), value: $settings.songToastSeconds, accent: settings.accent)
                    Divider().background(Color.white.opacity(0.07))
                    DurationRow(icon: "checkmark.circle.fill", label: tr("set.durAgent"), value: $settings.agentToastSeconds, accent: settings.accent)
                    Divider().background(Color.white.opacity(0.07))
                    DurationRow(icon: "hand.raised.fill", label: tr("set.durWait"), value: $settings.waitToastSeconds, range: 3...15, accent: settings.accent)
                }
            }
            // Notificaciones externas: Telegram (envía) y WhatsApp (abre).
            SettingsCard(label: tr("set.notifExt"), icon: "paperplane.fill", accent: settings.accent) {
                VStack(alignment: .leading, spacing: 10) {
                    IconToggleRow(icon: "paperplane.fill", label: tr("set.tgTitle"),
                                  isOn: Binding(get: { ExternalNotify.shared.tgEnabled },
                                                set: { ExternalNotify.shared.tgEnabled = $0 }),
                                  accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    HStack(spacing: 6) {
                        NotchTextField(
                            placeholder: tr("set.tgToken"), text: $tgToken,
                            icon: "key.fill", color: settings.accent, font: .caption,
                            onCommit: { ExternalNotify.shared.setToken(tgToken) })
                        NotchTextField(
                            placeholder: tr("set.tgChat"), text: $tgChat,
                            icon: "number", color: settings.accent, font: .caption,
                            onCommit: { ExternalNotify.shared.tgChatId = tgChat })
                    }
                    HStack(spacing: 8) {
                        Button(tr("set.tgTest")) { testTelegram() }
                            .buttonStyle(NotchPrimaryButton(size: .small, color: settings.accent))
                        if !tgStatus.isEmpty {
                            HStack(spacing: 4) {
                                Circle().fill(tgOk ? Color.green : Color(hex: "E0574B"))
                                    .frame(width: 6, height: 6)
                                Text(tgStatus).font(.notchMono(10)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, SetL.rowH)
                    Divider().background(Color.white.opacity(0.07))
                    // Qué eventos salen por Telegram.
                    IconToggleRow(icon: "checkmark.circle.fill", label: tr("set.agentToast"),
                                  isOn: Binding(get: { ExternalNotify.shared.tgEvtDone },
                                                set: { ExternalNotify.shared.tgEvtDone = $0 }),
                                  accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "hand.raised.fill", label: tr("set.waitToast"),
                                  isOn: Binding(get: { ExternalNotify.shared.tgEvtWaiting },
                                                set: { ExternalNotify.shared.tgEvtWaiting = $0 }),
                                  accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "bell.badge.fill", label: tr("set.reminders"),
                                  isOn: Binding(get: { ExternalNotify.shared.tgEvtReminder },
                                                set: { ExternalNotify.shared.tgEvtReminder = $0 }),
                                  accent: settings.accent) {}
                    Divider().background(Color.white.opacity(0.07))
                    // WhatsApp: sin API personal, solo abre el chat.
                    IconToggleRow(icon: "bubble.left.fill", label: tr("set.waOpen"),
                                  subtitle: tr("set.waOpenSub"),
                                  isOn: $waOpen, accent: settings.accent) {
                        ExternalNotify.shared.waOpenDone = waOpen
                    }
                    HStack(spacing: 6) {
                        Button(tr("set.waTest")) { ExternalNotify.shared.openWhatsApp(tr("set.testMsg")) }
                            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                        Spacer()
                    }
                    .padding(.leading, SetL.icon + SetL.rowH + 10)
                    Text(tr("set.notifHint"))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Música

    private var musicPage: some View {
        SettingsCard(label: tr("set.source"), icon: "music.note", accent: settings.accent) {
            HStack(spacing: 8) {
                SourceCard(title: tr("focus.auto"), icon: "sparkles", sel: settings.musicSource == "auto", accent: settings.accent) {
                    settings.musicSource = "auto"
                }
                SourceCard(title: "Music", icon: "music.note", sel: settings.musicSource == "Music", accent: settings.accent) {
                    settings.musicSource = "Music"
                }
                SourceCard(title: "Spotify", icon: "waveform", sel: settings.musicSource == "Spotify", accent: settings.accent) {
                    settings.musicSource = "Spotify"
                }
            }
        }
    }

    // MARK: - Portapapeles

    private var clipboardPage: some View {
        SettingsCard(label: tr("set.clipboard"), icon: "clipboard.fill", accent: settings.accent) {
            VStack(spacing: 2) {
                IconToggleRow(icon: "doc.on.clipboard.fill", label: tr("set.clipAutoPaste"), subtitle: tr("set.clipAutoPasteSub"), isOn: $settings.clipAutoPaste, accent: settings.accent) {
                    if settings.clipAutoPaste, !ReplyService.shared.isTrusted {
                        ReplyService.shared.requestTrust()
                    }
                    trustState = ReplyService.shared.isTrusted
                }
                TrustStatusRow(ok: trustState)
                Divider().background(Color.white.opacity(0.07))
                DurationRow(icon: "list.number", label: tr("set.clipMax"), value: $settings.clipMax, range: 10...100, step: 5, accent: settings.accent, suffix: "")
                Divider().background(Color.white.opacity(0.07))
                // Permiso de entrada para el atajo global, como una
                // fila más (antes una tarjeta entera para una línea).
                HStack(spacing: 10) {
                    SetIconBox(icon: "keyboard.fill", accent: settings.accent, on: inputMonitoringOk)
                    Text(tr("set.inputMon"))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(action: openPrivacySettings) {
                        Text(tr("set.openSettings")).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                        .frame(width: SetL.actionW, alignment: .trailing)
                }
                .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
            }
        }
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Atajos

    /// Atajos globales configurables: doble toque de la tecla elegida.
    private var shortcutsPage: some View {
        VStack(spacing: 12) {
            SettingsCard(label: tr("set.hkGlobal"), icon: "keyboard.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    Text(tr("set.hkGlobalSub"))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 4)
                    ForEach(Array(HotkeyAction.allCases.enumerated()), id: \.element.id) { idx, action in
                        hotkeyRow(action, duplicates: duplicateKeys)
                        if idx < HotkeyAction.allCases.count - 1 {
                            Divider().background(Color.white.opacity(0.07))
                        }
                    }
                    if !duplicateKeys.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.orange)
                            Text(tr("set.hkDupHint"))
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.55))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, SetL.rowH).padding(.top, 4)
                        .accessibilityLabel(tr("set.hkDupHint"))
                    }
                    Divider().background(Color.white.opacity(0.07))
                    // Nota rápida (⌥ derecho): no es configurable como
                    // doble toque, pero sí se puede activar/desactivar.
                    IconToggleRow(icon: "hand.raised.fill",
                                  label: tr("set.hkNote"),
                                  subtitle: tr("set.hkNoteSub"),
                                  isOn: $settings.quickNoteHotkeyEnabled,
                                  accent: settings.accent) { }
                }
            }
            // El portapapeles vive con su atajo (antes en Comportamiento).
            clipboardPage
            // Crear atajos: lanza la app Atajos de macOS con las
            // acciones de NOTCH (App Intents) disponibles para encadenar.
            SettingsCard(label: tr("set.hkCreate"), icon: "plus.circle.fill", accent: settings.accent) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("set.hkCreateSub"))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        ForEach(Self.shortcutIntents, id: \.self) { key in
                            Text(tr(key))
                                .font(.notchMono(9))
                                .foregroundStyle(Color.white.opacity(0.7))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                        }
                    }
                    HStack {
                        Spacer()
                        Button(tr("set.hkCreateOpen")) { openShortcutsApp() }
                            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                    }
                }
            }
        }
        .onDisappear { stopKeyRecording() }
    }

    /// Acciones de NOTCH que aparecen en la app Atajos (App Intents).
    private static let shortcutIntents: [String] = [
        "hk.action.examMode", "hk.action.focusTimer", "hk.action.toggleAwake",
        "hk.action.togglePanel", "hk.action.agentStatus",
    ]

    /// Abre la app Atajos de macOS (esquema `shortcuts://`).
    private func openShortcutsApp() {
        fputs("NOTCH-SHORTCUTS abrir\n", stderr)
        if let url = URL(string: "shortcuts://"), NSWorkspace.shared.open(url) { return }
        // Sin esquema registrado: binario directo (si no está, aviso).
        let app = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        if !NSWorkspace.shared.open(app) {
            let a = NSAlert()
            a.messageText = tr("set.hkCreate")
            a.informativeText = tr("set.hkCreateNone")
            a.addButton(withTitle: tr("set.ok"))
            a.runModal()
        }
    }

    private func hotkeyRow(_ action: HotkeyAction, duplicates: Set<String> = []) -> some View {
        let enabled = Binding<Bool>(
            get: { settings.globalHotkeysOn[action.rawValue] ?? action.defaultEnabled },
            set: { settings.globalHotkeysOn[action.rawValue] = $0; HotkeyManager.shared.reload() }
        )
        let key = settings.globalHotkeys[action.rawValue] ?? action.defaultKey
        let recording = recordingAction == action
        // Misma tecla en dos acciones: solo dispara la primera. Se
        // marca en ámbar para que se vea el conflicto sin abrir nada.
        let normKey = HotkeyBinding.parse(key)?.canonical ?? key.lowercased()
        let dup = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && duplicates.contains(normKey)
        // Una sola línea con columnas fijas (tecla, Asignar, Quitar y
        // toggle): antes la segunda línea se indentaba a mano y cada
        // botón cambiaba de sitio según tuviera tecla o no.
        return HStack(spacing: 8) {
            SetIconBox(icon: action.icon, accent: settings.accent, on: enabled.wrappedValue)
            Text(tr(action.titleKey))
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            if dup {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.orange)
                    .help(tr("set.hkDup"))
            }
            Text(hotkeyLabel(action: action, key: key))
                .font(.notchMono(10))
                .foregroundStyle(dup ? .orange : settings.accent)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill((dup ? Color.orange : settings.accent).opacity(0.12)))
                .overlay(Capsule().stroke((dup ? Color.orange : settings.accent).opacity(0.35), lineWidth: 1))
                .frame(width: SetL.keyW, alignment: .center)
                .help(dup ? tr("set.hkDup") : hotkeyLabel(action: action, key: key))
            Button(recording ? tr("set.hkListening") : tr("set.hkSet")) {
                if recording { stopKeyRecording() } else { startKeyRecording(for: action) }
            }
            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
            .frame(width: 84, alignment: .center)
            Button(tr("set.hkClear")) {
                settings.globalHotkeys[action.rawValue] = ""
                if action == .clipboard { settings.clipHotkeyKey = "" }
                HotkeyManager.shared.reload()
            }
            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
            .frame(width: 64, alignment: .center)
            .opacity(key.isEmpty ? 0 : 1)
            .disabled(key.isEmpty)
            Toggle("", isOn: enabled)
                .toggleStyle(NotchToggleStyle(color: settings.accent, mini: true))
                .labelsHidden()
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
    }

    private func hotkeyLabel(action: HotkeyAction, key: String) -> String {
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return action == .clipboard ? tr("set.hkKey⌘") : tr("set.hkUnassigned")
        }
        // Acorde (⌘⌥V…): una pulsación; tecla suelta: doble toque.
        if let b = HotkeyBinding.parse(key), b.isChord { return b.display }
        return "«\(key)» ×2"
    }

    /// Atajos asignados a más de una acción (canónicos en minúsculas):
    /// solo dispara la primera, así que se marcan en ámbar. Los vacíos
    /// no cuentan (el legado doble-⌘ no colisiona con letras).
    private var duplicateKeys: Set<String> {
        var seen = Set<String>()
        var dup = Set<String>()
        for a in HotkeyAction.allCases {
            let raw = settings.globalHotkeys[a.rawValue] ?? a.defaultKey
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let k = HotkeyBinding.parse(raw)?.canonical ?? raw.lowercased()
            if !seen.insert(k).inserted { dup.insert(k) }
        }
        return dup
    }

    /// Grabador local: consume la próxima pulsación; Esc cancela.
    ///
    /// - Sin modificadores: guarda la tecla suelta (doble toque).
    /// - Con ⌘/Ctrl/⌥/⇧: guarda el acorde (`cmd+opt+v`, una pulsación).
    private func startKeyRecording(for action: HotkeyAction) {
        stopKeyRecording()
        recordingAction = action
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            let mods = ev.modifierFlags
            let plain = !mods.contains(.command) && !mods.contains(.control)
                && !mods.contains(.option) && !mods.contains(.shift)
            // Esc pelao cancela; con modificadores es un acorde válido.
            if ev.keyCode == 53 && plain {
                self.stopKeyRecording()
                return nil
            }
            guard let ch = ev.charactersIgnoringModifiers, !ch.isEmpty else { return nil }
            let hasMods = !plain
            var k = String(ch.prefix(1)).lowercased()
            if k == " " { k = "space" }
            guard HotkeyBinding.normKey(k) != nil else { return nil }
            let value: String
            if hasMods {
                var parts: [String] = []
                if mods.contains(.command) { parts.append("cmd") }
                if mods.contains(.control) { parts.append("ctrl") }
                if mods.contains(.option) { parts.append("opt") }
                if mods.contains(.shift) { parts.append("shift") }
                parts.append(k)
                value = parts.joined(separator: "+")
            } else {
                value = k
            }
            self.settings.globalHotkeys[action.rawValue] = value
            self.settings.globalHotkeysOn[action.rawValue] = true
            if action == .clipboard {
                // Fuente única: el legado leía estas dos claves y el
                // gestor nuevo ya no las necesita, pero se mantienen
                // sincronizadas para no dejar dos verdades distintas.
                self.settings.clipHotkeyKey = value
                self.settings.clipHotkeyEnabled = true
            }
            HotkeyManager.shared.reload()
            self.stopKeyRecording()
            return nil
        }
    }

    private func stopKeyRecording() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        recordingAction = nil
    }

    // MARK: - Conexiones

    private var connectionsPage: some View {
        VStack(spacing: 12) {
            SettingsCard(label: tr("set.connections"), icon: "link", accent: settings.accent) {
                VStack(spacing: 2) {
                    ConnRow(
                        icon: "calendar", title: tr("set.appleCal"), subtitle: tr("set.appleCalSub"),
                        status: calService.auth == .granted ? tr("set.connected") : tr("set.disconnected"),
                        ok: calService.auth == .granted,
                        actionTitle: tr("set.connect"), accent: settings.accent
                    ) {
                        CalService.shared.requestAccess()
                    }
                    Divider().background(Color.white.opacity(0.07))
                    IconToggleRow(icon: "calendar.badge.checkmark", label: tr("set.useSystemCal"), subtitle: tr("set.useSystemCalSub"), isOn: $settings.useSystemCalendar, accent: settings.accent) {}
                }
            }
            SettingsCard(label: tr("set.location"), icon: "location.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    ConnRow(
                        icon: "location.fill", title: tr("set.location"), subtitle: tr("set.locationSub"),
                        status: settings.useLocation ? tr("set.on") : tr("set.off"),
                        ok: settings.useLocation,
                        actionTitle: settings.useLocation ? tr("set.off") : tr("set.on"), accent: settings.accent
                    ) {
                        settings.useLocation.toggle()
                    }
                    Divider().background(Color.white.opacity(0.07))
                    HStack(spacing: 10) {
                        SetIconBox(icon: "thermometer.medium", accent: settings.accent)
                        Text(tr("set.tempUnit"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.9))
                        Spacer()
                        NotchSegments(
                            selection: $settings.tempUnit,
                            options: [("C", "°C"), ("F", "°F")],
                            color: settings.accent
                        )
                    }
                    .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
                }
            }
            SettingsCard(label: tr("set.externalCals"), icon: "envelope.fill", accent: settings.accent) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("set.externalCalsSub"))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button("Google") { openInternetAccounts() }
                            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                        Button("Outlook") { openInternetAccounts() }
                            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                        Button("Exchange") { openInternetAccounts() }
                            .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                    }
                }
            }
            // Fuente de música: es una conexión con el reproductor,
            // no una preferencia general (antes vivía en General).
            musicPage
        }
        .onAppear {
            CalService.shared.refreshStatus()
            tgToken = ExternalNotify.shared.token ?? ""
            tgChat = ExternalNotify.shared.tgChatId
            waOpen = ExternalNotify.shared.waOpenDone
        }
    }

    private func testTelegram() {
        ExternalNotify.shared.send(tr("set.testMsg"), event: .done, force: true) { ok in
            tgOk = ok
            tgStatus = ok ? tr("set.tgOk") : tr("set.tgFail")
        }
    }

    private func openInternetAccounts() {
        // Cuentas de Internet: lo sincronizado aparece en Calendario.
        if let url = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Datos

    private var dataPage: some View {
        VStack(spacing: 12) {
            SettingsCard(label: tr("set.retention"), icon: "clock.fill", accent: settings.accent) {
                VStack(spacing: 2) {
                    HStack(spacing: 10) {
                        SetIconBox(icon: "clock.fill", accent: settings.accent)
                        Text(tr("set.retention"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.9))
                        Spacer(minLength: 8)
                        ForEach(retentionPresets, id: \.self) { d in
                            PresetPill(label: tr("set.days", d), selected: Int(settings.historyDays) == d, accent: settings.accent) {
                                settings.historyDays = Double(d)
                            }
                        }
                    }
                    .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
                    Divider().background(Color.white.opacity(0.07))
                    DurationRow(icon: "slider.horizontal.3", label: tr("set.retentionCustom"), value: $settings.historyDays, range: 7...365, step: 7, accent: settings.accent, suffix: "")
                }
            }
            SettingsCard(label: tr("set.storage"), icon: "externaldrive.fill", accent: settings.accent) {
                HStack {
                    Text(storageSize)
                        .font(.notchMono(20)).foregroundStyle(.white).monospacedDigit()
                    Text(tr("set.storage"))
                        .font(.caption).foregroundStyle(Color.white.opacity(0.45))
                    Spacer()
                    Button(role: .destructive) { confirmClearData() } label: {
                        Text(tr("set.clear"))
                    }
                    .buttonStyle(NotchGhostButton(size: .small))
                }
                Text(dataSummary)
                    .font(.notchMono(9)).foregroundStyle(Color.white.opacity(0.4))
            }
            // Mantimiento: actualizar desde GitHub o desinstalar.
            // Va antes que el texto legal: es lo que se usa, no lo que se lee.
            updateCard
            uninstallCard
            // Legal al final de Datos; la privacidad vive en Permisos,
            // junto a los permisos que la tocan.
            termsPage
        }
    }

    // MARK: - Mantimiento (GitHub)

    /// ¿Se puede auto-instalar? Solo si la app vive en Aplicaciones:
    /// sustituir un build de desarrollo no tendría sentido.
    private var canAutoUpdate: Bool {
        NotchUpdater.canAutoInstall
    }

    private var updateStatusText: String {
        switch update {
        case .idle: return tr("set.updateHint")
        case .checking: return tr("set.updateChecking")
        case .working: return tr("set.updateWorking")
        case .upToDate: return tr("set.updateNone")
        case .noInstall: return tr("set.updateNoInstall")
        case .release(let tag): return tr("set.updateNew", tag)
        case .commits(let date): return tr("set.updateCommits", date)
        case .failed: return tr("set.updErr")
        }
    }

    /// Texto del botón del pie: en reposo la ACCIÓN («Buscar
    /// actualización»); una vez comprobado, el resultado.
    private var quickLabel: String {
        update == .idle ? tr("set.updateCheck") : updateStatusText
    }

    /// Icono y color del botón de actualizar del pie según el estado.
    private var updateIcon: String {
        switch update {
        case .release: return "arrow.down.circle.fill"
        case .upToDate: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private var updateTint: Color {
        switch update {
        case .release, .upToDate: return Color(hex: "2FBF71")
        case .failed: return Color(hex: "E0574B")
        default: return settings.accent
        }
    }

    /// Actualizaciones: compara con GitHub y ofrece instalar.
    private var updateCard: some View {
        SettingsCard(label: tr("set.update"), icon: "arrow.triangle.2.circlepath", accent: settings.accent) {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(settings.accent)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(settings.accent.opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppVersion.current)
                        .font(.notchMono(12)).foregroundStyle(.white).monospacedDigit()
                    Text(updateStatusText)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Group {
                    switch update {
                    case .checking, .working:
                        ProgressView().scaleEffect(0.7).frame(width: 20, height: 20)
                    case .release:
                        Button(action: installUpdate) {
                            Text(tr("set.updateDo")).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(NotchPrimaryButton(size: .small, color: Color(hex: "2FBF71")))
                    case .commits:
                        Button(action: openGitHub) {
                            Text(tr("set.updateSee")).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                    default:
                        Button(action: { checkForUpdate() }) {
                            Text(tr("set.updateCheck")).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                    }
                }
                .frame(width: 128, alignment: .trailing)
            }
        }
    }

    /// Desinstalar: borra la app (y opcionalmente los datos).
    private var uninstallCard: some View {
        SettingsCard(label: tr("set.uninstall"), icon: "trash", accent: settings.accent) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Bundle.main.bundleURL.path)
                        .font(.notchMono(10)).foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(1).truncationMode(.middle)
                    Text(tr("set.uninstallHint"))
                        .font(.caption2).foregroundStyle(Color.white.opacity(0.4))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(action: confirmUninstall) {
                    Text(tr("set.uninstallGo")).lineLimit(1).minimumScaleFactor(0.8)
                }
                .buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "E0574B")))
                    .frame(width: SetL.actionW, alignment: .trailing)
            }
        }
    }

    /// Comprueba GitHub. Con `autoInstall` y un release más nuevo,
    /// instala directo (así lo hace el botón del pie y el menú de
    /// barra); sin él, solo ofrece el botón «Actualizar» en Datos.
    private func checkForUpdate(autoInstall: Bool = false) {
        update = .checking
        NotchUpdater.check { outcome in
            DispatchQueue.main.async {
                switch outcome {
                case .upToDate:
                    self.update = .upToDate
                case .release(let rel):
                    guard self.canAutoUpdate else { self.update = .noInstall; return }
                    self.pendingRelease = rel
                    if autoInstall {
                        self.installUpdate()
                    } else {
                        self.update = .release(rel.tag_name)
                    }
                case .commits(let date):
                    self.update = .commits(NotchUpdater.dateLabel(date))
                case .failure:
                    self.update = .failed("")
                }
            }
        }
    }

    private func installUpdate() {
        guard let rel = pendingRelease else { return }
        update = .working
        NotchUpdater.install(rel) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let app):
                    fputs("NOTCH-UPD instalada → \(app.path)\n", stderr)
                    // El binario nuevo relanza la app cuando ésta salga.
                    NotchUpdater.relaunch(installing: app)
                    NSApp.terminate(nil)
                case .failure(let f):
                    fputs("NOTCH-UPD fallo \(f)\n", stderr)
                    self.update = .failed("")
                }
            }
        }
    }

    private func openGitHub() {
        NSWorkspace.shared.open(NotchUpdater.repoURL)
    }

    /// Fecha corta y legible para el estado («1 dic, 13:42»).
    private static func dateLabel(_ d: Date) -> String {
        NotchUpdater.dateLabel(d)
    }

    private func confirmUninstall() {
        notchHidePanelForDialog()
        let a = NSAlert()
        a.messageText = tr("set.uninstallAsk", Bundle.main.bundleURL.path)
        a.informativeText = tr("set.uninstallHint")
        a.addButton(withTitle: tr("set.uninstallGo"))          //1 (por defecto)
        a.addButton(withTitle: tr("set.uninstallWipe"))        //2
        a.addButton(withTitle: tr("mac.cancel"))               //3
        switch a.runModal() {
        case .alertFirstButtonReturn: uninstall(wipeData: false)
        case .alertSecondButtonReturn: uninstall(wipeData: true)
        default: break
        }
    }

    /// Borra el bundle de la app (se puede con la app abierta) y
    /// opcionalmente los datos, luego sale.
    private func uninstall(wipeData: Bool) {
        let bundle = Bundle.main.bundleURL
        do {
            try FileManager.default.removeItem(at: bundle)
            if wipeData {
                let data = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/NOTCH")
                try? FileManager.default.removeItem(at: data)
            }
            // Sin el lanzamiento automático, el ítem de login quedaría
            // apuntando a un archivo que ya no existe.
            LaunchAtLogin.set(false)
            fputs("NOTCH-UNINSTALL ok \(bundle.path) datos=\(wipeData)\n", stderr)
        } catch {
            fputs("NOTCH-UNINSTALL fallo: \(error.localizedDescription)\n", stderr)
            let e = NSAlert()
            e.messageText = tr("set.uninstallFail", error.localizedDescription)
            e.addButton(withTitle: tr("mac.cancel"))
            e.runModal()
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: - Idioma

    private var languagePage: some View {
        SettingsCard(label: tr("set.language"), icon: "globe", accent: settings.accent) {
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("set.languageSub"))
                    .font(.caption2).foregroundStyle(Color.white.opacity(0.45))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(NotchLang.allCases, id: \.self) { lang in
                        let sel = settings.langCode == lang.rawValue
                        Button {
                            settings.langCode = lang.rawValue
                        } label: {
                            HStack(spacing: 8) {
                                Text(lang.rawValue.uppercased())
                                    .font(.notchMono(11)).foregroundStyle(sel ? .white : settings.accent)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Capsule().fill(sel ? settings.accent : settings.accent.opacity(0.15)))
                                Text(lang.label)
                                    .font(.system(size: 12, weight: sel ? .semibold : .regular))
                                    .foregroundStyle(sel ? .white : Color.white.opacity(0.75))
                                Spacer()
                                if sel {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(settings.accent).font(.system(size: 14))
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(sel ? settings.accent.opacity(0.12) : Color.white.opacity(0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(sel ? settings.accent.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Privacidad

    private var aboutPage: some View {
        SettingsCard(label: tr("set.privacy"), icon: "lock.fill", accent: settings.accent) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.green.opacity(0.15)).frame(width: 36, height: 36)
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 16)).foregroundStyle(.green)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tr("set.local")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        Text("~/Library/Application Support/NOTCH")
                            .font(.notchMono(8)).foregroundStyle(Color.white.opacity(0.4))
                    }
                }
                privSection("priv.data", "priv.dataBody")
                privDivider
                privSection("priv.permissions", "priv.permissionsBody")
                privDivider
                privSection("priv.network", "priv.networkBody")
                privDivider
                privSection("priv.storage", "priv.storageBody")
            }
        }
    }

    private var privDivider: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
    }

    /// Estado del permiso de Accesibilidad. Sin él NOTCH NO ve los
    /// banners de WhatsApp/Telegram (MsgSniffer), y antes estaba
    /// escondido en el subtítulo de un interruptor: nadie sabía por
    /// qué no llegaba nada.
    private var axRow: some View {
        HStack(spacing: 10) {
            SetIconBox(icon: axTrusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                       accent: axTrusted ? Color.green : Color(hex: "F2B33D"))
            VStack(alignment: .leading, spacing: 1) {
                Text(tr(axTrusted ? "set.axOk" : "set.axNeed"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.9))
                Text(tr(axTrusted ? "set.axOkSub" : "set.axNeedSub"))
                    .font(.caption2).foregroundStyle(Color.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            // Hueco fijo: concedido muestra el estado y pendiente el
            // botón, sin que la fila salte entre ambos estados.
            if axTrusted {
                Text(tr("perm.status.ok"))
                    .font(.notchMono(9))
                    .foregroundStyle(Color.green)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.12)))
                    .frame(width: SetL.statusW, alignment: .center)
            } else {
                Button(tr("set.axGrant")) { grantAX() }
                    .buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "F2B33D")))
                    .frame(width: SetL.statusW, alignment: .trailing)
            }
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(tr(axTrusted ? "set.axOk" : "set.axNeed")): \(axTrusted ? tr("perm.status.ok") : tr("perm.status.pending"))")
    }

    /// Pide el permiso y abre el panel exacto de Ajustes (si la app
    /// ya estaba en la lista con el interruptor apagado, el diálogo
    /// del sistema no aparece: el panel es lo que siempre funciona).
    private func grantAX() {
        _ = ReplyService.shared.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Apartado de texto: rótulo mono + párrafo.
    private func privSection(_ title: String, _ body: String) -> some View {        VStack(alignment: .leading, spacing: 4) {
            Text(tr(title).capitalized)
                .font(.notchMono(10))
                .foregroundStyle(settings.accent.opacity(0.9))
                .kerning(1)
            Text(tr(body))
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.65))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Inicio

    private var homePage: some View {
        VStack(spacing: 12) {
            SettingsCard(label: "NOTCH", icon: "house.fill", accent: settings.accent) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(LinearGradient(colors: [settings.accent, settings.accent.opacity(0.6)],
                                                     startPoint: .top, endPoint: .bottom))
                                .frame(width: 40, height: 40)
                                .shadow(color: settings.accent.opacity(0.4), radius: 10, y: 3)
                            Image(systemName: "rectangle.topthird.inset.filled")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("NOTCH")
                                    .font(.notchMono(15)).foregroundStyle(.white).kerning(2)
                                Text(NotchNews.version)
                                    .font(.notchMono(9)).foregroundStyle(settings.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(settings.accent.opacity(0.15)))
                            }
                            Text(tr("home.tagline"))
                                .font(.caption2).foregroundStyle(Color.white.opacity(0.5))
                        }
                    }
                    Text(tr("home.body"))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Los enlaces van alineados a la derecha, como el resto
            // de acciones (antes una tarjeta entera para dos botones
            // sueltos a la izquierda, y otra de relleno con la lista
            // de funciones que ya ocupaba la propia página).
            SettingsCard(label: tr("home.links"), icon: "link", accent: settings.accent) {
                HStack(spacing: 8) {
                    Spacer()
                    Button { openURL("https://github.com/adrian-9559/NOTCH") } label: {
                        Label("GitHub", systemImage: "link")
                    }
                    .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                    Button { openURL("https://github.com/adrian-9559/NOTCH/issues") } label: {
                        Label(tr("home.issues"), systemImage: "exclamationmark.bubble")
                    }
                    .buttonStyle(NotchGhostButton(size: .small, tint: settings.accent))
                }
                .padding(.horizontal, SetL.rowH)
            }
        }
    }

    private func openURL(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    // MARK: - Novedades

    private var newsPage: some View {
        VStack(spacing: 16) {
            ForEach(NotchNews.releases) { r in
                SettingsCard(label: r.version, icon: "newspaper.fill", accent: settings.accent) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(r.date)
                            .font(.notchMono(9))
                            .foregroundStyle(Color.white.opacity(0.4))
                        ForEach(r.bullets, id: \.self) { key in
                            HStack(alignment: .top, spacing: 7) {
                                Circle().fill(settings.accent).frame(width: 4, height: 4).padding(.top, 5)
                                Text(tr(key))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.white.opacity(0.75))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Condiciones de uso

    private var termsPage: some View {
        SettingsCard(label: tr("set.terms"), icon: "doc.text.fill", accent: settings.accent) {
            VStack(alignment: .leading, spacing: 10) {
                let clauses = ["terms.t1", "terms.t2", "terms.t3", "terms.t4", "terms.t5", "terms.t6"]
                ForEach(Array(clauses.enumerated()), id: \.offset) { i, key in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(i + 1).")
                            .font(.notchMono(10))
                            .foregroundStyle(settings.accent)
                            .frame(width: 16, alignment: .trailing)
                        Text(tr(key))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.7))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Acciones datos

    /// Paleta de acentos:6 originales + 12 más, en 3 filas de 6.
    /// Se conservan los 6 primeros en su sitio para no mover el color
    /// que el usuario ya tenga seleccionado de fila.
    static let palette = [
        // Originales
        "A550A7", "7C5CFF", "2F9E6E", "D9A514", "E0574B", "3E8BD8",
        // Cálidos + fríos
        "E85D8C", "E07B39", "9B5DE5", "4A6CF7", "35B0C7", "6BBF59",
        // Teal, rosa, lila, verde, celeste y un neutro cálido
        "1FA7A0", "F06292", "BB6BD9", "27AE60", "56CCF2", "A2845E",
    ]
    private var opacityPresets: [Double] { [0.65, 0.82, 0.95] }

    private func opacityLabel(_ v: Double) -> String {
        "\(Int(v * 100))%"
    }

    private func isOpacityPreset(_ v: Double) -> Bool {
        abs(settings.panelOpacity - v) < 0.005
    }

    private var retentionPresets: [Int] { [30, 90, 180, 365] }

    private var dataSummary: String {
        let nt = NotchContext.shared.tasks.tasks.count
        let ne = HistoryStore.shared.events.count
        return "\(nt) tasks · \(ne) events"
    }

    /// «9 / máx 9»: el tope real lo da la geometría del notch
    /// (NavLayout), no el total de pestañas — así se ve por qué una
    /// pestaña no aparece en la navbar.
    private var tabsProgressLabel: String {
        "\(settings.visibleOrder.count) / \(tr("set.tabsMax", currentNavCapacity().left + currentNavCapacity().right))"
    }

    private var tabsFraction: CGFloat {
        let maxVisible = max(1, currentNavCapacity().left + currentNavCapacity().right)
        return min(1, CGFloat(settings.visibleOrder.count) / CGFloat(maxVisible))
    }

    private func refreshStorageSize() {
        DispatchQueue.global(qos: .utility).async {
            let dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/NOTCH").path
            let kb = JunkStore.duKB([dir])
            let s = kb >= 1_048_576
                ? String(format: "%.1f GB", Double(kb) / 1_048_576)
                : String(format: "%.1f MB", Double(kb) / 1024)
            DispatchQueue.main.async { storageSize = s }
        }
    }

    private func confirmClearData() {
        let a = NSAlert()
        a.messageText = tr("set.clearTitle")
        a.informativeText = tr("set.clearBody")
        a.addButton(withTitle: tr("set.clearOk"))
        a.addButton(withTitle: tr("mac.cancel"))
        if a.runModal() == .alertFirstButtonReturn {
            HistoryStore.shared.reset()
            NotchContext.shared.tasks.clearAll()
            refreshStorageSize()
        }
    }

    /// Termina el proceso de NOTCH (mismo aviso que «Terminar» en la
    /// pestaña Mac, pero saliendo de la app entera).
    private func confirmQuit() {
        let a = NSAlert()
        a.messageText = tr("set.quitTitle")
        a.informativeText = tr("set.quitBody")
        a.addButton(withTitle: tr("mac.termOk"))
        a.addButton(withTitle: tr("mac.cancel"))
        if a.runModal() == .alertFirstButtonReturn {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - Piezas del rediseño

/// Fila de navegación del sidebar. Sin estilo propio, Tab no dejaba
/// ver POR DÓNDE ibas: ahora el foco de teclado dibuja su anillo
/// (requisito de accesibilidad) y la pulsación atenúa la fila.
private struct NavRowStyle: ButtonStyle {
    var selected: Bool
    var accent: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Tarjeta de sección plana: rótulo mono, filete y superficie única
/// (sin degradados, sin sombras, sin cajas dentro de cajas).
private struct SettingsCard<Content: View>: View {
    var label: String
    var icon: String
    var accent: Color
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                    // Cabecera en gris: el acento queda para el estado.
                    .foregroundStyle(Theme.ink3)
                Text(label.uppercased())
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.ink3)
                    .kerning(1.2)
                Spacer()
            }
            .padding(.bottom, 6)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
    }
}

/// Retícula común de TODAS las filas de Ajustes: icono de 28,
/// mismo relleno horizontal/vertical y columnas finales de ancho
/// fijo (estado96, botón88). Con esto, toggles, steppers, botones y
/// estados caen siempre en la misma columna derecha en vez de que
/// cada fila tenga su propio padding e icono.
private enum SetL {
    static let icon: CGFloat = 28
    static let rowH: CGFloat = 8
    static let rowV: CGFloat = 6
    static let statusW: CGFloat = 96
    static let actionW: CGFloat = 112
    static let keyW: CGFloat = 118
}

/// Caja de icono de fila (28×28): acentuada si la fila está activa.
private struct SetIconBox: View {
    var icon: String
    var accent: Color
    var on: Bool = true

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(on ? accent.opacity(0.2) : Color.white.opacity(0.06))
                .frame(width: SetL.icon, height: SetL.icon)
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(on ? accent : Color.white.opacity(0.45))
        }
    }
}

/// Fila con icono + toggle (con hover sutil).
private struct IconToggleRow: View {
    var icon: String
    var label: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var accent: Color
    var onChange: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            SetIconBox(icon: icon, accent: accent, on: isOn)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.9))
                if let subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(Color.white.opacity(0.45))
                }
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .toggleStyle(NotchToggleStyle(color: accent, mini: true))
                .labelsHidden()
                .onChange(of: isOn) { _ in onChange() }
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hover ? Color.white.opacity(0.045) : Color.clear)
        )
        .onHover { hover = $0 }
    }
}

/// Stepper con botones −/+ y valor pill. Misma retícula que el resto
/// de filas (icono 28 + etiqueta + control a la derecha): antes no
/// tenía icono ni relleno, así que el valor caía en otra columna que
/// la de los toggles de la misma tarjeta.
/// Pausa de avisos de agentes: mientras dura, ni píldoras ni Telegram/
/// WhatsApp de agentes (los recordatorios no se tocan). Al estar en
/// pausa, el botón pasa a «Reanudar» y dice hasta cuándo dura.
private struct AgentCalmRow: View {
    @ObservedObject private var settings = NotchSettings.shared
    var accent: Color

    var body: some View {
        let quiet = settings.agentQuiet
        return HStack(spacing: 10) {
            SetIconBox(icon: "bell.slash.fill", accent: accent, on: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("set.calmPause"))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.85))
                Text(quiet ? tr("set.calmUntil", untilLabel) : tr("set.calmSub"))
                    .font(.caption2)
                    .foregroundStyle(quiet ? accent : Color.white.opacity(0.45))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if quiet {
                Button(tr("set.calmResume")) { settings.resumeAgentNotices() }
                    .buttonStyle(NotchGhostButton(size: .mini, tint: accent))
            } else {
                HStack(spacing: 4) {
                    preset(tr("set.calm15"), 900)
                    preset(tr("set.calm1h"), 3600)
                    preset(tr("set.calm8h"), 28800)
                }
            }
        }
        .padding(.horizontal, SetL.rowH)
        .padding(.vertical, SetL.rowV)
    }

    private var untilLabel: String {
        NotchDateFmt.hourMinute.string(
            from: Date(timeIntervalSince1970: settings.agentQuietUntil))
    }

    private func preset(_ label: String, _ seconds: TimeInterval) -> some View {
        Button {
            settings.pauseAgentNotices(for: seconds)
        } label: {
            Text(label)
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.78))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.07)))
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tr("set.calmPause"))
    }
}

/// Fila con presets numéricos en cápsulas: para valores que se eligen
/// de un vistazo (enfriamiento), mejor que un ± que hay que pulsar
/// diez veces. La opción activa se enciende en acento.
private struct PresetRow: View {
    var icon: String
    var label: String
    var subtitle: String? = nil
    var options: [(label: String, value: Double)]
    @Binding var value: Double
    var accent: Color

    var body: some View {
        HStack(spacing: 10) {
            SetIconBox(icon: icon, accent: accent, on: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.85))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.45))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(options.indices, id: \.self) { i in
                    let opt = options[i]
                    let on = abs(opt.value - value) < 0.5
                    Button {
                        value = opt.value
                    } label: {
                        Text(opt.label)
                            .font(.notchMono(9))
                            .foregroundStyle(on ? accent : Color.white.opacity(0.6))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(on ? accent.opacity(0.15)
                                                      : Color.white.opacity(0.05)))
                            .overlay(Capsule().strokeBorder(
                                on ? accent.opacity(0.5) : Theme.hairline,
                                lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, SetL.rowH)
        .padding(.vertical, SetL.rowV)
    }
}

private struct DurationRow: View {
    var icon: String = "slider.horizontal.3"
    var label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 2...10
    var step: Double = 1
    var accent: Color
    var suffix: String = "s"

    var body: some View {
        HStack(spacing: 10) {
            SetIconBox(icon: icon, accent: accent, on: true)
            Text(label).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.85))
            Spacer()
            Button { value = max(range.lowerBound, value - step) } label: {
                Image(systemName: "minus").font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(NotchGhostButton(size: .mini, tint: accent))
            .disabled(value <= range.lowerBound)
            Text("\(Int(value))\(suffix)")
                .font(.notchMono(12)).foregroundStyle(accent).monospacedDigit()
                .frame(width: 52, alignment: .center)
            Button { value = min(range.upperBound, value + step) } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(NotchGhostButton(size: .mini, tint: accent))
            .disabled(value >= range.upperBound)
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
    }
}

/// Fila de conexión: icono + nombre + estado + botón de acción.
private struct ConnRow: View {
    var icon: String
    var title: String
    var subtitle: String
    var status: String
    var ok: Bool
    var actionTitle: String
    var accent: Color
    var action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            SetIconBox(icon: icon, accent: accent, on: ok)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.9))
                Text(subtitle).font(.caption2).foregroundStyle(Color.white.opacity(0.45))
            }
            Spacer(minLength: 8)
            // Columnas finales de ancho FIJO: el estado y el botón se
            // alinean entre filas aunque el texto cambie de largo.
            Text(status)
                .font(.notchMono(9))
                .foregroundStyle(ok ? Color.green : Color.white.opacity(0.45))
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(ok ? Color.green.opacity(0.12) : Color.white.opacity(0.07)))
                .frame(width: SetL.statusW, alignment: .center)
            Button(action: action) {
                Text(actionTitle).lineLimit(1).minimumScaleFactor(0.8)
            }
            .buttonStyle(NotchGhostButton(size: .small, tint: accent))
                .frame(width: SetL.actionW, alignment: .trailing)
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, SetL.rowV)
    }
}

/// Estado en vivo del permiso de Accesibilidad, con el punto en la
/// columna del icono (antes dos copias a pulso en tarjetas distintas,
/// desalineadas respecto a sus toggles).
private struct TrustStatusRow: View {
    var ok: Bool

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(ok ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
                .frame(width: SetL.icon, alignment: .center)
            Text(ok ? tr("set.trustOk") : tr("set.trustPending"))
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.5))
            Spacer()
        }
        .padding(.horizontal, SetL.rowH).padding(.vertical, 2)
    }
}

/// Píldora de preset: evita el ternario de buttonStyle (rompe el type-checker).
private struct PresetPill: View {
    var label: String
    var selected: Bool
    var accent: Color
    var action: () -> Void

    var body: some View {
        if selected {
            Button(label, action: action)
                .buttonStyle(NotchPrimaryButton(size: .mini, color: accent))
        } else {
            Button(label, action: action)
                .buttonStyle(NotchGhostButton(size: .mini, tint: accent))
        }
    }
}

/// Tarjeta seleccionable de fuente de música.
private struct SourceCard: View {
    var title: String
    var icon: String
    var sel: Bool
    var accent: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(sel ? accent : Color.white.opacity(0.55))
                Text(title)
                    .font(.system(size: 11, weight: sel ? .semibold : .regular))
                    .foregroundStyle(sel ? .white : Color.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(sel ? accent.opacity(0.14) : Color.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(sel ? accent.opacity(0.7) : Color.white.opacity(0.08), lineWidth: sel ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsCardBackground: View {
    /// Sin esta propiedad SwiftUI considera la vista «igual» y no
    /// vuelve a evaluar el body al cambiar el interruptor.
    var liquid: Bool = false

    var body: some View {
        ZStack {
            // Modo Liquid Glass: vidrio real de Apple (macOS 26+).
            if liquid {
                AppleGlassBase(radii: (Theme.radius, Theme.radius,
                                       Theme.radius, Theme.radius))
            }
            Rectangle()
                .fill(liquid ? Color.black.opacity(0.5) : Theme.base)
        }
        .overlay(
            Rectangle().stroke(Theme.hairline, lineWidth: 1)
        )
        .liquidGlass(liquid, radii: (Theme.radius, Theme.radius,
                                     Theme.radius, Theme.radius))
        .ignoresSafeArea()
    }
}

/// Novedades versionadas (se muestra en Ajustes → Novedades).
private enum NotchNews {
    /// Una sola fuente de verdad: la misma que usa el actualizador.
    static let version = AppVersion.current

    struct Release: Identifiable {
        let version: String
        let date: String
        let bullets: [String] // claves i18n
        var id: String { version }
    }

    static let releases: [Release] = [
        Release(version: "v1.8.8", date: "21 dic 2026", bullets: [
            "news.v188a", "news.v188b"]),
        Release(version: "v1.8.7", date: "21 dic 2026", bullets: [
            "news.v187a", "news.v187b"]),
        Release(version: "v1.8.6", date: "16 dic 2026", bullets: [
            "news.v186a", "news.v186b"]),
        Release(version: "v1.8.5", date: "16 dic 2026", bullets: [
            "news.v185a", "news.v185b"]),
        Release(version: "v1.8.4", date: "16 dic 2026", bullets: [
            "news.v184a", "news.v184b"]),
        Release(version: "v1.8.3", date: "15 dic 2026", bullets: [
            "news.v183a"]),
        Release(version: "v1.8.2", date: "15 dic 2026", bullets: [
            "news.v182a"]),
        Release(version: "v1.8.1", date: "14 dic 2026", bullets: [
            "news.v181a"]),
        Release(version: "v1.8.0", date: "13 dic 2026", bullets: [
            "news.v180a", "news.v180b"]),
        Release(version: "v1.7.5", date: "13 dic 2026", bullets: [
            "news.v175a"]),
        Release(version: "v1.7.4", date: "13 dic 2026", bullets: [
            "news.v174a", "news.v174b"]),
        Release(version: "v1.7.3", date: "12 dic 2026", bullets: [
            "news.v173a"]),
        Release(version: "v1.7.2", date: "12 dic 2026", bullets: [
            "news.v172a"]),
        Release(version: "v1.7.1", date: "12 dic 2026", bullets: [
            "news.v171a", "news.v171b"]),
        Release(version: "v1.7.0", date: "12 dic 2026", bullets: [
            "news.v170a", "news.v170b", "news.v170c", "news.v170d"]),
        Release(version: "v1.6.4", date: "12 dic 2026", bullets: [
            "news.v164a", "news.v164b", "news.v164c"]),
        Release(version: "v1.6.3", date: "12 dic 2026", bullets: [
            "news.v163a"]),
        Release(version: "v1.6.2", date: "12 dic 2026", bullets: [
            "news.v162a"]),
        Release(version: "v1.6.1", date: "12 dic 2026", bullets: [
            "news.v161a", "news.v161b"]),
        Release(version: "v1.6.0", date: "12 dic 2026", bullets: [
            "news.v160a", "news.v160b", "news.v160c"]),
        Release(version: "v1.5.2", date: "11 dic 2026", bullets: [
            "news.v152a", "news.v152b"]),
        Release(version: "v1.5.1", date: "10 dic 2026", bullets: [
            "news.v151a"]),
        Release(version: "v1.5.0", date: "3 dic 2026", bullets: [
            "news.v150a", "news.v150b", "news.v150c", "news.v150d"]),
        Release(version: "v1.4.0", date: "3 dic 2026", bullets: [
            "news.v140a", "news.v140b"]),
        Release(version: "v1.3.0", date: "2 dic 2026", bullets: [
            "news.v130a", "news.v130b", "news.v130c", "news.v130d", "news.v130e"]),
        Release(version: "v1.2.0", date: "2 dic 2026", bullets: [
            "news.v120a", "news.v120b"]),
        Release(version: "v1.1.1", date: "1 dic 2026", bullets: [
            "news.v111a", "news.v111b"]),
        Release(version: "v1.1.0", date: "1 dic 2026", bullets: [
            "news.v110a", "news.v110b", "news.v110c", "news.v110d",
            "news.v110e", "news.v110f", "news.v110g", "news.v110h",
            "news.v110i", "news.v110j", "news.v110k", "news.v110l"]),
        Release(version: "v1.0.0", date: "1 dic 2026", bullets: [
            "news.v100a", "news.v100b", "news.v100c", "news.v100d",
            "news.v100e", "news.v100f", "news.v100g"]),
        Release(version: "v0.9.0", date: "1 dic 2026", bullets: [
            "news.v090a", "news.v090b", "news.v090c", "news.v090d"]),
        Release(version: "v0.8.0", date: "1 dic 2026", bullets: [
            "news.v080a", "news.v080b", "news.v080c", "news.v080d"]),
        Release(version: "v0.7.0", date: "22 nov 2026", bullets: [
            "news.v070a", "news.v070b", "news.v070c", "news.v070d",
            "news.v070e", "news.v070f", "news.v070g", "news.v070h",
            "news.v070i", "news.v070j", "news.v070k"]),
        Release(version: "v0.6.0", date: "22 nov 2026", bullets: [
            "news.v060a", "news.v060b", "news.v060c", "news.v060d"]),
        Release(version: "v0.5.0", date: "21 nov 2026", bullets: [
            "news.v050a", "news.v050b", "news.v050c", "news.v050d"]),
        Release(version: "v0.4.0", date: "21 nov 2026", bullets: [
            "news.v040a", "news.v040b", "news.v040c", "news.v040d"]),
        Release(version: "v0.3.0", date: "20 nov 2026", bullets: [
            "news.v030a", "news.v030b"]),
        Release(version: "v0.2.0", date: "19 nov 2026", bullets: [
            "news.v020a", "news.v020b", "news.v020c"]),
        Release(version: "v0.1.0", date: "19 nov 2026", bullets: [
            "news.v010a", "news.v010b"]),
    ]
}

extension Color {
    /// Convierte a #RRGGBB para persistir en ajustes.
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return String(
            format: "%02X%02X%02X",
            Int(round(c.redComponent * 255)),
            Int(round(c.greenComponent * 255)),
            Int(round(c.blueComponent * 255))
        )
    }
}
#endif
