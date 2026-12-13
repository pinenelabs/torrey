import AppKit
import XCTest
@testable import TorreyEditor

@MainActor
final class ParagraphSpacingSettingsTests: XCTestCase {
    func testBaselineValuesPersistAndScaleWithoutRewritingPreferences() async throws {
        let name = "ParagraphSpacingSettingsTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = EditorSettings(defaults: defaults)
        XCTAssertEqual(settings.fontSize, 12)
        XCTAssertEqual(settings.lineSpacing, 2)
        XCTAssertEqual(settings.paragraphSpacing, 2)
        XCTAssertEqual(settings.headerSpacing, 8)
        XCTAssertTrue(settings.collapseHeaderSpacingAfterBlankLine)
        settings.collapseHeaderSpacingAfterBlankLine = false
        XCTAssertFalse(settings.values.collapseHeaderSpacingAfterBlankLine)
        XCTAssertFalse(EditorSettings(defaults: defaults).collapseHeaderSpacingAfterBlankLine)
        settings.paragraphSpacing = 5
        settings.fontSize = 18
        XCTAssertEqual(settings.spacing(for: 18).paragraph, 7.5)
        XCTAssertEqual(settings.paragraphSpacing, 5)
        XCTAssertEqual(EditorSettings(defaults: defaults).paragraphSpacing, 5)
        settings.paragraphSpacing = -1
        XCTAssertEqual(settings.paragraphSpacing, 0)
        settings.paragraphSpacing = 100
        XCTAssertEqual(settings.paragraphSpacing, 32)
    }
}
