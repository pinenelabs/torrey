import CoreGraphics
import XCTest
@testable import TorreyEditor

final class CaretViewportTests: XCTestCase {
    func testAnchorCorrectionStopsAtEachViewportEdge() {
        let visible = CGRect(x: 0, y: 300, width: 400, height: 200)
        let caret = CGRect(x: 10, y: 450, width: 2, height: 20)
        XCTAssertEqual(CaretViewport.scrollDelta(for: caret, in: visible), 0)
        XCTAssertEqual(CaretViewport.scrollDelta(for: caret, in: visible, preserving: 17), 17)
        XCTAssertEqual(CaretViewport.scrollDelta(for: caret, in: visible, preserving: 900), 150)
        XCTAssertEqual(CaretViewport.scrollDelta(for: caret, in: visible, preserving: -900), -30)
        XCTAssertEqual(CaretViewport.scrollDelta(for: caret.offsetBy(dx: 0, dy: -165), in: visible), -15)
        XCTAssertEqual(CaretViewport.scrollDelta(for: caret.offsetBy(dx: 0, dy: 48), in: visible), 18)
    }

    func testOversizedLineUsesTheObscuredEdge() {
        let visible = CGRect(x: 0, y: 20, width: 350, height: 10)
        let line = CGRect(x: 10, y: 15, width: 1, height: 22)
        XCTAssertEqual(CaretViewport.scrollDelta(for: line, in: visible), 7)
        XCTAssertEqual(CaretViewport.scrollDelta(for: line.offsetBy(dx: 0, dy: -10), in: visible), -15)
    }
}
