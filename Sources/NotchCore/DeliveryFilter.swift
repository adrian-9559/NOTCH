import Foundation

/// Detecta entregas y exámenes en el calendario.
///
/// Puro y testeable (sin EventKit). Se usan DOS señales, de más a
/// menos fiable:
///
///  1. **El nombre del calendario.** Quien organiza sus entregas en
///     un calendario propio ya las tiene etiquetado: es la señal
///     limpia y no depende de cómo redacte cada uno sus eventos.
///  2. **El título del evento**, por si todo va en el calendario
///     general. Aquí se recortan las palabras ambiguas («práctica»,
///     «trabajo», «test»): una clase de prácticas no es una entrega,
///     y una falsa alarma en la navbar cuesta más que una entrega
///     de más.
public enum DeliveryFilter {
    /// Nombres de calendario que ya significan «entregas».
    public static let calendarKeywords: [String] = [
        "entrega", "entregas", "deliver", "delivery", "deliveries",
        "due", "deadline", "deadlines",
        "exam", "examen", "examenes", "examens", "prufung", "prufungen",
        "devoir", "devoirs", "abgabe", "abgaben", "klausur", "klausuren",
    ]

    /// Entregas (título del evento).
    static let deliveryKeywords: [String] = [
        // español
        "entrega", "presentacion", "tp", "tpe",
        // inglés
        "deliver", "delivery", "deliverables", "due", "submit",
        "submission", "assignment", "homework",
        // francés
        "rendu",
        // alemán
        "abgabe", "hausaufgabe",
    ]

    /// Exámenes (título del evento).
    static let examKeywords: [String] = [
        // español
        "examen", "parcial", "recuperatorio", "defensa", "sustentacion",
        "quiz",
        // inglés
        "exam", "midterm", "defense", "quiz",
        // francés
        "devoir", "controle", "soutenance",
        // alemán
        "prufung", "klausur", "verteidigung",
    ]

    /// ¿El evento es algo que hay que entregar o rendir? (la insignia)
    public static func isDelivery(title: String) -> Bool {
        let hay = normalize(title)
        return matches(hay, keywords: deliveryKeywords)
            || matches(hay, keywords: examKeywords)
    }

    /// ¿Qué es? Para que la insignia no llame «entrega» a un examen.
    /// Se comprueban primero las ENTREGAS: «entrega final» es una
    /// entrega, no un examen.
    public enum Kind: Equatable { case delivery, exam }

    public static func kind(title: String) -> Kind {
        let hay = normalize(title)
        if matches(hay, keywords: deliveryKeywords) { return .delivery }
        if matches(hay, keywords: examKeywords) { return .exam }
        return .delivery
    }

    /// ¿Pertenece a un calendario de entregas? (señal 1)
    public static func isDeliveryCalendar(_ name: String) -> Bool {
        matches(normalize(name), keywords: calendarKeywords)
    }

    /// Minúsculas, sin tildes y con todo lo no alfanumérico en
    /// espacios: así «Examen FINAL» y «examen final» son iguales.
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive],
                               locale: Locale(identifier: "en_US_POSIX"))
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    /// Coincidencia por palabra entera. La cadena va « espaciada » a
    /// ambos lados, así «latest» no puede casar con «test». Se admite
    /// también el plural regular («exam» → «exams»).
    private static func matches(_ hay: String, keywords: [String]) -> Bool {
        let padded = " \(hay) "
        for k in keywords
        where padded.contains(" \(k) ") || padded.contains(" \(k)s ") {
            return true
        }
        // Cortos («tp», «tp3»): también por prefijo de token.
        for k in keywords where k.count <= 3 {
            for token in hay.split(separator: " ") where token.hasPrefix(k) {
                return true
            }
        }
        return false
    }
}
