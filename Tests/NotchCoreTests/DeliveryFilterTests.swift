import XCTest
@testable import NotchCore

final class DeliveryFilterTests: XCTestCase {
    // MARK: - Título

    func testDetectsDeliveriesInSpanish() {
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Entrega TP3"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Examen final de Álgebra"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Parcial 2 — Física"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Defensa de tesis"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Presentación del proyecto"))
    }

    func testDetectsDeliveriesInOtherLanguages() {
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Problem Set 4 due"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Midterm Exam"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Devoir maison de français"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Klausur Analysis"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Abgabe Übung 3"))
    }

    /// Los falsos positivos caros: una CLASE no es una entrega.
    func testIgnoresRegularClasses() {
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Álgebra lineal"))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Clase de prácticas"))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Laboratorio de química"))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Trabajo en grupo"))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Seminario"))
    }

    /// Palabra entera: «latest» no puede casar con «test».
    func testWordBoundaryPreventsPartialMatches() {
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Latest news"))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Testing session"))
        // «examen» como palabra SÍ cuenta (el contenido de un examen
        // también es algo que el estudiante apunta).
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Contenido del examen anterior"))
    }

    func testNormalizationIgnoresCaseAndAccents() {
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "EXAMEN FINAL"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "examen final"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Exámen Finál"))
        XCTAssertEqual(DeliveryFilter.normalize("Exámen  Finál!"), "examen final")
    }

    /// «tp» corto: también por prefijo (TP3, TP 3 ya normalizado).
    func testShortKeywordMatchesPrefixedTokens() {
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "TP3"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "TP final"))
    }

    // MARK: - Calendario (señal fuerte)

    func testDeliveryCalendarByName() {
        XCTAssertTrue(DeliveryFilter.isDeliveryCalendar("Entregas"))
        XCTAssertTrue(DeliveryFilter.isDeliveryCalendar("Deliveries"))
        XCTAssertTrue(DeliveryFilter.isDeliveryCalendar("Deadlines"))
        XCTAssertTrue(DeliveryFilter.isDeliveryCalendar("Prüfungen"))
        XCTAssertTrue(DeliveryFilter.isDeliveryCalendar("Examens"))
    }

    func testOrdinaryCalendarIsNotADelivery() {
        XCTAssertFalse(DeliveryFilter.isDeliveryCalendar("Clases"))
        XCTAssertFalse(DeliveryFilter.isDeliveryCalendar("Universidad"))
        XCTAssertFalse(DeliveryFilter.isDeliveryCalendar("Trabajo"))
        XCTAssertFalse(DeliveryFilter.isDeliveryCalendar("Personal"))
    }

    func testEmptyTitleDoesNotMatch() {
        XCTAssertFalse(DeliveryFilter.isDelivery(title: ""))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "   "))
    }

    // MARK: - Tipo (entrega vs examen)

    func testKindTellsExamsFromDeliveries() {
        XCTAssertEqual(DeliveryFilter.kind(title: "Examen final de Álgebra"), .exam)
        XCTAssertEqual(DeliveryFilter.kind(title: "Parcial 2 — Física"), .exam)
        XCTAssertEqual(DeliveryFilter.kind(title: "Klausur Analysis"), .exam)
        XCTAssertEqual(DeliveryFilter.kind(title: "Entrega TP3"), .delivery)
        XCTAssertEqual(DeliveryFilter.kind(title: "Problem Set 4 due"), .delivery)
        XCTAssertEqual(DeliveryFilter.kind(title: "Devoir maison de français"), .exam)
    }

    /// «entrega final» es una entrega, no un examen: las palabras de
    /// entrega tienen prioridad al decidir el tipo.
    func testDeliveryWordsWinOverExamWords() {
        XCTAssertEqual(DeliveryFilter.kind(title: "Entrega final del trabajo"), .delivery)
        XCTAssertEqual(DeliveryFilter.kind(title: "Deliverables finales"), .delivery)
    }

    /// Un examen también cuenta como «algo que rendir» para la insignia.
    func testExamsCountAsDeliverables() {
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Examen final"))
        XCTAssertTrue(DeliveryFilter.isDelivery(title: "Klausur"))
        XCTAssertFalse(DeliveryFilter.isDelivery(title: "Clase de prácticas"))
    }
}
