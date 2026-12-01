import XCTest
@testable import NotchCore

final class NavLayoutTests: XCTestCase {
    // Tu máquina: notch de 208 pt en panel de 680 pt.
    func testCapacityOn208Notch() {
        let side = NavLayout.sideWidth(notchWidth: 208)
        XCTAssertEqual(side, 216, accuracy: 0.5)
        XCTAssertEqual(NavLayout.bandWidth(notchWidth: 208), 224, accuracy: 0.5)

        let cap = NavLayout.capacity(notchWidth: 208)
        XCTAssertEqual(cap.left, 6)
        XCTAssertEqual(cap.right, 3)
        XCTAssertEqual(NavLayout.maxVisible(notchWidth: 208), 9)
    }

    /// Ninguna píldora puede caer dentro del notch: comprobar que el
    /// último botón de cada lado termina antes de empezar la banda.
    func testNoPillTouchesTheNotch() {
        for nw: CGFloat in [162, 180, 208, 240] {
            let side = NavLayout.sideWidth(notchWidth: nw)
            let pitch = NavLayout.pillWidth + NavLayout.pillSpacing
            let cap = NavLayout.capacity(notchWidth: nw)

            let leftUsed = NavLayout.pillWidth * CGFloat(cap.left)
                + NavLayout.pillSpacing * CGFloat(max(0, cap.left - 1))
            let rightUsed = NavLayout.pillWidth * CGFloat(cap.right)
                + NavLayout.pillSpacing * CGFloat(max(0, cap.right - 1))
                + NavLayout.chromeWidth

            XCTAssertLessThanOrEqual(leftUsed, side + 0.5,
                                     "izquierda desborda con notch \(nw)")
            XCTAssertLessThanOrEqual(rightUsed, side + 0.5,
                                     "derecha desborda con notch \(nw)")
            // Y las mitades son simétricas: la banda queda centrada.
            XCTAssertEqual(side * 2 + NavLayout.bandWidth(notchWidth: nw),
                           NavLayout.panelWidth - NavLayout.padding * 2,
                           accuracy: 0.5)
            _ = pitch
        }
    }

    /// Sin notch no hay banda: caben todas las pestañas.
    func testNoNotchFitsEveryTab() {
        XCTAssertEqual(NavLayout.bandWidth(notchWidth: nil), 0)
        XCTAssertEqual(NavLayout.bandWidth(notchWidth: 0), 0)
        XCTAssertEqual(NavLayout.bandWidth(notchWidth: 1), 0)
        XCTAssertGreaterThanOrEqual(NavLayout.maxVisible(notchWidth: nil), 12)
    }

    /// Un notch más estrecho deja más sitio: el tope SUBE solo.
    /// (162 → banda 178 → lado 239 → 7+3 = 10; 208 → lado 216 → 6+3 = 9).
    func testNarrowNotchRaisesTheCap() {
        let narrow = NavLayout.maxVisible(notchWidth: 162)
        let wide = NavLayout.maxVisible(notchWidth: 208)
        XCTAssertGreaterThanOrEqual(narrow, wide)
        XCTAssertEqual(wide, 9)
        XCTAssertEqual(narrow, 10)
    }

    /// Un notch más ancho deja menos sitio: el tope BAJA.
    func testWideNotchLowersTheCap() {
        let wide = NavLayout.maxVisible(notchWidth: 240)
        XCTAssertLessThanOrEqual(wide, NavLayout.maxVisible(notchWidth: 208))
    }

    /// El chrome no puede comerse el lado derecho entero: aunque sea
    /// enorme, sigue habiendo sitio para una pestaña.
    func testAtLeastOneTabPerSide() {
        let cap = NavLayout.capacity(notchWidth: 1000)
        XCTAssertGreaterThanOrEqual(cap.left, 1)
        XCTAssertGreaterThanOrEqual(cap.right, 1)
    }

    /// El chrome reservado es exactamente lo que dibuja la vista.
    func testChromeMatchesTheButtons() {
        XCTAssertEqual(NavLayout.chromeWidth,
                       NavLayout.badgeWidth + NavLayout.gearWidth
                        + NavLayout.overflowWidth + NavLayout.chromeGap * 3)
        // La píldora es icono 26 + padding 2 a cada lado.
        XCTAssertEqual(NavLayout.pillWidth, 30)
    }
}
