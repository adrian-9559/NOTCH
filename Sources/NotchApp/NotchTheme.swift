#if os(macOS)
import SwiftUI

/// Sistema visual de NOTCH: «Instrumento de precisión».
///
/// Una sola fuente de verdad para color, radio, espacio y movimiento.
/// Panel, Ajustes y las funciones de productividad heredan estos tokens;
/// cualquier vista con un radio o una sombra propios es un error de estilo.
enum Theme {
    // MARK: - Color

    /// Fondo del panel y de Ajustes (grafito casi negro).
    static let base = Color(hex: "0A0A0B")
    /// Módulo elevado (sidebar, tarjetas planas).
    static let surface = Color(hex: "141416")
    /// Hover / fila activa.
    static let surfaceHi = Color(hex: "1C1C1F")
    /// Texto primario (tinta hueso).
    static let ink = Color(hex: "F2F0EC")
    /// Texto secundario.
    static let ink2 = Color(hex: "A8A5A0")
    /// Metadatos y etiquetas.
    static let ink3 = Color(hex: "6E6B66")
    /// Filete de 1 px.
    static let hairline = Color.white.opacity(0.08)
    /// Filete algo más marcado para separar módulos.
    static let hairlineStrong = Color.white.opacity(0.14)

    /// Acento del usuario. Único color saturado del sistema (<10 % de
    /// la superficie); nunca se usa como fondo de bloques grandes.
    static var accent: Color { NotchSettings.shared.accent }

    // MARK: - Geometría

    /// Único radio del sistema.
    static let radius: CGFloat = 10
    /// Radio de controles pequeños (píldoras de navbar, chips).
    static let radiusControl: CGFloat = 7

    /// Escala única de espacio.
    enum space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: - Movimiento

    static let durFast: Double = 0.12
    static let durBase: Double = 0.22
    static let durSlow: Double = 0.42

    static var easeOut: Animation { .easeOut(duration: durBase) }
    static var easeFast: Animation { .easeOut(duration: durFast) }

    // MARK: - Tipografía

    /// Título de módulo (SF Pro Display).
    static func title(_ size: CGFloat = 22) -> Font {
        .system(size: size, weight: .semibold)
    }

    /// Etiqueta de módulo (SF Mono, tracking amplio).
    static func label(_ size: CGFloat = 10) -> Font {
        .notchMono(size)
    }
}

// MARK: - Encabezado de módulo

/// Cabecera de una página de Ajustes o de una sección del panel:
/// número de índice, título grande, subtítulo y filete inferior.
struct ThemeModuleHeader: View {
    var index: String? = nil
    var title: String
    var subtitle: String? = nil
    var trailing: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.space.s) {
                if let index {
                    Text(index)
                        .font(Theme.label(11))
                        .foregroundStyle(Theme.accent)
                        .monospacedDigit()
                }
                Text(title)
                    .font(Theme.title())
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: Theme.space.m)
                if let trailing { trailing }
            }
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Módulo plano

/// Sección con filete: título mono, contenido y separación por
/// hairlines. Sustituye a las tarjetas anidadas del diseño anterior.
struct ThemeSection<Content: View>: View {
    var label: String
    var icon: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space.m) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.ink3)
                }
                Text(label.uppercased())
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.ink3)
                    .kerning(1.2)
                Spacer(minLength: 0)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.space.m)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }
}

// MARK: - Fila de ajuste

/// Fila con etiqueta a la izquierda y control a la derecha, separada
/// por un filete. Sin cajas dentro de cajas.
struct ThemeRow<Control: View>: View {
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: Theme.space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.space.s)
            control
        }
        .padding(.vertical, Theme.space.s)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }
}
#endif
