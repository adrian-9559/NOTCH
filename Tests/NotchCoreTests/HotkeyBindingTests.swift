import XCTest
@testable import NotchCore

final class HotkeyBindingTests: XCTestCase {
    func testSingleKeyIsDoubleTap() {
        let b = HotkeyBinding.parse("v")
        XCTAssertNotNil(b)
        XCTAssertFalse(b!.isChord)
        XCTAssertEqual(b!.canonical, "v")
    }

    func testSingleKeyCaseInsensitive() {
        XCTAssertEqual(HotkeyBinding.parse("K")?.canonical, "k")
    }

    func testChordParses() {
        let b = HotkeyBinding.parse("cmd+opt+v")
        XCTAssertNotNil(b)
        XCTAssertTrue(b!.isChord)
        XCTAssertTrue(b!.cmd && b!.opt)
        XCTAssertFalse(b!.ctrl || b!.shift)
        XCTAssertEqual(b!.key, "v")
    }

    func testChordCaseAndOrderInsensitive() {
        XCTAssertEqual(HotkeyBinding.parse("Opt+Cmd+V")?.canonical, "cmd+opt+v")
        XCTAssertEqual(HotkeyBinding.parse("SHIFT+cmd+k")?.canonical, "cmd+shift+k")
    }

    func testChordDisplay() {
        XCTAssertEqual(HotkeyBinding.parse("cmd+opt+v")?.display, "⌘⌥V")
        XCTAssertEqual(HotkeyBinding.parse("ctrl+shift+k")?.display, "⌃⇧K")
    }

    func testSpace() {
        XCTAssertEqual(HotkeyBinding.parse("space")?.key, "space")
        XCTAssertEqual(HotkeyBinding.parse("cmd+space")?.canonical, "cmd+space")
        XCTAssertEqual(HotkeyBinding.parse("cmd+space")?.display, "⌘␣")
    }

    func testInvalid() {
        XCTAssertNil(HotkeyBinding.parse(""))
        XCTAssertNil(HotkeyBinding.parse("   "))
        XCTAssertNil(HotkeyBinding.parse("cmd")) // modificador sin tecla
        XCTAssertNil(HotkeyBinding.parse("foo")) // multi-char sin "+"
        XCTAssertNil(HotkeyBinding.parse("cmd+foo"))
        XCTAssertNil(HotkeyBinding.parse("cmd+cmd+v")) // duplicado
        XCTAssertNil(HotkeyBinding.parse("win+v")) // modificador desconocido
    }

    func testMatchesExactModifiers() {
        let b = HotkeyBinding.parse("cmd+opt+v")!
        XCTAssertTrue(b.matches(cmd: true, ctrl: false, opt: true, shift: false, key: "v"))
        XCTAssertTrue(b.matches(cmd: true, ctrl: false, opt: true, shift: false, key: "V"))
        XCTAssertFalse(b.matches(cmd: true, ctrl: false, opt: false, shift: false, key: "v"))
        XCTAssertFalse(b.matches(cmd: true, ctrl: true, opt: true, shift: false, key: "v"))
        XCTAssertFalse(b.matches(cmd: true, ctrl: false, opt: true, shift: false, key: "k"))
    }
}
