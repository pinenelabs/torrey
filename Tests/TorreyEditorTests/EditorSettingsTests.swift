import Foundation
import XCTest
import Torrey
@testable import TorreyEditor

final class EditorSettingsTests: XCTestCase {
    func testSavedThemesOverrideTheInitialThemeWithoutRewritingPreferences() throws {
        let name = "theme-" + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }

        XCTAssertEqual(EditorSettings(defaults: store).markdownTheme, .torrey)
        XCTAssertEqual(EditorSettings(defaults: store, defaultMarkdownTheme: .gitHub).markdownTheme, .gitHub)
        XCTAssertNil(store.object(forKey: "markdownTheme"))
        for theme in MarkdownTheme.allCases {
            store.set(theme.rawValue, forKey: "markdownTheme")
            XCTAssertEqual(EditorSettings(defaults: store).markdownTheme, theme)
            XCTAssertEqual(EditorSettings(defaults: store, defaultMarkdownTheme: .preview).markdownTheme, theme)
            XCTAssertEqual(store.string(forKey: "markdownTheme"), theme.rawValue)
        }
        store.set("unknown", forKey: "markdownTheme")
        XCTAssertEqual(EditorSettings(defaults: store).markdownTheme, .torrey)
        XCTAssertEqual(store.string(forKey: "markdownTheme"), "unknown")
        XCTAssertEqual(QuickLookRenderConfiguration.macDefault.theme, .torrey)
        XCTAssertEqual(QuickLookRenderConfiguration.iosDefault.theme, .torrey)
    }

    func testHostStoresRoundTripIndependentlyWithSharedDefaults() throws {
        let names = ["preferences-hostA-" + UUID().uuidString, "preferences-hostB-" + UUID().uuidString]
        let stores = names.map { UserDefaults(suiteName: $0)! }
        defer { for (name, store) in zip(names, stores) { store.removePersistentDomain(forName: name) } }
        let hostA = EditorSettings(defaults: stores[0])
        let hostB = EditorSettings(defaults: stores[1])
        XCTAssertEqual(hostA.values, hostB.values)
        XCTAssertEqual(hostA.fontSize, 12)
        XCTAssertEqual(hostA.fontFamily, .sfMono)
        XCTAssertEqual(hostA.markdownTheme, .torrey)
        XCTAssertEqual(hostA.theme, .system)
        XCTAssertFalse(hostA.flowParagraphsInRender)
        XCTAssertEqual(hostA.lineSpacing, 2)
        XCTAssertEqual(hostA.headerSpacing, 8)
        XCTAssertTrue(hostA.headerSizes)
        XCTAssertFalse(hostA.highlightHeaderSizes)
        hostA.fontSize = 22; hostA.fontFamily = .sf
        hostA.markdownTheme = .gitHub; hostA.theme = .dark
        hostA.flowParagraphsInRender = true; hostA.lineSpacing = 8
        hostA.highlightHeaderSizes = true
        hostA.headerSpacing = 14
        hostA.headerSizes = false; hostA.showLineNumbers = true
        hostA.showStatusBar = false; hostA.spellCheckEnabled = false
        hostA.autoCorrectionEnabled = true; hostA.defaultMode = .highlight
        let reloaded = EditorSettings(defaults: stores[0])
        XCTAssertEqual(reloaded.values, hostA.values)
        XCTAssertEqual(reloaded.defaultMode, .highlight)
        XCTAssertEqual(reloaded.headerSpacing, 14)
        XCTAssertEqual(hostB.headerSpacing, 8)
        XCTAssertTrue(reloaded.highlightHeaderSizes)
        XCTAssertFalse(reloaded.headerSizes)
        XCTAssertFalse(hostB.highlightHeaderSizes)
        XCTAssertEqual(hostB.fontSize, 12)
        XCTAssertFalse(hostB.flowParagraphsInRender)
        XCTAssertEqual(hostB.theme, .system)
        for family in FontFamily.settingsChoices {
            reloaded.fontFamily = family
            XCTAssertEqual(EditorSettings(defaults: stores[0]).fontFamily, family)
            XCTAssertEqual(hostB.fontFamily, .sfMono)
        }
        reloaded.fontSize = 100; XCTAssertEqual(reloaded.fontSize, 28)
        reloaded.fontSize = -10; XCTAssertEqual(reloaded.fontSize, 7)
        reloaded.headerSpacing = 100; XCTAssertEqual(reloaded.headerSpacing, 32)
        reloaded.headerSpacing = -1; XCTAssertEqual(reloaded.headerSpacing, 0)
        XCTAssertEqual(EditorSettings(defaults: stores[0]).headerSpacing, 0)
        reloaded.lineSpacing = 500; XCTAssertEqual(reloaded.lineSpacing, 16)

        XCTAssertEqual(hostB.monospaceFontFamily, .sfMono)
        for family in FontFamily.monospacedChoices {
            reloaded.monospaceFontFamily = family
            XCTAssertEqual(EditorSettings(defaults: stores[0]).monospaceFontFamily, family)
            XCTAssertEqual(hostB.monospaceFontFamily, .sfMono)
        }
        reloaded.monospaceFontFamily = .sf
        XCTAssertEqual(reloaded.monospaceFontFamily, .sfMono)
        XCTAssertEqual(EditorSettings(defaults: stores[0]).monospaceFontFamily, .sfMono)
    }
}
