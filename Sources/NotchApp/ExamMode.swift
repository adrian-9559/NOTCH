#if os(macOS)
import Foundation
import SwiftUI

// MARK: - Modo examen

/// Silencia las interrupciones mientras el usuario estudia o hace un
/// examen: píldoras de agentes, mensajes, recordatorios y Telegram.
///
/// Un solo punto de corte: cada aviso pregunta `shouldMute(_:)` antes
/// de mostrarse. **Los avisos suprimidos se cuentan y se guardan** —
/// al salir se pueden revisar, así que el silencio no es perderse
/// nada en secreto.
///
/// No se silencia la música: es el propio usuario quien la pone, no
/// algo que le saca de la concentración.
///
/// Igual que `AgentToastState` y cía: clase plana, disciplina de hilo
/// principal por convención (así `ExternalNotify.notify`, que es
/// nonisolated, puede preguntarlo sin aislamiento).
final class ExamMode: ObservableObject {
    static let shared = ExamMode()

    /// Textos suprimidos desde que se activó (para revisarlos al salir).
    @Published private(set) var suppressed: [String] = []

    private init() {
        // Estado al arrancar: comprueba que el ajuste sobrevive a un
        // reinicio (se guarda en UserDefaults).
        fputs("NOTCH-EXAM arranque activo=\(NotchSettings.shared.focusSilence)\n", stderr)
    }

    /// ¿Silencio activo? Lo manda el ajuste persistido.
    var active: Bool { NotchSettings.shared.focusSilence }

    /// `true` = hay que saltarse el aviso, y queda registrado.
    func shouldMute(_ label: String) -> Bool {
        guard NotchSettings.shared.focusSilence else { return false }
        fputs("NOTCH-EXAM mute \(label.prefix(60))\n", stderr)
        // Tope por seguridad: un detector clavado no puede llenar la
        // memoria con cientos de entradas idénticas.
        if suppressed.count < 200, suppressed.last != label {
            suppressed.append(label)
        }
        return true
    }

    /// Activa el silencio (empieza la cuenta de suprimidos).
    func on() {
        NotchSettings.shared.focusSilence = true
        suppressed = []
        fputs("NOTCH-EXAM on\n", stderr)
    }

    /// Desactiva el silencio. **No** borra la cuenta: la pestaña Focus
    /// la muestra un momento al salir, para que el usuario sepa lo que
    /// se perdió mientras estudiaba.
    func off() {
        NotchSettings.shared.focusSilence = false
        fputs("NOTCH-EXAM off suprimidos=\(suppressed.count)\n", stderr)
    }

    /// Cambia el estado (para el interruptor de la pestaña Focus).
    func toggle() { active ? off() : on() }
}
#endif
