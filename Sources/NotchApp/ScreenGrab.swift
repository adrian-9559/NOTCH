#if os(macOS)
import AppKit
import CoreGraphics

// MARK: - Captura de pantalla bajo demanda (utilidad de diagnóstico)
//
// Existe por un problema concreto de TCC: la cadena
// `herdr → zsh → opencode →` la herramienta hereda la identidad del
// proceso responsable, y el panel de «Grabación de pantalla» solo
// deja AÑADIR APLICACIONES — un binario de Homebrew (`herdr`) no
// aparece y no se puede seleccionar. NOTCH sí es una app, así que el
// permiso es SUYO (y con la firma estable `com.notch.dev` vale para
// el build de desarrollo y para el de release).
//
// Se expone por argumento de lanzamiento (`--screenshot <ruta>`) y
// por aviso distribuido, para poder pedirla sin reiniciar la app.
enum ScreenGrab {
    static let note = Notification.Name("notch.screenshot")

    /// ¿Hay permiso? Si no, se pide: macOS muestra el diálogo con el
    /// nombre de NOTCH y el usuario lo añade a la lista.
    @discardableResult
    static func requestPermission() -> Bool {
        guard !CGPreflightScreenCaptureAccess() else { return true }
        fputs("NOTCH-CAP sin permiso de Grabación de pantalla; se pide\n", stderr)
        _ = CGRequestScreenCaptureAccess()
        return false
    }

    /// Escribe un PNG de la pantalla en `path`. Devuelve false si no
    /// hay permiso o si el sistema no devuelve la imagen.
    @discardableResult
    static func capture(to path: String) -> Bool {
        guard requestPermission() else { return false }
        // CGDisplayCreateImage está marcado como obsoleto desde macOS14
        // pero sigue siendo la vía que respeta el permiso de
        // Grabación de pantalla sin traer ScreenCaptureKit entero.
        guard let img = CGDisplayCreateImage(CGMainDisplayID()) else {
            fputs("NOTCH-CAP la imagen salió nil (¿permiso revocado?)\n", stderr)
            return false
        }
        let rep = NSBitmapImageRep(cgImage: img)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            fputs("NOTCH-CAP no se pudo convertir a PNG\n", stderr)
            return false
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            fputs("NOTCH-CAP ok \(path) \(img.width)x\(img.height)\n", stderr)
            // Frame de Ajustes EN ESTE INSTANTE: la ventana se mueve
            // sola (baja cuando se despliega el panel), así que sin
            // esto los recortes salen siempre desalineados.
            if let f = SettingsWindowController.shared.currentFrame {
                fputs("NOTCH-CAP settings=\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width)),\(Int(f.height))\n", stderr)
            }
            return true
        } catch {
            fputs("NOTCH-CAP error escribiendo: \(error.localizedDescription)\n", stderr)
            return false
        }
    }
}
#endif
