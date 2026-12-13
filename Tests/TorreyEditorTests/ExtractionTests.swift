import XCTest
@testable import TorreyEditor
final class ExtractionTests: XCTestCase { func testModes() { XCTAssertEqual(EditorMode.render.title, "MD Render") } }
