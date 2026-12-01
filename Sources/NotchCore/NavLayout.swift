import CoreGraphics
import Foundation

/// Geometría de la fila de la navbar: cuántas pestañas caben a cada
/// lado del notch físico.
///
/// Pura y testeable (sin AppKit), igual que `NotchLayout`. **La vista
/// usa las mismas constantes que esta función**, así que el tope que
/// se calcula aquí es exactamente el que se dibuja: no puede haber
/// píldoras debajo del notch por desajuste entre código y medida.
public enum NavLayout {
    // MARK: - Constantes de la fila (fuente única de verdad)

    /// Ancho fijo del panel.
    public static let panelWidth: CGFloat = 680
    /// Padding horizontal del contenido de la navbar.
    public static let padding: CGFloat = 12
    /// Píldora: icono 26 pt + área de clic de 2 pt a cada lado.
    public static let pillWidth: CGFloat = 30
    /// Altura de la píldora (icono 20 + padding 2). Es la que deben
    /// tener también los indicadores del hueco de la insignia.
    public static let pillHeight: CGFloat = 24
    /// Separación entre píldoras.
    public static let pillSpacing: CGFloat = 3
    /// Aire a cada lado de la banda de exclusión del notch.
    public static let bandMargin: CGFloat = 8
    /// Hueco reservado para la insignia de tareas (ancho fijo para
    /// que la fila no salte al aparecer/desaparecer).
    public static let badgeWidth: CGFloat = 40
    /// Botón de ajustes (28 + padding 4 a cada lado).
    public static let gearWidth: CGFloat = 36
    /// Botón «⋯» de desbordamiento (misma píldora que el resto).
    public static let overflowWidth: CGFloat = 30
    /// Separación del chrome derecho (insignia/engranaje/⋯).
    public static let chromeGap: CGFloat = 3

    /// Chrome fijo del lado derecho: insignia + engranaje + ⋯ + gaps.
    /// Reservado SIEMPRE, esté o no visible la insignia.
    public static let chromeWidth: CGFloat =
        badgeWidth + gearWidth + overflowWidth + chromeGap * 3

    // MARK: - Geometría

    /// Banda de exclusión centrada en el notch. `0` en Macs sin notch
    /// o con pantalla externa: ahí no hay nada que evitar.
    public static func bandWidth(notchWidth: CGFloat?) -> CGFloat {
        guard let nw = notchWidth, nw > 1 else { return 0 }
        return nw + bandMargin * 2
    }

    /// Ancho útil por lado. `panelWidth - padding*2` repartido en dos
    /// mitades iguales con la banda en medio (el notch está centrado
    /// en la pantalla y el panel también).
    public static func sideWidth(notchWidth: CGFloat?) -> CGFloat {
        (panelWidth - padding * 2 - bandWidth(notchWidth: notchWidth)) / 2
    }

    /// Cuántas pestañas caben a cada lado del notch.
    ///
    /// `n` píldoras ocupan `pillWidth*n + pillSpacing*(n-1)`, es decir
    /// `pitch*n - pillSpacing` con `pitch = pillWidth + pillSpacing`.
    public static func capacity(notchWidth: CGFloat?) -> (left: Int, right: Int) {
        let side = sideWidth(notchWidth: notchWidth)
        let pitch = pillWidth + pillSpacing
        let left = Int((side + pillSpacing) / pitch)
        let right = Int((side - chromeWidth + pillSpacing) / pitch)
        // Siempre al menos una pestaña por lado: el panel no puede
        // quedarse sin navegación por un notch desmesurado.
        return (max(1, left), max(1, right))
    }

    /// Tope total de pestañas visibles.
    public static func maxVisible(notchWidth: CGFloat?) -> Int {
        let c = capacity(notchWidth: notchWidth)
        return c.left + c.right
    }
}
