import Foundation
import UjelangCore
import XCTest
@testable import Ujelang

/// The monthly target: where the card shows, what it asks the server, and what goes with a server.
@MainActor
final class TargetTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://stats.example.com")
    private static let other = MatomoSite(id: 4, name: "Shop", mainURL: "https://shop.example.com")
    nonisolated private static let now = ISO8601DateFormatter().date(from: "2027-01-19T12:00:00Z")!

    /// Eighteen days of 100 visits and 40 on the 19th, after twelve days of December.
    nonisolated private static let daysAnswer: String = {
        let december = (20...31).map { #""2026-12-\#($0)":{"nb_visits":900}"# }
        let january = (1...19).map { #""2027-01-\#(String(format: "%02d", $0))":{"nb_visits":\#($0 == 19 ? 40 : 100)}"# }
        return "{" + (december + january).joined(separator: ",") + "}"
    }()

    nonisolated private static func sent(_ request: URLRequest) -> String {
        (request.url?.absoluteString ?? "") + "&" + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }

    /// Answers the dashboard's own requests with a few visits, and the target's with `daysAnswer`.
    nonisolated private static func answer(to sent: String) -> Data {
        let json = if sent.contains("date=last31") {
            daysAnswer
        } else if sent.contains("VisitsSummary.get") {
            sent.contains("period=day") ? #"{"2027-01-19":{"nb_visits":5}}"# : #"{"nb_visits":5}"#
        } else {
            "[]"
        }
        return Data(json.utf8)
    }

    private func targetRequests(_ recorder: RequestRecorder) -> [String] {
        recorder.urls.filter { $0.contains("date=last31") }
    }

    private func makeHarness(_ recorder: RequestRecorder) -> NavigationHarness {
        NavigationHarness(transport: ConcurrentMockTransport { request in
            let sent = Self.sent(request)
            recorder.record(sent)
            return (Self.answer(to: sent), 200)
        })
    }

    private func dashboard(_ harness: NavigationHarness, server: ServerProfile, site: MatomoSite = site) -> SiteDashboardViewModel {
        SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: site), preset: .last7,
            nowProvider: { Self.now }
        )
    }

    // MARK: - Card

    func testTargetCardOnlyWithATarget() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(recorder)
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site, Self.other])
        let model = dashboard(harness, server: server)

        // Without a target there is no card, and nothing is asked for it.
        await model.loadAll()
        XCTAssertNotNil(model.snapshot)
        XCTAssertNil(model.target)
        XCTAssertNil(model.targetProgress)
        XCTAssertEqual(targetRequests(recorder), [])

        // With one, the month to date is asked once, for all visits of the site: no segment, whatever the range.
        XCTAssertTrue(model.setTarget(SiteTarget(siteID: Self.site.id, monthlyVisits: 3000)))
        XCTAssertEqual(model.target, SiteTarget(siteID: Self.site.id, monthlyVisits: 3000))
        XCTAssertNil(model.targetProgress)
        await model.loadTargetProgress()
        let progress = try XCTUnwrap(model.targetProgress)
        XCTAssertEqual(progress.visits, 1840)
        XCTAssertEqual(progress.target, 3000)
        XCTAssertEqual(progress.monthKey, "2027-01")
        XCTAssertEqual(progress.forecast, 3100)
        XCTAssertEqual(progress.isOnTrack, true)
        XCTAssertEqual(targetRequests(recorder).count, 1)
        let request = try XCTUnwrap(targetRequests(recorder).first)
        XCTAssertTrue(request.contains("VisitsSummary.get"))
        XCTAssertTrue(request.contains("period=day"))
        XCTAssertTrue(request.contains("idSite=3"))
        XCTAssertFalse(request.contains("segment=browser"))

        // Another range shows the same month, without asking again so soon; a pull to refresh asks.
        model.range = .preset(.year)
        await model.loadAll()
        XCTAssertEqual(model.targetProgress, progress)
        XCTAssertEqual(targetRequests(recorder).count, 1)
        await model.loadAll(forceRefresh: true)
        XCTAssertEqual(targetRequests(recorder).count, 2)

        // A new number is measured against the days that are there.
        XCTAssertTrue(model.setTarget(SiteTarget(siteID: Self.site.id, monthlyVisits: 1200, notifies: false)))
        XCTAssertEqual(model.targetProgress?.reachedDay, 12)
        XCTAssertEqual(model.targetProgress?.isReached, true)
        XCTAssertEqual(targetRequests(recorder).count, 2)

        // It is the site's: another site of the server has none, and a new screen of this one has it again.
        XCTAssertNil(dashboard(harness, server: server, site: Self.other).target)
        model.selectSite(Self.other)
        XCTAssertNil(model.target)
        XCTAssertNil(model.targetProgress)
        let again = dashboard(harness, server: server)
        XCTAssertEqual(again.target, SiteTarget(siteID: Self.site.id, monthlyVisits: 1200, notifies: false))
        XCTAssertEqual(harness.appState.targetStore.load(profileID: server.id), [SiteTarget(siteID: 3, monthlyVisits: 1200, notifies: false)])

        // Removed, the card goes and nothing more is asked.
        XCTAssertTrue(again.removeTarget())
        XCTAssertNil(again.target)
        XCTAssertNil(again.targetProgress)
        XCTAssertEqual(harness.appState.targetStore.load(profileID: server.id), [])
        recorder.reset()
        await again.loadAll(forceRefresh: true)
        XCTAssertEqual(targetRequests(recorder), [])
    }

    func testTargetKeepsItsReachedMonthUntilTheNumberChanges() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        try harness.appState.targetStore.save(
            [SiteTarget(siteID: 3, monthlyVisits: 500, reachedMonth: "2027-01")], profileID: server.id
        )
        let model = dashboard(harness, server: server)
        XCTAssertEqual(model.target?.reachedMonth, "2027-01")

        // Only the switch changes: the month it was announced for stays.
        XCTAssertTrue(model.setTarget(SiteTarget(siteID: 3, monthlyVisits: 500, notifies: false)))
        XCTAssertEqual(model.target, SiteTarget(siteID: 3, monthlyVisits: 500, notifies: false, reachedMonth: "2027-01"))
        // A new number can be reached anew.
        XCTAssertTrue(model.setTarget(SiteTarget(siteID: 3, monthlyVisits: 900, notifies: false)))
        XCTAssertEqual(model.target, SiteTarget(siteID: 3, monthlyVisits: 900, notifies: false))
        // A target of another site is not this screen's.
        XCTAssertFalse(model.setTarget(SiteTarget(siteID: 4, monthlyVisits: 10)))
        XCTAssertEqual(harness.appState.targetStore.load(profileID: server.id).map(\.siteID), [3])
    }

    func testTargetIsNotAskedForWhileTheTokenIsRefused() async throws {
        let recorder = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            recorder.record(Self.sent(request))
            return (Data(#"{"result":"error","message":"Unable to authenticate with the provided token. It is either invalid, expired or is required to be sent as a POST parameter."}"#.utf8), 401)
        })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        try harness.appState.targetStore.save([SiteTarget(siteID: 3, monthlyVisits: 500)], profileID: server.id)
        let model = dashboard(harness, server: server)

        await model.loadAll()
        XCTAssertTrue(model.isAccessRefused)
        // The card stays, with the target alone.
        XCTAssertEqual(model.target?.monthlyVisits, 500)
        XCTAssertNil(model.targetProgress)
        XCTAssertEqual(targetRequests(recorder), [])
        await model.loadTargetProgress(forceRefresh: true)
        XCTAssertEqual(targetRequests(recorder), [])
    }

    func testDemoModeHasATargetOnTheFirstSite() async throws {
        let recorder = RequestRecorder()
        let harness = makeHarness(recorder)
        defer { harness.cleanup() }
        harness.appState.enterDemoMode()
        func demo(_ index: Int) -> SiteDashboardViewModel {
            SiteDashboardViewModel(
                appState: harness.appState,
                destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: DemoDataProvider.sites[index]),
                nowProvider: { Self.now }
            )
        }
        let first = demo(0)
        await first.loadAll()
        XCTAssertEqual(first.target, DemoDataProvider.target(siteID: DemoDataProvider.sites[0].id))
        let progress = try XCTUnwrap(first.targetProgress)
        XCTAssertEqual(progress.monthKey, "2027-01")
        XCTAssertGreaterThan(progress.visits, 0)

        let second = demo(1)
        await second.loadAll()
        XCTAssertNil(second.target)
        XCTAssertNil(second.targetProgress)

        // Changes hold while the screen is open, and nothing is written or asked.
        XCTAssertTrue(second.setTarget(SiteTarget(siteID: DemoDataProvider.sites[1].id, monthlyVisits: 100)))
        await second.loadTargetProgress()
        XCTAssertEqual(second.targetProgress?.target, 100)
        XCTAssertTrue(first.removeTarget())
        XCTAssertNil(first.target)
        XCTAssertNil(first.targetProgress)
        XCTAssertEqual(harness.appState.targetStore.load(profileID: DemoDataProvider.demoProfileID), [])
        XCTAssertEqual(recorder.urls, [])
    }

    // MARK: - Server

    func testDeletingServerRemovesTargets() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let kept = try harness.saveServer(sites: [Self.site])
        let store = harness.appState.targetStore
        try store.save([SiteTarget(siteID: 3, monthlyVisits: 500)], profileID: server.id)
        try store.save([SiteTarget(siteID: 3, monthlyVisits: 700)], profileID: kept.id)
        let file = harness.folder.appendingPathComponent("targets-\(server.id.uuidString).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        try harness.appState.deleteProfile(server.id)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(store.load(profileID: server.id), [])
        XCTAssertEqual(store.load(profileID: kept.id), [SiteTarget(siteID: 3, monthlyVisits: 700)])
    }

    // MARK: - Sheet

    // MARK: - Notification

    func testTurningATargetsNotificationOnAsksForPermissionAndQueuesTheCheck() async {
        let authorizer = CountingAuthorizer()
        var events: [String] = []
        let notifications = TargetNotifications(
            authorizer: authorizer, onChanged: { events.append("check") }, onTurnedOn: { events.append("on") },
            reloadWidget: { events.append("widget") }
        )
        func change(from old: SiteTarget?, to new: SiteTarget?, isDemo: Bool = false) async -> [String] {
            events = []
            await notifications.targetChanged(from: old, to: new, isDemo: isDemo)
            return events
        }
        let loud = SiteTarget(siteID: 3, monthlyVisits: 500)
        let quiet = SiteTarget(siteID: 3, monthlyVisits: 500, notifies: false)

        // A new target has its notification on: the system asks, and the check is queued.
        var happened = await change(from: nil, to: loud)
        XCTAssertEqual(happened, ["widget", "check", "on"])
        XCTAssertEqual(authorizer.requests, 1)

        // Another number: the widget shows it, nobody is asked again.
        happened = await change(from: loud, to: SiteTarget(siteID: 3, monthlyVisits: 900))
        XCTAssertEqual(happened, ["widget", "check"])
        XCTAssertEqual(authorizer.requests, 1)

        // Turned off, the check may be cancelled; turned on again, the system is asked again.
        happened = await change(from: loud, to: quiet)
        XCTAssertEqual(happened, ["widget", "check"])
        XCTAssertEqual(authorizer.requests, 1)
        happened = await change(from: quiet, to: loud)
        XCTAssertEqual(happened, ["widget", "check", "on"])
        XCTAssertEqual(authorizer.requests, 2)

        // A new target without the notification, and a removed one.
        happened = await change(from: nil, to: quiet)
        XCTAssertEqual(happened, ["widget", "check"])
        happened = await change(from: loud, to: nil)
        XCTAssertEqual(happened, ["widget", "check"])

        // Saved as it was, and Demo Mode, whose targets are not stored: nothing follows.
        happened = await change(from: loud, to: loud)
        XCTAssertEqual(happened, [])
        happened = await change(from: nil, to: loud, isDemo: true)
        XCTAssertEqual(happened, [])
        XCTAssertEqual(authorizer.requests, 2)
    }

    /// The switch does what it says: with it on, the alert check has something to do for this server.
    func testATargetWithItsNotificationOnKeepsTheAlertCheckScheduled() throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let refresher = BackgroundRefresher(
            profileRegistry: harness.appState.profileRegistry, snapshotCache: harness.appState.snapshotCache,
            tokenStore: harness.appState.tokenStore, alertStore: harness.appState.alertStore
        )
        let model = dashboard(harness, server: server)
        XCTAssertFalse(refresher.shouldSchedule())

        XCTAssertTrue(model.setTarget(SiteTarget(siteID: 3, monthlyVisits: 500, notifies: false)))
        XCTAssertFalse(refresher.shouldSchedule())
        XCTAssertTrue(model.setTarget(SiteTarget(siteID: 3, monthlyVisits: 500)))
        XCTAssertTrue(refresher.shouldSchedule())
        XCTAssertTrue(model.removeTarget())
        XCTAssertFalse(refresher.shouldSchedule())
    }

    func testTargetSheetRejectsZero() {
        let english = Locale(identifier: "en_US")
        let swiss = Locale(identifier: "de_CH")
        let german = Locale(identifier: "de_DE")
        for text in ["0", "", " ", "00", "-5", "abc", "12 visits", "1.5", "1,5e3", "1000000001", "99999999999999999999999"] {
            XCTAssertNil(TargetSheet.visits(from: text, locale: english), text)
        }
        XCTAssertEqual(TargetSheet.visits(from: "1", locale: english), 1)
        XCTAssertEqual(TargetSheet.visits(from: " 10000 ", locale: english), 10_000)
        XCTAssertEqual(TargetSheet.visits(from: "10,000", locale: english), 10_000)
        XCTAssertEqual(TargetSheet.visits(from: "1000000000", locale: english), 1_000_000_000)
        XCTAssertEqual(TargetSheet.visits(from: "10’000", locale: swiss), 10_000)
        XCTAssertEqual(TargetSheet.visits(from: "10'000", locale: swiss), 10_000)
        XCTAssertEqual(TargetSheet.visits(from: "10.000", locale: german), 10_000)
        XCTAssertEqual(TargetSheet.visits(from: "10 000", locale: german), 10_000)
        XCTAssertNil(TargetSheet.visits(from: "10,000", locale: german))

        // The field starts with the target that is there, as the number alone.
        XCTAssertEqual(TargetSheet.text(for: SiteTarget(siteID: 1, monthlyVisits: 12_500)), "12500")
        XCTAssertEqual(TargetSheet.text(for: nil), "")
    }

    // MARK: - Card texts

    func testTargetCardSaysWhereTheMonthIsHeading() {
        let english = Locale(identifier: "en_US")
        func status(_ progress: TargetProgress) -> TargetCard.Status? { TargetCard.status(of: progress) }
        XCTAssertEqual(status(TargetProgress(target: 10_000, visits: 6420, monthKey: "2027-01", forecast: 11_342)), .onTrack(11_300))
        XCTAssertEqual(status(TargetProgress(target: 10_000, visits: 6420, monthKey: "2027-01", forecast: 8_951)), .behind(8_950))
        XCTAssertEqual(
            status(TargetProgress(target: 10_000, visits: 10_420, monthKey: "2027-01", forecast: 17_000, reachedDay: 19)), .reached(19)
        )
        XCTAssertNil(status(TargetProgress(target: 10_000, visits: 12, monthKey: "2027-01", forecast: nil)))
        XCTAssertEqual(TargetCard.ordinal(19, locale: english), "19th")
        XCTAssertEqual(TargetCard.ordinal(1, locale: english), "1st")
        XCTAssertEqual(TargetCard.ordinal(19, locale: Locale(identifier: "de_CH")), "19.")
        // The ring is full at the target and never more.
        XCTAssertEqual(TargetCard.ringFraction(of: TargetProgress(target: 100, visits: 250, monthKey: "2027-01", forecast: nil)), 1)
        XCTAssertEqual(TargetCard.ringFraction(of: TargetProgress(target: 100, visits: 25, monthKey: "2027-01", forecast: nil)), 0.25)
        XCTAssertEqual(TargetCard.ringFraction(of: nil), 0)
    }
}
