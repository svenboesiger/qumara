import AppIntents
import XCTest
@testable import Ujelang

/// P1.4, P3.2: the phrases Siri and the Shortcuts app know, as the built app carries them.
final class InsightIntentsTests: XCTestCase {
    /// The first phrase of each shortcut, which names its set in `AppShortcuts.xcstrings`.
    private static let shortcuts = [
        "Get visits in ${applicationName}",
        "Open a site in ${applicationName}",
        "Live visitors in ${applicationName}",
        "Top pages in ${applicationName}",
        "Summarise a site in ${applicationName}",
        "Make a report in ${applicationName}",
    ]

    func testShortcutPhrasesAllNameTheApp() throws {
        // The system takes at most 10 shortcuts of an app.
        XCTAssertEqual(QumaraShortcuts.appShortcuts.count, Self.shortcuts.count)
        XCTAssertLessThanOrEqual(QumaraShortcuts.appShortcuts.count, 10)

        for language in ["en", "de"] {
            let url = try XCTUnwrap(
                Bundle.main.url(forResource: "AppShortcuts", withExtension: "strings", subdirectory: nil, localization: language),
                "No phrases for \(language)"
            )
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            // "#!SET#!_<first phrase>[<index>]" → phrase
            var sets: [String: [String]] = [:]
            for (key, phrase) in table {
                let name = key.replacingOccurrences(of: "#!SET#!_", with: "")
                    .replacingOccurrences(of: #"\[\d+\]$"#, with: "", options: .regularExpression)
                sets[name, default: []].append(phrase)
                XCTAssertTrue(phrase.contains("${applicationName}"), "\(language): \"\(phrase)\" doesn't name the app")
            }
            XCTAssertEqual(Set(sets.keys), Set(Self.shortcuts), language)
            for (name, phrases) in sets {
                XCTAssertEqual(Set(phrases).count, phrases.count, "\(language): a phrase of \"\(name)\" is there twice")
                XCTAssertTrue(phrases.contains { $0.contains("${site}") }, "\(language): \"\(name)\" has no phrase with the site")
                XCTAssertTrue(phrases.contains { !$0.contains("${site}") }, "\(language): \"\(name)\" has no phrase without the site")
            }
        }
    }
}
