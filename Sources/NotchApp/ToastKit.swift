#if os(macOS)
import AppKit
import SwiftUI

// MARK: - Fábrica de paneles de aviso
//
// Los cinco avisos del notch (música, agente, espera, recordatorio y
// mensajes) crean EXACTAMENTE la misma ventana: sin bordes, click-
// through, nivel screenSaver, una por pantalla con notch y a 10 pt
// bajo el hueco. Antes cada aviso repetía ese montaje; aquí vive una
// sola vez y cada uno solo aporta su vista.

/// Tamaño de la píldora de aviso (por defecto: el de todos).
let toastPillSize = NSSize(width: 340, height: 64)

/// Casco de las píldora de aviso: GeometryReader + ZStack anclado arriba
/// + transición de entrada + animación.
///
/// Contenedor puro: cada aviso decide si es pulsable y qué acciones
/// lleva dentro (p. ej. snooze). Así se pueden meter botones dentro
/// sin el conflicto de botón-dentro-de-botón.
struct ToastShell<Content: View>: View {
    /// ¿Se muestra la píldora?
    let visible: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if visible {
                    content()
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .animation(.snappy(duration: 0.35), value: visible)
    }
}

/// Fondo de vidrio de las píldora de aviso: material fino + negro
/// 0.55 + lavado vertical del color del aviso + filo blanco.
///
/// Compartido por música, agente, espera y recordatorio: los cuatro
/// solo cambiaban el color (y uno la opacidad, 0.30/0.32, ya
/// imperceptible entre sí).
///
/// Con Liquid Glass activo (Apariencia → Liquid Glass) el material
/// fino se sustituye por el vidrio REAL de Apple, igual que en el
/// panel y en las tarjetas: los avisos también son de vidrio.
struct ToastGlass: View {
    /// Color del lavado vertical. `nil` = sin lavado.
    var tint: Color?
    @ObservedObject private var settings = NotchSettings.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return ZStack {
            if settings.liquidGlass {
                // Vidrio real de Apple (macOS26+; material en14/15).
                AppleGlassBase(radius: 18)
                shape.fill(Color.black.opacity(0.45))
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(0.55))
            }
            if let tint {
                shape.fill(
                    LinearGradient(
                        colors: [tint.opacity(0.31), tint.opacity(0.08)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            }
        }
        .overlay(shape.stroke(Color.white.opacity(0.1), lineWidth: 1))
        .shadow(radius: 16)
        .liquidGlass(settings.liquidGlass, radius: 18)
    }
}

/// Botón de posponer: menú compacto con 5 min, 30 min y 1 h.
/// Vive dentro de la píldora; el panel ya acepta clics mientras
/// la píldora está visible.
struct ToastSnoozeButton: View {
    var tint: Color = .white
    var onSnooze: (TimeInterval) -> Void

    var body: some View {
        Menu {
            Button(tr("toast.snooze5"))  { onSnooze(5 * 60) }
            Button(tr("toast.snooze30")) { onSnooze(30 * 60) }
            Button(tr("toast.snooze60")) { onSnooze(60 * 60) }
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint.opacity(0.75))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(0.10)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(tr("toast.snooze"))
    }
}

/// Panel de aviso transparente, por encima de todo y que nunca
/// intercepta clics. Quien acepta ratón (espera/recordatorio) lo
/// reactiva después según `state.visible`.
func makeToastPanel(frame: NSRect) -> NSPanel {
    let p = NSPanel(
        contentRect: frame,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.level = .screenSaver
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    p.hidesOnDeactivate = false
    p.ignoresMouseEvents = true
    return p
}

/// Reconstruye los paneles de un aviso: uno por pantalla con notch.
/// `make` monta la vista de cada ventana (ahí va el NSHostingView).
/// `size` permite que un aviso ocupe más alto (el de mensajes, que
/// puede desplegar la notificación completa); los demás usan el
/// tamaño por defecto.
func rebuildToastPanels(
    _ panels: inout [NSPanel],
    notches: [ScreenNotch],
    tag: String,
    size: NSSize = toastPillSize,
    make: (NSRect) -> NSPanel
) {
    panels.forEach { $0.orderOut(nil) }
    panels = []
    for entry in notches where entry.layout.hasNotch {
        let n = entry.layout.notchRect
        let w = size.width, h = size.height
        let frame = NSRect(x: n.midX - w / 2, y: n.minY - h - 10, width: w, height: h)
        fputs("NOTCH-\(tag) frame=\(frame)\n", stderr)
        panels.append(make(frame))
    }
    panels.forEach { $0.orderFrontRegardless() }
}
#endif
