import SnapshotTesting
import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit
import XCTest

/// N4.3 and N4.4: the Watch's screens and complications, drawn by iOS in the widths of the smallest and the largest
/// Watch. Lists, bars and fonts look different on a Watch; these show wrapping, order and texts.
@MainActor
final class WatchSnapshotTests: XCTestCase {
    override func setUp() {
        super.setUp()
        if ProcessInfo.processInfo.environment["UJELANG_RECORD_SNAPSHOTS"] == "1" {
            isRecording = true
        }
    }

    private static let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
    private static let small = CGFloat(162)
    private static let large = CGFloat(205)

    private func assertWatch<V: View>(
        _ view: V, width: CGFloat, height: CGFloat, size: UIContentSizeCategory = .large, locale: String = "en_US", named name: String,
        testName: String = #function
    ) {
        let framed = view
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: locale))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            .frame(width: width, height: height)
            .background(Color.black)
        let traits = UITraitCollection { traits in
            traits.userInterfaceStyle = .dark
            traits.preferredContentSizeCategory = size
        }
        assertSnapshot(
            of: framed, as: .storedImage(drawHierarchyInKeyWindow: false, layout: .fixed(width: width, height: height), traits: traits),
            named: name, testName: testName
        )
    }

    // MARK: - Contents

    private func site(_ id: Int, _ name: String, _ visits: Int, before: Int) -> SiteOverviewItem {
        SiteOverviewItem(id: id, label: name, mainURL: "", visits: visits, previousVisits: before, pageviews: visits * 3, actions: visits * 3)
    }

    private func siteContent(
        name: String = "Alpenblog", visits: Int = 1420, age: TimeInterval = 0, status: WidgetEntryStatus = .live, live: LiveWidgetEntryData? = nil,
        problem: WatchProblem? = nil
    ) -> WatchSiteContent {
        let demo = WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.now)
        return WatchSiteContent(
            site: SiteWidgetEntryData(
                profileID: UUID(), siteID: 1, siteName: name, visitsToday: visits, delta: demo.delta, sparkline: demo.sparkline, topPages: [],
                fetchedAt: Self.now.addingTimeInterval(-age), status: status, deepLinkURL: demo.deepLinkURL, pageviewsToday: visits * 3
            ),
            live: live, problem: problem
        )
    }

    private func liveEntry(_ visitors: Int = 12, age: TimeInterval = 0, status: WidgetEntryStatus = .live) -> LiveWidgetEntryData {
        LiveWidgetEntryData(
            profileID: UUID(), siteID: 1, siteName: "Alpenblog", visitors: visitors, fetchedAt: Self.now.addingTimeInterval(-age), status: status,
            deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
        )
    }

    private var demoContent: WatchSiteContent {
        WatchSiteContent(
            site: WidgetDataLoader.demoSiteEntry(includeTopPages: false, now: Self.now), live: WidgetDataLoader.demoLiveEntry(now: Self.now), problem: nil
        )
    }

    private func sitesView(_ content: WatchSitesContent?, isConnected: Bool = true) -> some View {
        NavigationStack {
            WatchSitesView(content: content, isConnected: isConnected, now: Self.now, startDemoMode: {})
                .listStyle(.plain)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func sitesContent(favourites: [Int] = [3], age: TimeInterval = 0, problem: WatchProblem? = nil) -> WatchSitesContent {
        let sites = [
            site(1, "Alpenblog", 1420, before: 1243), site(2, "Dokumentation und Hilfe", 1_234_567, before: 1_300_000),
            site(3, "Shop", 1, before: 0),
        ]
        return WatchSitesContent(
            entry: TopSitesWidgetEntryData(
                profileID: UUID(), profileName: "Server", sites: sites, fetchedAt: Self.now.addingTimeInterval(-age), status: .live,
                deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
            ),
            favourites: favourites, problem: problem
        )
    }

    // MARK: - Screens

    func testWatchSites() {
        assertWatch(sitesView(sitesContent()), width: Self.small, height: 470, named: "40mm")
        assertWatch(sitesView(sitesContent()), width: Self.large, height: 470, named: "49mm")
        assertWatch(
            sitesView(sitesContent()), width: Self.small, height: 1560, size: .accessibilityExtraExtraExtraLarge, named: "40mm-largest-text"
        )
        assertWatch(
            sitesView(sitesContent(favourites: [], age: 24 * 3600, problem: .token)), width: Self.small, height: 520, named: "refused-yesterday"
        )
        let refused = WatchSitesContent(
            entry: TopSitesWidgetEntryData(
                profileID: UUID(), profileName: "Server", sites: [], fetchedAt: .distantPast, status: .needsData(.unreachable),
                deepLinkURL: DeepLinkRoute.overview(profileID: UUID()).url
            ),
            favourites: [], problem: .token
        )
        assertWatch(sitesView(refused), width: Self.small, height: 220, named: "refused-no-numbers")
        assertWatch(sitesView(nil, isConnected: false), width: Self.small, height: 220, named: "not-connected")
        assertWatch(
            sitesView(nil, isConnected: false), width: Self.small, height: 860, size: .accessibilityExtraExtraExtraLarge,
            named: "not-connected-largest-text"
        )
        let demo = WatchSitesContent(entry: WidgetDataLoader.demoTopSitesEntry(limit: .max, now: Self.now), favourites: [], problem: nil)
        assertWatch(sitesView(demo), width: Self.small, height: 380, named: "demo")
    }

    func testWatchSite() {
        assertWatch(WatchSiteView(content: demoContent, now: Self.now), width: Self.small, height: 270, named: "40mm-demo")
        assertWatch(WatchSiteView(content: siteContent(live: liveEntry()), now: Self.now), width: Self.large, height: 270, named: "49mm-live")
        assertWatch(
            WatchSiteView(content: siteContent(visits: 1_234_567, live: liveEntry(12_345)), now: Self.now), width: Self.small, height: 640,
            size: .accessibilityExtraExtraExtraLarge, named: "40mm-largest-text"
        )
        assertWatch(
            WatchSiteView(
                content: siteContent(age: 3600, status: .stale, live: liveEntry(age: 3600, status: .stale), problem: .connection), now: Self.now
            ),
            width: Self.small, height: 320, named: "no-connection"
        )
        assertWatch(
            WatchSiteView(content: siteContent(age: 24 * 3600, status: .stale, problem: .token), now: Self.now), width: Self.small, height: 290,
            named: "refused-yesterday"
        )
        assertWatch(
            WatchSiteView(content: siteContent(status: .needsData(.unreachable), problem: .token), now: Self.now), width: Self.small,
            height: 100, named: "refused-no-numbers"
        )
    }

    /// Runs in the German pass, see `SnapshotTests.testOverviewViewDemoModeGerman`.
    func testWatchScreensGerman() throws {
        try XCTSkipUnless(
            Locale.preferredLanguages.first?.hasPrefix("de") == true,
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let restore = try EmbeddedStrings.install(from: "Watch/QumaraWatch.app")
        defer { restore() }
        XCTAssertEqual(WatchProblem.connection.message, "Keine Antwort vom Server.")
        assertWatch(sitesView(sitesContent()), width: Self.small, height: 470, locale: "de_CH", named: "sites")
        assertWatch(
            sitesView(nil, isConnected: false), width: Self.small, height: 1240, size: .accessibilityExtraExtraExtraLarge, locale: "de_CH",
            named: "not-connected-largest-text"
        )
        assertWatch(
            WatchSiteView(content: siteContent(live: liveEntry()), now: Self.now), width: Self.small, height: 270, locale: "de_CH", named: "site"
        )
        assertWatch(
            WatchSiteView(content: siteContent(visits: 1_234_567, live: liveEntry(12_345)), now: Self.now), width: Self.small, height: 700,
            size: .accessibilityExtraExtraExtraLarge, locale: "de_CH", named: "site-largest-text"
        )
        assertWatch(
            WatchSiteView(
                content: siteContent(age: 24 * 3600, status: .stale, live: liveEntry(age: 3600, status: .stale), problem: .noSites), now: Self.now
            ),
            width: Self.small, height: 370, locale: "de_CH", named: "site-old"
        )
    }

    // MARK: - Complications

    /// `.accessoryCorner` doesn't exist on iOS: its number and its line, without the curve.
    private func assertComplications(
        _ entry: SiteWidgetEntryData, metric: SiteMetric = .visits, now: Date = WatchSnapshotTests.now, locale: String = "en_US", named name: String,
        testName: String = #function
    ) {
        let view = SiteKPIWidgetView(entry: entry, metric: metric, now: now)
        let time = entry.status.noDataReason == nil
            ? WidgetNumberTime(
                fetchedAt: entry.fetchedAt, now: now, locale: Locale(identifier: locale), timeZone: TimeZone(secondsFromGMT: 0)!
            ) : nil
        let all = VStack(spacing: 14) {
            SiteKPIWidgetView(entry: entry, metric: metric, now: now, familyOverride: .accessoryCircular)
                .frame(width: 42, height: 42)
            SiteKPIWidgetView(entry: entry, metric: metric, now: now, familyOverride: .accessoryRectangular)
                .frame(width: 150, height: 56)
            SiteKPIWidgetView(entry: entry, metric: metric, now: now, familyOverride: .accessoryInline)
            VStack(spacing: 2) {
                view.cornerNumber
                Text(view.cornerText(time: time)).font(.caption2)
            }
            .lineLimit(1)
        }
        .widgetTextLimits()
        .foregroundStyle(.white)
        assertWatch(all, width: Self.small, height: 230, locale: locale, named: name, testName: testName)
    }

    func testWatchComplications() {
        let live = siteContent().site
        assertComplications(live, named: "live")
        assertComplications(siteContent(name: "Dokumentation und Hilfe", visits: 1_234_567).site, named: "long")
        assertComplications(siteContent(age: 3600, status: .stale).site, named: "old")
        let midnight = live.timeline(now: Self.now, calendar: Self.utc).entries[1]
        assertComplications(midnight.data, now: midnight.date, named: "yesterday")
        assertComplications(demoContent.site, named: "demo")
        assertComplications(siteContent(status: .needsData(.unreachable)).site, named: "no-data")
    }

    func testWhatVoiceOverSaysOfAComplication() {
        let view = SiteKPIWidgetView(entry: siteContent().site, now: Self.now)
        func time(_ now: Date) -> WidgetNumberTime {
            WidgetNumberTime(fetchedAt: Self.now, now: now, locale: Locale(identifier: "de_CH"), timeZone: TimeZone(secondsFromGMT: 0)!)
        }
        let today = view.accessibilityText(time: time(Self.now))
        XCTAssertTrue(today.contains("Alpenblog"), today)
        XCTAssertTrue(today.hasSuffix("12:00"), today)
        let tomorrow = view.accessibilityText(time: time(Self.now.addingTimeInterval(86400)))
        XCTAssertFalse(tomorrow.contains("today"), tomorrow)
        XCTAssertTrue(tomorrow.contains("Dez"), tomorrow)
        XCTAssertFalse(view.accessibilityText(time: nil).contains("12:00"), "the iPhone's text is as before")
    }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// Runs in the German pass.
    func testWatchComplicationsGerman() throws {
        try XCTSkipUnless(
            Locale.preferredLanguages.first?.hasPrefix("de") == true,
            "German pass only: run with -testLanguage de -testRegion CH"
        )
        let restore = try EmbeddedStrings.install(from: "Watch/QumaraWatch.app/PlugIns/QumaraWatchWidget.appex")
        defer { restore() }
        let live = siteContent().site
        XCTAssertEqual(
            SiteKPIWidgetView(entry: live).accessibilityText(
                time: WidgetNumberTime(
                    fetchedAt: Self.now, now: Self.now.addingTimeInterval(86400), locale: Locale(identifier: "de_CH"),
                    timeZone: TimeZone(secondsFromGMT: 0)!
                )
            ).prefix(12), "Ältere Zahl."
        )
        assertComplications(live, locale: "de_CH", named: "live")
        let midnight = live.timeline(now: Self.now, calendar: Self.utc).entries[1]
        assertComplications(midnight.data, now: midnight.date, locale: "de_CH", named: "yesterday")
        assertComplications(siteContent(status: .needsData(.missingToken)).site, locale: "de_CH", named: "no-data")
    }
}
