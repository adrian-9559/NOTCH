#if os(macOS)
import NotchCore
import SwiftUI

/// Hover de la navbar por polling (A): las tracking areas de SwiftUI
/// (`onHover`) no disparan en este panel, así que se sondea como la
/// apertura por hover. Guarda frames (coords de ventana) y la pestaña
/// bajo el ratón; NotchUI lo alimenta a 8 Hz.
final class NavHoverStore: ObservableObject {
    /// Frames de las píldoras en coords de ventana (origen abajo-izq).
    @Published var frames: [String: CGRect] = [:]
    /// ID de la pestaña bajo el ratón (bocadillo), nil si ninguna.
    @Published var tab: String? = nil
}

/// Frames de píldoras para el hover por polling.
private struct NavFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Vista raíz del notch. Datos desde SessionStore; acciones inyectadas
/// (Allow/Reply/Open las implementa ReplyService en su lote).
/// `extraTabs` permite añadir Shelf/Mini sin tocar este archivo.
/// Los ajustes (color, opacidad, orden/visibilidad de pestañas) viven en
/// NotchSettings y se aplican al instante: esta vista los observa.
struct NotchRootView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject private var settings = NotchSettings.shared
    /// Color de la canción que suena: ilumina el panel (lavado Lumio).
    @ObservedObject private var music = NotchContext.shared.music
    /// Tareas abiertas (insignia en la navbar).
    @ObservedObject private var taskStore = NotchContext.shared.tasks
    /// Modo examen (luna en la navbar mientras dura).
    @ObservedObject private var exam = ExamMode.shared
    /// Próxima entrega/examen (insignia de la navbar).
    @ObservedObject private var deliveries = NotchContext.shared.deliveries
    var extraTabs: [(title: String, view: AnyView)] = []
    /// Ancho del notch físico: dibuja la pestaña negra que lo continúa.
    /// nil = Mac sin notch (sin pestaña).
    var notchWidth: CGFloat? = nil
    var onAllow: (AgentSession) -> Void = { _ in }
    var onReply: (AgentSession, String) -> Void = { _, _ in }
    var onOpen: (AgentSession) -> Void = { _ in }
    /// Pestaña seleccionada por ID (sobrevive a reordenar/ocultar).
    @State private var selectedTitle = "shelf"
    /// Bocadillo por polling (las tracking areas no llegan aquí).
    @ObservedObject private var navHover = NotchContext.shared.navHover
    /// Paleta de comandos (⌘K).
    @StateObject private var palette = CommandPaletteStore()
    /// Altura mostrada del área de contenido (se anima a mano: si se
    /// usara withAnimation, la ventana saltaría al final de golpe).
    @State private var shownHeight: CGFloat = 300
    @State private var contentHeight: CGFloat = 0
    /// Altura natural medida de la pestaña seleccionada (con tope).
    @State private var targetHeight: CGFloat = 300
    /// La primera medición se aplica sin animación (al arrancar).
    @State private var hasMeasured = false

    /// Contenido entre estos límites: nada queda cortado por abajo y lo
    /// sobrado (historial largo) sigue con scroll.
    private let minContentHeight: CGFloat = 84
    /// Altura máxima del contenido: la elige el usuario en Ajustes →
    /// Comportamiento (por encima, el contenido hace scroll).
    private var maxContentHeight: CGFloat { CGFloat(settings.panelMaxHeight) }
    /// Último log de posición de píldora (evita repetirlo en cada
    /// redibujo del panel).
    private static var lastNavLog = ""

    /// Pestañas visibles, en el orden configurado en Ajustes.
    private var visibleTabs: [(title: String, view: AnyView)] {
        let byTitle = Dictionary(
            uniqueKeysWithValues: extraTabs.map { ($0.title, $0.view) }
        )
        return settings.visibleOrder.compactMap { title in
            byTitle[title].map { (title: title, view: $0) }
        }
    }

    /// Número de dos cifras de una pestaña dentro del orden visible:
    /// es el índice grabado en la lectura central y en la placa de
    /// hover (01…13). Si la pestaña está oculta, dos guiones.
    private func navNumber(_ title: String, in tabs: [(title: String, view: AnyView)]) -> String {
        guard let i = tabs.firstIndex(where: { $0.title == title }) else { return "—" }
        return String(format: "%02d", i + 1)
    }

    /// Título visible de una pestaña por su id.
    private func tabTitle(_ title: String) -> String {
        NotchTab(rawValue: title)?.title ?? title
    }

    /// Ranura de navbar con placa de hover propia (el tooltip nativo
    /// no sale con el panel sin activar). La placa se despliega desde
    /// el borde exterior de la ranura: en el grupo izquierdo crece
    /// hacia la derecha y en el derecho hacia la izquierda, así nunca
    /// se sale del panel aunque el nombre sea largo.
    @ViewBuilder
    private func navCell(_ tab: (title: String, view: AnyView), selected: Bool,
                         num: String, atLeft: Bool) -> some View {
        let tabId = NotchTab(rawValue: tab.title)
        let hovered = navHover.tab == tab.title
        NavButton(
            title: tabId?.title ?? tab.title,
            icon: tabId?.icon ?? "gearshape",
            index: num,
            selected: selected,
            hovered: hovered
        ) {
            withAnimation(.snappy(duration: 0.22)) {
                selectedTitle = tab.title
                fputs("NOTCH-TAB → \(tab.title)\n", stderr)
            }
        }
        .overlay(alignment: atLeft ? .bottomLeading : .bottomTrailing) {
            if hovered {
                NavBubble(text: tabId?.title ?? tab.title, index: num,
                          atLeft: atLeft)
            }
        }
        // Frame para el hover por polling (las tracking areas no llegan).
        // .global comparte espacio con NSEvent.mouseLocation.
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: NavFramesKey.self,
                    value: [tab.title: geo.frame(in: .global)]
                )
            }
        )
    }

    /// Reparte las pestañas alrededor del notch: las `cap.left`
    /// primeras a la izquierda, las `cap.right` siguientes a la
    /// derecha y el resto en el menú «⋯».
    ///
    /// Si la pestaña activa queda fuera, ocupa el último hueco: si no,
    /// su contenido se vería con ninguna píldora marcada.
    private func splitTabs(
        _ tabs: [(title: String, view: AnyView)],
        cap: (left: Int, right: Int)
    ) -> (left: [(title: String, view: AnyView)],
          right: [(title: String, view: AnyView)],
          overflow: [(title: String, view: AnyView)]) {
        let shown = min(tabs.count, max(1, cap.left) + max(1, cap.right))
        var visible = Array(tabs.prefix(shown))
        var overflow = Array(tabs.dropFirst(shown))
        if !visible.isEmpty,
           !visible.contains(where: { $0.title == selectedTitle }),
           let i = overflow.firstIndex(where: { $0.title == selectedTitle }) {
            let displaced = visible.removeLast()
            visible.append(overflow.remove(at: i))
            overflow.insert(displaced, at: 0)
        }
        let leftCount = min(max(1, cap.left), visible.count)
        return (Array(visible.prefix(leftCount)),
                Array(visible.dropFirst(leftCount)),
                overflow)
    }

    /// Menú «⋯» con las pestañas que no caben + acceso a Ajustes:
    /// ninguna queda inalcanzable sin pasar por Ajustes.
    @ViewBuilder
    private func overflowMenu(_ items: [(title: String, view: AnyView)]) -> some View {
        let hovered = navHover.tab == "__overflow"
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Menu {
                    ForEach(items, id: \.title) { tab in
                        let tabId = NotchTab(rawValue: tab.title)
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedTitle = tab.title
                                fputs("NOTCH-TAB → \(tab.title) (⋯)\n", stderr)
                            }
                        } label: {
                            if selectedTitle == tab.title {
                                Label(tabId?.title ?? tab.title, systemImage: "checkmark")
                            } else {
                                Text(tabId?.title ?? tab.title)
                            }
                        }
                    }
                    Divider()
                    Button {
                        SettingsWindowController.shared.show()
                    } label: {
                        Label(tr("set.title"), systemImage: "gearshape")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hovered ? Theme.ink
                                         : Color.white.opacity(0.60))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                // El frame va FUERA del menú: el botón borderless mide
                // lo que mide el icono (~13 pt), y la placa salía más
                // baja que la del engranaje. Con el alto fijado aquí,
                // ambas comparten el mismo compás.
                .frame(width: 24, height: 21)
                // La placa va fuera del menú: `borderlessButton`
                // descarta cualquier fondo puesto dentro del label.
                .background(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(hovered ? Theme.surfaceHi : Theme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(hovered ? Theme.hairlineStrong
                                      : Theme.hairline, lineWidth: 1)
                )
                // Renglón vacío: mismo compás que las estaciones.
                Color.clear.frame(height: 9)
            }
            // Lengüeta gemela de la de ajustes.
            Capsule(style: .continuous)
                .fill(hovered ? settings.accent
                      : Color.white.opacity(0.12))
                .frame(width: hovered ? 10 : 6, height: 1.5)
                .shadow(color: hovered ? settings.accent.opacity(0.55)
                        : .clear, radius: 3)
        }
        .frame(width: 26, height: NavButton.height)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: NavFramesKey.self,
                    value: ["__overflow": geo.frame(in: .global)]
                )
            }
        )
        .contentShape(Rectangle())
        .help(tr("nav.more"))
        // El ancho reservado en NavLayout incluye el aire de la placa.
        .frame(width: NavLayout.overflowWidth)
    }

    /// Insignia de tareas: icono + contador (neutra al idioma, para
    /// que el ancho reservado en `NavLayout.badgeWidth` sirva en es,
    /// en, fr y de por igual). Placa de lectura del riel.
    private var taskBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "checklist")
                .font(.system(size: 8, weight: .bold))
            Text("\(taskStore.openCount)")
                .font(Theme.label(10))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(settings.accent)
        .frame(width: 38, height: 22)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(settings.accent.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(settings.accent.opacity(0.32), lineWidth: 1)
        )
    }

    /// Aviso de que el modo examen está activo, visible desde
    /// cualquier pestaña. Ocupa el mismo hueco que la insignia de
    /// tareas (ya reservado), así que no cambia el tope.
    private var examIndicator: some View {
        Image(systemName: "moon.fill")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color(hex: "E0574B"))
            .frame(width: 38, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(hex: "E0574B").opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(hex: "E0574B").opacity(0.35), lineWidth: 1)
            )
            .help(tr("focus.examOn"))
    }

    /// Próxima entrega/examen: icono (📦 entrega / ✏️ examen) y cuenta
    /// atrás. El hueco es de 40 pt, así que solo va el número; el
    /// título completo aparece en el bocadillo.
    private var deliveryBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: deliveries.badgeIcon)
                .font(.system(size: 8, weight: .bold))
            Text(deliveries.badgeCountdown)
                .font(Theme.label(9))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .foregroundStyle(Color(hex: "E0574B"))
        .frame(width: 38, height: 22)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(hex: "E0574B").opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color(hex: "E0574B").opacity(0.32), lineWidth: 1)
        )
        .help(deliveries.detail)
    }

    /// Registro la posición real de cada píldora (coords de pantalla)
    /// para comprobar sin capturas que ninguna cae bajo el notch.
    /// Solo cuando cambia el conjunto: el panel se redibuja a menudo.
    private func logNavFrames(_ frames: [String: CGRect]) {
        guard let any = frames.values.first else { return }
        let box = frames.values.reduce(any) { $0.union($1) }
        let xs = frames
            .map { "\($0.key)=\(Int($0.value.minX))..\(Int($0.value.maxX))" }
            .sorted()
            .joined(separator: " ")
        let key = "box=\(Int(box.minX))..\(Int(box.maxX)),y=\(Int(box.minY))..\(Int(box.maxY))"
        guard key != NotchRootView.lastNavLog else { return }
        NotchRootView.lastNavLog = key
        fputs("NOTCH-NAV \(key) n=\(frames.count) \(xs)\n", stderr)
    }

    /// Comandos de la paleta (⌘K): navegación + acciones.
    private func paletteCommands() -> [CommandItem] {
        var items: [CommandItem] = []
        for tab in visibleTabs {
            let id = tab.title
            let tabId = NotchTab(rawValue: id)
            items.append(CommandItem(
                id: "tab.\(id)",
                title: tabId?.title ?? id,
                subtitle: tr("cmd.section.nav"),
                icon: tabId?.icon ?? "square.grid.2x2",
                section: "nav",
                keywords: [id, tabId?.title ?? ""],
                action: {
                    withAnimation(.snappy(duration: 0.22)) { selectedTitle = id }
                }
            ))
        }
        items.append(CommandItem(
            id: "act.settings", title: tr("cmd.openSettings"), subtitle: "⌘,",
            icon: "gearshape.fill", section: "actions", keywords: ["settings", "ajustes", "preferencias"],
            action: { SettingsWindowController.shared.show() }
        ))
        items.append(CommandItem(
            id: "act.palette", title: tr("cmd.title"), subtitle: "⌘K",
            icon: "command", section: "actions", keywords: ["command", "palette", "buscar"],
            action: { palette.open() }
        ))
        items.append(CommandItem(
            id: "act.exam", title: tr("cmd.toggleExam"), subtitle: tr("focus.exam"),
            icon: "moon.fill", section: "actions", keywords: ["exam", "examen", "focus", "silencio"],
            action: { ExamMode.shared.toggle() }
        ))
        items.append(CommandItem(
            id: "act.timer", title: tr("cmd.startTimer"), subtitle: tr("focus.timer"),
            icon: "timer", section: "actions", keywords: ["timer", "pomodoro", "focus"],
            action: {
                let t = NotchContext.shared.focusTimer
                if !t.running { t.start() } else if t.paused { t.resume() } else { t.pause() }
            }
        ))
        items.append(CommandItem(
            id: "act.awake", title: tr("cmd.toggleAwake"), subtitle: tr("focus.awake"),
            icon: "sun.max.fill", section: "actions", keywords: ["awake", "caffeinate", "sleep", "dormir"],
            action: {
                let a = NotchContext.shared.awake
                if a.active { a.stop() } else { a.set("forever") }
            }
        ))
        items.append(CommandItem(
            id: "act.clipboard", title: tr("cmd.toggleClipboard"), subtitle: tr("clip.title"),
            icon: "clipboard.fill", section: "actions", keywords: ["clipboard", "portapapeles", "copiar", "paste"],
            action: { ClipPopupCenter.shared.toggle(store: NotchContext.shared.clips) }
        ))
        items.append(CommandItem(
            id: "act.refresh", title: tr("cmd.refresh"), subtitle: "",
            icon: "arrow.clockwise", section: "actions", keywords: ["refresh", "actualizar", "agents"],
            action: { NotificationCenter.default.post(name: .notchRefreshAgents, object: nil) }
        ))
        items.append(CommandItem(
            id: "act.update", title: tr("cmd.checkUpdate"), subtitle: "",
            icon: "arrow.triangle.2.circlepath", section: "actions", keywords: ["update", "actualizar", "github", "version"],
            action: { NotificationCenter.default.post(name: .notchCheckUpdate, object: nil) }
        ))
        return items
    }

    var body: some View {
        let tabs = visibleTabs
        VStack(spacing: 0) {
            if let nw = notchWidth {
                // Pestaña que continúa el notch físico: sin esquinas arriba
                // y solapada con el panel para que no haya costura.
                UnevenRoundedRectangle(
                    cornerRadii: .init(topLeading: 0, bottomLeading: 6, bottomTrailing: 6, topTrailing: 0),
                    style: .continuous
                )
                .fill(Color.black)
                .frame(width: min(nw, 200), height: 10)
                .padding(.bottom, -10)
            }
            VStack(spacing: 0) {
                // Las respuestas viven en el apartado Agentes (WaitingCard
                // se mudó allí): sin tira superior.
                if !tabs.isEmpty {
                    // Como Lumio: fila de botones arriba, separador fino,
                    // contenido debajo.
                    let sel = tabs.firstIndex { $0.title == selectedTitle } ?? 0
                    VStack(alignment: .leading, spacing: 0) {
                        // Reparto alrededor del notch: banda de exclusión
                        // fija y centrada en vez de un Spacer flexible
                        // (que empujaba las pestañas de la derecha por
                        // debajo del notch físico). El tope sale del
                        // ancho real: ver NavLayout.
                        let side = NavLayout.sideWidth(notchWidth: notchWidth)
                        let band = NavLayout.bandWidth(notchWidth: notchWidth)
                        let cap = NavLayout.capacity(notchWidth: notchWidth)
                        let parts = splitTabs(tabs, cap: cap)
                        HStack(spacing: 0) {
                            HStack(spacing: NavLayout.pillSpacing) {
                                ForEach(parts.left, id: \.title) { t in
                                    navCell(t, selected: t.title == selectedTitle,
                                            num: navNumber(t.title, in: tabs),
                                            atLeft: true)
                                }
                            }
                            .frame(width: side, alignment: .leading)

                            // El notch físico vive aquí: ni una ranura
                            // puede entrar (0 si no hay notch). Es
                            // espacio físicamente oculto, así que no
                            // se dibuja nada dentro.
                            // `Spacer` y no `Color.clear`: este último
                            // sin altura acotada se expande y la fila
                            // crecía de golpe, haciendo el panel
                            // superalto de forma aleatoria.
                            Spacer(minLength: band)

                            HStack(spacing: NavLayout.pillSpacing) {
                                // Hueco fijo (ancho reservado en
                                // NavLayout.badgeWidth) al PRINCIPIO del
                                // grupo, pegado al notch: así las
                                // píldoras + ⋯ + engranaje quedan todos
                                // juntos a la derecha. La fila no salta
                                // al abrirse/cerrarse una tarea ni al
                                // entrar/salir del modo examen.
                                // Prioridad: examen > entrega > tareas
                                // (una sola insignia, sin gastar ancho).
                                Group {
                                    if exam.active {
                                        examIndicator
                                    } else if deliveries.next != nil {
                                        deliveryBadge
                                    } else if taskStore.openCount > 0 {
                                        taskBadge
                                    } else {
                                        // Altura FIJA: `Color.clear` sin
                                        // restricción se expande y la fila
                                        // crecía de golpe (204-264 pt en
                                        // vez de 48), haciendo el panel
                                        // superalto de forma aleatoria.
                                        Color.clear.frame(height: NavLayout.pillHeight)
                                    }
                                }
                                .frame(width: NavLayout.badgeWidth)
                                ForEach(parts.right, id: \.title) { t in
                                    navCell(t, selected: t.title == selectedTitle,
                                            num: navNumber(t.title, in: tabs),
                                            atLeft: false)
                                }
                                // Los tres puntos, pegados al engranaje:
                                // agrupa lo que es «más» con lo que es
                                // «ajustes» en vez de dejarlo suelto
                                // entre las píldoras y la insignia.
                                if !parts.overflow.isEmpty {
                                    overflowMenu(parts.overflow)
                                }
                                Button {
                                    SettingsWindowController.shared.show()
                                } label: {
                                    NavAuxPlate(icon: "gearshape",
                                                help: tr("set.title"),
                                                hovered: navHover.tab == "__gear")
                                        .background(
                                            GeometryReader { geo in
                                                Color.clear.preference(
                                                    key: NavFramesKey.self,
                                                    value: ["__gear": geo.frame(in: .global)]
                                                )
                                            }
                                        )
                                }
                                .buttonStyle(.plain)
                                .frame(width: NavLayout.gearWidth)
                            }
                            .frame(width: side, alignment: .trailing)
                        }
                        // Altura exacta de la fila: la aguja de la
                        // estación activa muere en el riel de abajo
                        // (32 + 2pt de aire).
                        .frame(height: NavButton.height)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                        .padding(.horizontal, NavLayout.padding)
                        // El bocadillo de la pestaña cuelga hacia el
                        // contenido: sin zIndex el ScrollView (hermano
                        // posterior) se lo dibujaba POR ENCIMA y el
                        // nombre quedaba «detrás de las cosas».
                        .zIndex(1)

                        // Riel graduado: filete principal (donde
                        // terminan las muescas) y segundo filo casi
                        // invisible, como el doble bisel de un
                        // instrumento. Ocupa todo el ancho, también el
                        // hueco del notch: el riel es continuo.
                        VStack(spacing: 2) {
                            Rectangle()
                                .fill(Color.white.opacity(0.13))
                                .frame(height: 1)
                            Rectangle()
                                .fill(Color.white.opacity(0.045))
                                .frame(height: 1)
                        }

                        // Altura según el contenido de cada pestaña: lo
                        // que tiene poco (Música) encoge el panel y lo que
                        // se desborda (historial largo) sigue
                        // con scroll. La medición es natural (el ScrollView
                        // propone altura infinita al contenido), así que no
                        // hay bucle con la altura mostrada.
                        // Sin indicadores: sobre Liquid Glass la barra del
                        // sistema parpadea y deja fantasmas al hacer scroll.
                        ScrollView(.vertical, showsIndicators: false) {
                            tabs[sel].view
                                .id(selectedTitle)
                                .transition(.opacity.combined(with: .scale(scale: 0.985)))
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .background(
                                    GeometryReader { g in
                                        Color.clear.preference(
                                            key: ContentHeightKey.self,
                                            value: g.size.height
                                        )
                                    }
                                )
                        }
                        .frame(height: shownHeight)
                        // Aviso sutil de que hay más contenido abajo. Solo
                        // en modo normal: en Liquid Glass NO se pinta nada
                        // por debajo (la mancha negra y el fundido del
                        // contenido se ven raro sobre el vidrio).
                        .overlay(alignment: .bottom) {
                            if contentHeight > shownHeight + 8 && !settings.liquidGlass {
                                LinearGradient(
                                    colors: [.clear, Color.black.opacity(0.5)],
                                    startPoint: .top, endPoint: .bottom
                                )
                                .frame(height: 24)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 14)
                        .padding(.horizontal, 16)
                        .onPreferenceChange(ContentHeightKey.self) { h in
                            contentHeight = h
                            let clamped = min(max(h, minContentHeight), maxContentHeight)
                            if abs(clamped - targetHeight) > 0.5 {
                                targetHeight = clamped
                                if !hasMeasured {
                                    hasMeasured = true
                                    shownHeight = clamped // primer ajuste: sin animar
                                }
                            }
                            fputs("NOTCH-H h=\(h) clamp=\(clamped) target=\(targetHeight) shown=\(shownHeight) tab=\(selectedTitle)\n", stderr)
                        }
                        // Interpola shownHeight → targetHeight a 60 fps con un
                        // seguidor amortiguado (exponencial con tope por
                        // frame): el ease-out cúbico arrancaba con una
                        // patada de ~35 pt en un solo frame y el servo
                        // entraba en resonancia ±30 pt al encadenar
                        // cambios (filas que expiran, latencias que
                        // llegan en mitad del scroll). Así no hay
                        // sobrepaso ni rebotes: converge y se queda.
                        .task(id: targetHeight) {
                            let to = targetHeight
                            guard abs(to - shownHeight) > 0.5 else { return }
                            var cur = shownHeight
                            while abs(to - cur) > 0.5 {
                                let d = to - cur
                                // 20 % de la distancia, topado a 24 pt:
                                // rápido sin patada inicial.
                                cur += min(max(d * 0.2, -24), 24)
                                shownHeight = cur
                                try? await Task.sleep(nanoseconds: 16_000_000)
                                guard !Task.isCancelled else { return }
                            }
                            shownHeight = to
                        }
                    }
                }
            }
            .frame(width: NavLayout.panelWidth)
            .background(panelGlass)
        }
        .coordinateSpace(name: "notchPanel")
        .onPreferenceChange(NavFramesKey.self) { frames in
            NotchContext.shared.navHover.frames = frames
            logNavFrames(frames)
        }
        // La píldora "te necesita" abre el panel directamente en Agentes.
        .onReceive(NotificationCenter.default.publisher(for: .notchShowAgents)) { _ in
            withAnimation(.snappy(duration: 0.22)) {
                selectedTitle = NotchTab.agents.rawValue
            }
        }
        // El recordatorio (píldora o sistema) abre el panel en Tareas.
        .onReceive(NotificationCenter.default.publisher(for: .notchShowTasks)) { _ in
            withAnimation(.snappy(duration: 0.22)) {
                selectedTitle = NotchTab.tasks.rawValue
            }
        }
        // Cambio genérico de pestaña por id (el lanzador: notas/tareas).
        .onReceive(NotificationCenter.default.publisher(for: .notchShowTab)) { note in
            if let id = note.object as? String, NotchTab(rawValue: id) != nil {
                withAnimation(.snappy(duration: 0.22)) {
                    selectedTitle = id
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchToggleCommandPalette)) { _ in
            palette.toggle()
        }
        .overlay(alignment: .top) {
            if palette.isOpen {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.001)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { palette.close() }
                    CommandPaletteView(store: palette, items: paletteCommands())
                        .padding(.top, 52)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.snappy(duration: 0.2), value: palette.isOpen)
        // ⌘K abre/cierra la paleta cuando el panel tiene el foco.
        .background(
            Button("") { palette.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .hidden()
        )
        // Como Lumio: vidrio oscuro siempre, de día y de noche.
        .environment(\.colorScheme, .dark)
        // Sin anillo de foco alrededor del panel entero: al pinchar,
        // macOS pone en foco la vista raíz y dibuja un borde cuadrado
        // que rodea el notch. (Si echas de menos el anillo al navegar
        // con el teclado, quita este modificador.)
        .focusEffectDisabled()
    }

    /// Vidrio casi negro de Lumio con la opacidad elegida en Ajustes.
    /// Orgánico: luz superior suave (como el filo del notch) + filo fino.
    private var panelGlass: some View {
        let shape = UnevenRoundedRectangle(
            cornerRadii: .init(topLeading: 0, bottomLeading: 18, bottomTrailing: 18, topTrailing: 0),
            style: .continuous
        )
        return ZStack {
            // Modo Liquid Glass: UN SOLO vidrio (no doble). En macOS26+
            // lo pone el modificador .glassEffect de abajo; en 14/15 lo
            // pone AppleGlassBase (NSVisualEffectView). Poner los dos a la
            // vez refracta dos veces y el scroll deja fantasmas.
            if settings.liquidGlass {
                if #available(macOS 26.0, *) {
                    shape.fill(Color.clear)
                } else {
                    AppleGlassBase(radius: 18, topFlat: true)
                }
            } else {
                shape.fill(.ultraThinMaterial)
                // Base de vidrio clara + negro A TODO CUBRE: detrás del
                // panel hay barra de menús y notch (casi negros), así
                // que con el degradado viejo (stop blanco arriba) el
                // slider de opacidad apenas se notaba. La base da
                // rango real: a0.55 el panel es vidrio claro y a0.95,
                // sólido (el velo de Liquid Glass resta ~34 fijos, por
                // eso la base tiene que ser generosa).
                shape.fill(Color.white.opacity(0.45))
                shape.fill(Color.black.opacity(settings.panelOpacity))
                // Sombra sutil hacia abajo (el +0.06 de antes).
                shape.fill(
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            // Lavado con el color de la canción (como Lumio): el notch
            // se ilumina con la carátula mientras suena. En Liquid Glass
            // a mitad para no matar la translucidez.
            if let tint = music.tint {
                shape.fill(
                    LinearGradient(
                        colors: settings.liquidGlass ? [
                            tint.opacity(0.17),
                            tint.opacity(0.06),
                            tint.opacity(0.02)
                        ] : [
                            tint.opacity(0.34),
                            tint.opacity(0.13),
                            tint.opacity(0.04)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .transition(.opacity)
            }
        }
        .overlay {
            // El vidrio de Apple ya trae su propio filo; pintar otro
            // encima duplica el borde y canta al hacer scroll.
            if !settings.liquidGlass {
                shape.stroke(Color.white.opacity(0.09), lineWidth: 1)
            }
        }
        // Luz viva en el filo superior: toma el color de la canción si
        // hay, blanco cálido si no.
        .overlay(alignment: .top) {
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [(music.tint ?? .white).opacity(0.35), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: 1)
        }
        .animation(.easeInOut(duration: 1.1), value: music.tint)
        .liquidGlass(settings.liquidGlass, radius: 18, topFlat: true)
        // Sin anillo de foco SOBRE el vidrio: al pinchar, el sistema
        // dibuja un borde GRIS con esquinas a 90° que tapa el filo
        // redondeado del Liquid Glass (solo se ve con el vidrio
        // activado, que es cuando el borde lo pinta .glassEffect).
        .focusEffectDisabled()
        // Recorte a la silueta redondeada. Es lo que YA hacía
        // GlassLayers (el fallback de macOS14/15, NotchControls) y lo
        // que faltaba en el camino moderno: sin esto, todo lo que
        // .glassEffect pinte con los límites rectangulares de la vista
        // se sale por las esquinas y el borde deja de redondearse al
        // ponerse la ventana clave.
        .clipShape(shape)
        // Sin .shadow aquí: el recorte rectangular de la ventana lo
        // cortaba en seco y dibujaba un contorno negro con esquina a
        // 90° (pico) fuera de las esquinas redondeadas. La profundidad
        // la da la sombra del sistema (hasShadow del panel), que
        // sigue la forma real del contenido.
    }
}

/// Placa de la pestaña bajo el ratón: índice de acento, filete y
/// nombre en mono con tracking, como una etiqueta grabada que cuelga
/// del riel (el tooltip nativo no sale con el panel sin activar).
private struct NavBubble: View {
    var text: String
    var index: String
    var atLeft: Bool
    @ObservedObject private var settings = NotchSettings.shared

    var body: some View {
        HStack(spacing: 6) {
            Text(index)
                .font(Theme.label(8))
                .tracking(1)
                .foregroundStyle(settings.accent)
                .monospacedDigit()
            Rectangle()
                .fill(Theme.hairlineStrong)
                .frame(width: 1, height: 9)
            Text(text.uppercased())
                .font(Theme.label(8.5))
                .tracking(1.3)
                .foregroundStyle(Theme.ink)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
        )
        // Marca de acento en el filo superior: la placa «señala» la
        // ranura que la ha abierto.
        .overlay(alignment: atLeft ? .topLeading : .topTrailing) {
            Rectangle()
                .fill(settings.accent)
                .frame(width: 14, height: 1.5)
                .offset(x: atLeft ? 8 : -8, y: -0.75)
        }
        .liquidGlass(NotchSettings.shared.liquidGlass, radius: 6)
        .shadow(color: .black.opacity(0.55), radius: 6, y: 3)
        .offset(y: 32)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// Mando auxiliar del riel (⋯ y ajustes): no es un apartado, así que
/// no lleva estación numerada; lleva placa biselada en el mismo compás
/// vertical que una ranura (icono 21 + renglón 9) y su propia lengüeta
/// de medición, que se enciende en acento al pasar el ratón. Antes eran
/// dos botones con relleno distinto y alturas distintas: parecían
/// pegados al riel en vez de parte de él.
private struct NavAuxPlate: View {
    var icon: String
    var help: String
    /// Lo alimenta el hover por polling de la navbar (`onHover` no
    /// dispara dentro de este panel).
    var hovered: Bool
    @ObservedObject private var settings = NotchSettings.shared

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hovered ? Theme.ink
                                     : Color.white.opacity(0.60))
                    .frame(width: 24, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(hovered ? Theme.surfaceHi : Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .strokeBorder(hovered ? Theme.hairlineStrong
                                          : Theme.hairline, lineWidth: 1)
                    )
                    .frame(height: 21)
                // Renglón vacío: alinea el icono con el de las
                // estaciones (que ahí llevan su índice).
                Color.clear.frame(height: 9)
            }
            // Lengüeta: la misma que la aguja de la estación activa,
            // pero solo mientras el ratón está encima.
            Capsule(style: .continuous)
                .fill(hovered ? settings.accent : Color.white.opacity(0.12))
                .frame(width: hovered ? 10 : 6, height: 1.5)
                .shadow(color: hovered ? settings.accent.opacity(0.55) : .clear,
                        radius: 3)
        }
        .frame(width: 26, height: NavButton.height)
        .contentShape(Rectangle())
        .help(help)
    }
}

/// Ranura de la navbar: icono desnudo y estación numerada sobre el
/// riel graduado. Sin cajas (el riel separa): la estación activa se
/// marca con el índice en acento y una aguja que se apoya en el riel.
private struct NavButton: View {
    var title: String
    var icon: String
    /// Índice grabado (01…13) en el orden visible.
    var index: String
    var selected: Bool
    var hovered: Bool
    var action: () -> Void
    @ObservedObject private var settings = NotchSettings.shared

    /// Alto de la ranura: icono (21) + índice (9) + aguja (2).
    static let height: CGFloat = 32

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.ink
                                         : Color.white.opacity(hovered ? 0.90 : 0.58))
                        .frame(width: 26, height: 21)
                    Text(index)
                        .font(Theme.label(7))
                        .tracking(0.4)
                        .monospacedDigit()
                        .foregroundStyle(selected ? settings.accent
                                         : Color.white.opacity(hovered ? 0.50 : 0.32))
                        .frame(height: 9)
                        // El índice es decorativo: el nombre de la
                        // ranura ya lo da el label del botón.
                        .accessibilityHidden(true)
                }
                .frame(width: 26, height: Self.height - 2)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered && !selected ? Theme.surfaceHi : Color.clear)
                )
                // Aguja de la estación activa: muere en el riel.
                Capsule(style: .continuous)
                    .fill(settings.accent)
                    .frame(width: selected ? 14 : 0, height: 1.5)
                    .shadow(color: settings.accent.opacity(0.65), radius: 3)
            }
            .frame(width: NavLayout.pillWidth, height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .controlSize(.mini)
        .animation(.snappy(duration: 0.18), value: selected)
        .animation(.easeOut(duration: 0.14), value: hovered)
    }
}

/// Altura natural del contenido de la pestaña seleccionada (la mide
/// GeometryReader dentro del ScrollView; reduce a la más alta si hay
/// dos vistas midiendo a la vez durante el crossfade).
private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Compatibilidad: ahora manda `NotchTab.icon` (IDs estables).
func iconName(for title: String) -> String {
    NotchTab(rawValue: title)?.icon ?? "gearshape"
}

extension Color {
    /// Magenta de Lumio (#A550A7); el valor por defecto de Ajustes.
    static let lumioMagenta = Color(hex: NotchSettings.defaultAccent)

    init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt64(h, radix: 16) ?? 0
        self.init(
            .sRGB,
            red: Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue: Double(v & 0xFF) / 255,
            opacity: 1
        )
    }
}
#endif
