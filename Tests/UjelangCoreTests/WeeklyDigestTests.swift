import Foundation
import Testing
@testable import UjelangCore

/// N1.4: the weekly summary notification.
@Suite("Weekly Digest")
struct WeeklyDigestTests {
    private static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private let zurich = calendar("Europe/Zurich")
    private let enabled = DigestSettings(isEnabled: true)

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func item(_ id: Int, _ label: String, _ visits: Int, _ previous: Int) -> SiteOverviewItem {
        SiteOverviewItem(id: id, label: label, mainURL: "https://secret-host.example.com", visits: visits, previousVisits: previous, pageviews: 0, actions: 0)
    }

    private func decoded(_ json: String) throws -> [SiteOverviewItem] {
        try JSONDecoder().decode([SiteOverviewItem].self, from: Data(json.utf8))
    }

    // MARK: - When

    /// 21 December 2026 is a Monday.
    @Test func digestDueOnlyInsideItsWindow() throws {
        for (time, due) in [
            ("2026-12-20T09:00:00+01:00", false), // Sunday
            ("2026-12-21T07:59:00+01:00", false),
            ("2026-12-21T08:00:00+01:00", true),
            ("2026-12-24T07:59:00+01:00", true),
            ("2026-12-24T09:00:00+01:00", false), // Thursday
        ] {
            #expect(WeeklyDigest.isDue(settings: enabled, now: try date(time), calendar: zurich) == due, "\(time)")
        }
        #expect(!WeeklyDigest.isDue(settings: DigestSettings(), now: try date("2026-12-21T08:00:00+01:00"), calendar: zurich))
    }

    @Test func digestSentOncePerWeek() throws {
        var settings = enabled
        settings.lastSentWeek = "2026-W52"
        #expect(!WeeklyDigest.isDue(settings: settings, now: try date("2026-12-21T10:00:00+01:00"), calendar: zurich))
        #expect(WeeklyDigest.isDue(settings: settings, now: try date("2026-12-28T10:00:00+01:00"), calendar: zurich))
    }

    @Test func digestWeekKeyUsesIsoWeekAcrossNewYear() throws {
        for (day, key) in [
            ("2026-12-21", "2026-W52"), ("2026-12-28", "2026-W53"), ("2027-01-03", "2026-W53"), ("2027-01-04", "2027-W01"),
            ("2024-12-30", "2025-W01"),
        ] {
            #expect(WeeklyDigest.weekKey(try date("\(day)T12:00:00+01:00"), calendar: zurich) == key)
        }
        // The device's calendar may start its week on Sunday; the zone still counts.
        var sundayFirst = zurich
        sundayFirst.firstWeekday = 1
        #expect(WeeklyDigest.weekKey(try date("2026-12-20T12:00:00+01:00"), calendar: sundayFirst) == "2026-W51")
        #expect(WeeklyDigest.weekKey(try date("2026-12-20T23:30:00Z"), calendar: zurich) == "2026-W52")
    }

    /// From Monday on, last week is another one than the one the Saturday digest was about.
    @Test func saturdayDigestEndsWithTheWeek() throws {
        var settings = enabled
        settings.weekday = 7
        for (time, due) in [
            ("2026-12-25T12:00:00+01:00", false), ("2026-12-26T08:00:00+01:00", true),
            ("2026-12-27T23:30:00+01:00", true), ("2026-12-28T09:00:00+01:00", false), ("2026-12-29T07:00:00+01:00", false),
        ] {
            #expect(WeeklyDigest.isDue(settings: settings, now: try date(time), calendar: zurich) == due, "\(time)")
        }
        settings.weekday = 1 // Sunday ends the ISO week.
        #expect(WeeklyDigest.isDue(settings: settings, now: try date("2026-12-27T08:00:00+01:00"), calendar: zurich))
        #expect(!WeeklyDigest.isDue(settings: settings, now: try date("2026-12-21T09:00:00+01:00"), calendar: zurich))
    }

    /// The week is the device's, in the window as in the request, wherever UTC is.
    @Test func digestAndItsWeekFollowTheDeviceZone() throws {
        let auckland = Self.calendar("Pacific/Auckland")
        let mondayMorning = try date("2026-12-21T08:00:00+13:00") // still Sunday in UTC
        #expect(WeeklyDigest.isDue(settings: enabled, now: mondayMorning, calendar: auckland))
        #expect(WeeklyDigest.lastWeekMonday(now: mondayMorning, calendar: auckland).matomoString == "2026-12-14")

        var sunday = enabled
        sunday.weekday = 1
        sunday.hour = 18
        let losAngeles = Self.calendar("America/Los_Angeles")
        let sundayEvening = try date("2026-12-27T20:00:00-08:00") // already Monday in UTC
        #expect(WeeklyDigest.isDue(settings: sunday, now: sundayEvening, calendar: losAngeles))
        #expect(WeeklyDigest.lastWeekMonday(now: sundayEvening, calendar: losAngeles).matomoString == "2026-12-14")
    }

    @Test func lastWeekMondayAcrossNewYear() throws {
        for (time, monday) in [
            ("2026-12-28T08:00:00+01:00", "2026-12-21"), ("2027-01-01T12:00:00+01:00", "2026-12-21"),
            ("2027-01-03T23:59:00+01:00", "2026-12-21"), ("2027-01-04T00:00:00+01:00", "2026-12-28"),
            ("2027-01-11T08:00:00+01:00", "2027-01-04"),
        ] {
            #expect(WeeklyDigest.lastWeekMonday(now: try date(time), calendar: zurich).matomoString == monday, "\(time)")
        }
    }

    @Test func enablingLateStartsNextWeek() throws {
        var late = DigestSettings()
        late.enable(now: try date("2026-12-22T10:00:00+01:00"), calendar: zurich)
        #expect(late.isEnabled)
        #expect(!WeeklyDigest.isDue(settings: late, now: try date("2026-12-22T10:01:00+01:00"), calendar: zurich))
        #expect(WeeklyDigest.isDue(settings: late, now: try date("2026-12-28T08:00:00+01:00"), calendar: zurich))

        var early = DigestSettings()
        early.enable(now: try date("2026-12-21T07:00:00+01:00"), calendar: zurich)
        #expect(WeeklyDigest.isDue(settings: early, now: try date("2026-12-21T08:00:00+01:00"), calendar: zurich))
    }

    @Test func changingTheDayNeverSendsASecondOneNorAtOnce() throws {
        let id = UUID()
        let tuesday = try date("2026-12-22T10:00:00+01:00")
        let friday = try date("2026-12-25T09:00:00+01:00")

        // Sent on Monday, then moved to Friday: nothing more this week.
        var sent = enabled
        sent.markSent(week: "2026-W52", profileID: id)
        sent.reschedule(weekday: 6, hour: 8, now: tuesday, calendar: zurich)
        #expect(!WeeklyDigest.isDue(settings: sent.settings(for: id), now: friday, calendar: zurich))
        // Off and on again changes nothing about that.
        sent.isEnabled = false
        sent.enable(now: tuesday, calendar: zurich)
        #expect(!WeeklyDigest.isDue(settings: sent.settings(for: id), now: friday, calendar: zurich))
        #expect(WeeklyDigest.isDue(settings: sent.settings(for: id), now: try date("2027-01-01T09:00:00+01:00"), calendar: zurich))

        // Enabled on Tuesday, when Monday was over, then set to Friday: this Friday counts.
        var chosen = DigestSettings()
        chosen.enable(now: tuesday, calendar: zurich)
        chosen.reschedule(weekday: 6, hour: 8, now: tuesday, calendar: zurich)
        #expect(WeeklyDigest.isDue(settings: chosen.settings(for: id), now: friday, calendar: zurich))
        // And back to Monday: not at once.
        chosen.reschedule(weekday: 2, hour: 8, now: tuesday, calendar: zurich)
        #expect(!WeeklyDigest.isDue(settings: chosen.settings(for: id), now: tuesday, calendar: zurich))

        // Monday's digest is only late: another hour doesn't cancel it.
        var pending = enabled
        pending.reschedule(weekday: 2, hour: 9, now: tuesday, calendar: zurich)
        #expect(WeeklyDigest.isDue(settings: pending.settings(for: id), now: tuesday, calendar: zurich))
    }

    /// A new time whose window is open now, but wasn't under the old one, must not send at once.
    @Test func movingToATimeAlreadyOverWaitsUntilNextWeek() throws {
        let friday = try date("2026-12-25T10:00:00+01:00")
        var missed = enabled // Monday 08:00, whose window ended on Thursday.
        #expect(!WeeklyDigest.isDue(settings: missed, now: friday, calendar: zurich))
        missed.reschedule(weekday: 5, hour: 8, now: friday, calendar: zurich)
        #expect(!WeeklyDigest.isDue(settings: missed, now: friday, calendar: zurich), "Thursday 08:00 is over, too")
        #expect(WeeklyDigest.isDue(settings: missed, now: try date("2026-12-31T08:00:00+01:00"), calendar: zurich))
    }

    /// After the clock was wrong or the device flew west, a later week may already be done.
    @Test func aLaterSentWeekIsNeverUndone() throws {
        let id = UUID()
        let monday = try date("2026-12-21T10:00:00+01:00")
        var settings = enabled
        settings.lastSentWeek = "2026-W53"
        #expect(!WeeklyDigest.isDue(settings: settings, now: monday, calendar: zurich))
        settings.enable(now: monday, calendar: zurich)
        #expect(settings.lastSentWeek == "2026-W53")
        settings.reschedule(weekday: 6, hour: 8, now: monday, calendar: zurich)
        settings.reschedule(weekday: 2, hour: 9, now: monday, calendar: zurich)
        #expect(settings.lastSentWeek == "2026-W53")

        var perServer = enabled
        perServer.markSent(week: "2027-W01", profileID: id)
        perServer.markSent(week: "2026-W52", profileID: id)
        #expect(perServer.settings(for: id).lastSentWeek == "2027-W01")
    }

    /// Clocks go forward on Sunday 29 March 2026 and back on Sunday 25 October 2026.
    @Test func digestInADaylightSavingWeek() throws {
        var sunday = enabled
        sunday.weekday = 1
        sunday.hour = 2 // Does not exist in March, comes twice in October.
        for (time, due) in [
            ("2026-03-29T01:30:00+01:00", false), ("2026-03-29T03:30:00+02:00", true), ("2026-03-29T23:59:00+02:00", true),
            ("2026-03-30T00:30:00+02:00", false),
            ("2026-10-25T01:30:00+02:00", false), ("2026-10-25T03:00:00+01:00", true), ("2026-10-26T00:30:00+01:00", false),
        ] {
            #expect(WeeklyDigest.isDue(settings: sunday, now: try date(time), calendar: zurich) == due, "\(time)")
        }
        #expect(WeeklyDigest.lastWeekMonday(now: try date("2026-03-29T03:30:00+02:00"), calendar: zurich).matomoString == "2026-03-16")
        #expect(WeeklyDigest.lastWeekMonday(now: try date("2026-03-30T08:00:00+02:00"), calendar: zurich).matomoString == "2026-03-23")
        #expect(WeeklyDigest.lastWeekMonday(now: try date("2026-10-26T08:00:00+01:00"), calendar: zurich).matomoString == "2026-10-19")
        #expect(WeeklyDigest.weekKey(try date("2026-10-25T23:30:00+01:00"), calendar: zurich) == "2026-W43")
        #expect(WeeklyDigest.isDue(settings: enabled, now: try date("2026-03-30T08:00:00+02:00"), calendar: zurich))
    }

    @Test func digestOnADeviceWithAnotherCalendar() throws {
        for identifier in [Calendar.Identifier.buddhist, .japanese, .hebrew, .islamicUmmAlQura] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = zurich.timeZone
            let monday = try date("2026-12-28T08:00:00+01:00")
            #expect(WeeklyDigest.weekKey(monday, calendar: calendar) == "2026-W53", "\(identifier)")
            #expect(WeeklyDigest.lastWeekMonday(now: monday, calendar: calendar).matomoString == "2026-12-21", "\(identifier)")
            #expect(WeeklyDigest.isDue(settings: enabled, now: monday, calendar: calendar), "\(identifier)")
            #expect(!WeeklyDigest.isDue(settings: enabled, now: try date("2026-12-31T09:00:00+01:00"), calendar: calendar), "\(identifier)")
        }
    }

    // MARK: - Text

    private let en = Locale(identifier: "en_US")

    private var german: Bundle {
        get throws {
            let path = try #require(CoreResources.bundle.path(forResource: "de", ofType: "lproj"))
            return try #require(Bundle(path: path))
        }
    }

    @Test func digestTextNamesTopSiteRiseAndFall() throws {
        let profile = makeProfile()
        let sites = [
            item(1, "Shop", 9_000, 8_900), item(2, "Blog", 2_300, 1_150), item(3, "Docs", 1_000, 1_336),
            item(4, "Tiny", 40, 1), item(5, "Gone", 0, 39),
        ]
        let digest = try #require(WeeklyDigest.notification(sites: sites, profile: profile, locale: en))
        #expect(digest.title == "Last week: 12,340 visits (+8%)")
        #expect(digest.body == "Most visits: Shop (9,000). Biggest rise: Blog (+1,150, +100%). Biggest fall: Docs (-336, -25%).")
        #expect(digest.deepLinkURL == DeepLinkRoute.overview(profileID: profile.id).url)
        #expect(!(digest.title + digest.body).contains("secret-host"))

        let other = try #require(WeeklyDigest.notification(sites: sites, profile: makeProfile(), locale: en))
        #expect(other.identifier != digest.identifier, "Servers don't replace each other")
    }

    @Test func digestTextInGerman() throws {
        let sites = [item(1, "Shop", 9_000, 8_900), item(2, "Blog", 2_300, 1_150), item(3, "Docs", 1_000, 1_336), item(4, "Tiny", 40, 40)]
        let locale = Locale(identifier: "de_DE")
        let text = try #require(WeeklyDigest.text(sites: sites, locale: locale, bundle: try german))
        #expect(text.title == "Letzte Woche: 12.340 Besuche (+8\u{A0}%)")
        #expect(text.body == "Meiste Besuche: Shop (9.000). Größter Anstieg: Blog (+1.150, +100\u{A0}%). Größter Rückgang: Docs (-336, -25\u{A0}%).")
        let one = try #require(WeeklyDigest.text(sites: [item(1, "Shop", 1, 2)], locale: locale, bundle: try german))
        #expect(one.title == "Letzte Woche: 1 Besuch (-50\u{A0}%)")
        #expect(one.body == "Shop: 2 Besuche in der Woche davor.")
        let unknown = try #require(WeeklyDigest.text(sites: try decoded(#"[{"idsite":1,"label":"Shop"}]"#), locale: locale, bundle: try german))
        #expect(unknown.title == "Wochenbericht")
    }

    @Test func theBodyStartsWithTheServersNameWhenThereAreSeveral() throws {
        let sites = [item(1, "Shop", 100, 90), item(2, "Blog", 60, 60)]
        let profile = makeProfile(name: "Agency", baseURL: URL(string: "https://secret-host.example.com")!)
        let named = try #require(WeeklyDigest.notification(sites: sites, profile: profile, locale: en, namesServer: true))
        #expect(named.title == "Last week: 160 visits (+7%)")
        #expect(named.body == "Agency: Most visits: Shop (100). Biggest rise: Shop (+10, +11%).")
        #expect(!named.body.contains("secret-host"))
        let alone = try #require(WeeklyDigest.notification(sites: sites, profile: profile, locale: en))
        #expect(alone.body == "Most visits: Shop (100). Biggest rise: Shop (+10, +11%).")

        let locale = Locale(identifier: "de_DE")
        let inGerman = try #require(WeeklyDigest.text(sites: sites, locale: locale, serverName: "Agency", bundle: try german))
        #expect(inGerman.body == "Agency: Meiste Besuche: Shop (100). Größter Anstieg: Shop (+10, +11\u{A0}%).")
        #expect(try #require(WeeklyDigest.text(sites: sites, locale: locale, bundle: try german)).body.hasPrefix("Meiste Besuche"))
        // Nothing to tell about the sites: still which server it is.
        let quiet = try #require(WeeklyDigest.text(sites: [item(1, "A", 0, 0), item(2, "B", 0, 0)], locale: en, serverName: "Agency"))
        #expect(quiet.body == "Agency")
    }

    @Test func digestSkipsEmptyServer() {
        #expect(WeeklyDigest.notification(sites: [], profile: makeProfile(), locale: en) == nil)
    }

    @Test func partsWithoutACandidateAreLeftOut() throws {
        func text(_ sites: [SiteOverviewItem]) throws -> (title: String, body: String) {
            try #require(WeeklyDigest.text(sites: sites, locale: en))
        }
        // One site: the title already has its visits.
        let one = try text([item(1, "Shop", 1_080, 1_000)])
        #expect(one.title == "Last week: 1,080 visits (+8%)")
        #expect(one.body == "Shop: 1,000 visits the week before.")
        // Both rise: no fall. A site without a week before has no percentage.
        let rising = try text([item(1, "Shop", 100, 90), item(2, "New", 60, 0)])
        #expect(rising.body == "Most visits: Shop (100). Biggest rise: New (+60).")
        // Nothing before: no percentage in the title.
        #expect(try text([item(1, "A", 60, 0), item(2, "B", 1, 0)]).title == "Last week: 61 visits")
        #expect(try text([item(1, "A", 1_000, 999), item(2, "B", 0, 0)]).title == "Last week: 1,000 visits (0%)")
        #expect(try text([item(1, "A", 1, 0)]).title == "Last week: 1 visit")
        // A quiet week has no site with the most visits.
        let silent = try text([item(1, "A", 0, 80), item(2, "B", 0, 10)])
        #expect(silent.title == "Last week: 0 visits (-100%)")
        #expect(silent.body == "Biggest fall: A (-80, -100%).")
    }

    @Test func unknownNumbersAreNeverShownAsZero() throws {
        // No previous value for one site: no percentage, and that site neither rises nor falls.
        let noPrevious = try decoded(#"[{"idsite":1,"label":"A","nb_visits":100,"previous_nb_visits":80},{"idsite":2,"label":"B","nb_visits":900}]"#)
        let first = try #require(WeeklyDigest.text(sites: noPrevious, locale: en))
        #expect(first.title == "Last week: 1,000 visits")
        #expect(first.body == "Most visits: B (900). Biggest rise: A (+20, +25%).")
        // No visit count for one site: no total.
        let noCount = try decoded(#"[{"idsite":1,"label":"A","nb_visits":100,"previous_nb_visits":80},{"idsite":2,"label":"B","previous_nb_visits":900}]"#)
        let second = try #require(WeeklyDigest.text(sites: noCount, locale: en))
        #expect(second.title == "Weekly summary")
        #expect(second.body == "Most visits: A (100). Biggest rise: A (+20, +25%).")
        let alone = try #require(WeeklyDigest.text(sites: try decoded(#"[{"idsite":1,"label":"A","nb_visits":5}]"#), locale: en))
        #expect(alone.body == "A")
    }

    // MARK: - Requests

    @Test func sitesOverviewSendsLastWeek() async throws {
        let transport = MockHTTPTransport { _ in
            (Data(#"[{"idsite":"1","label":"Shop","nb_visits":"12","previous_nb_visits":"10"}]"#.utf8), 200)
        }
        let sites = try await MatomoAPIClient(transport: transport)
            .sitesOverview(profile: makeProfile(), token: "tok", period: "week", date: WeeklyDigest.lastWeekMonday(now: monday, calendar: zurich).matomoString)
        #expect(sites.map(\.visits) == [12])
        #expect(sites.map(\.previousVisits) == [10])
        let requests = await transport.recordedRequests()
        let query = queryDictionary(from: try #require(requests.first).url)
        #expect(requests.count == 1)
        #expect(query["method"] == "MultiSites.getAll")
        #expect(query["period"] == "week")
        #expect(query["date"] == "2026-12-14")
        #expect(query["enhanced"] == "1")
        #expect(query["filter_limit"] == "-1")
        #expect(query["filter_sort_column"] == "nb_visits")
        #expect(query["filter_sort_order"] == "desc")
    }

    // MARK: - Storage

    @Test func aMissingOrUnreadableFileMeansOff() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        #expect(store.loadDigest() == DigestSettings())
        #expect(!store.loadDigest().isEnabled)
        #expect(store.loadDigest().weekday == 2)
        #expect(store.loadDigest().hour == 8)

        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        let file = container.url.appendingPathComponent("digest.json")
        try Data("{broken".utf8).write(to: file)
        #expect(store.loadDigest() == DigestSettings())
        try store.updateDigest { $0.isEnabled = true }
        #expect(store.loadDigest() == enabled)

        // Missing, unknown and impossible values fall back one by one.
        try Data(#"{"isEnabled":true,"weekday":12,"hour":"x","lastSentWeek":"2026-W52","new":1}"#.utf8).write(to: file)
        #expect(store.loadDigest() == DigestSettings(isEnabled: true, lastSentWeek: "2026-W52"))
    }

    @Test func aFileThatCannotBeReadIsNotOverwritten() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        // A directory in its place: exists, but reading it fails.
        try FileManager.default.createDirectory(at: container.url.appendingPathComponent("digest.json"), withIntermediateDirectories: true)
        let store = AlertStore(containerURL: container.url)
        #expect(!store.loadDigest().isEnabled)
        #expect(throws: (any Error).self) { try store.updateDigest { $0.isEnabled = true } }
    }

    @Test func removingAServerRemovesItsWeek() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        let gone = UUID(), kept = UUID()
        try store.updateDigest {
            $0.isEnabled = true
            $0.markSent(week: "2026-W52", profileID: gone)
            $0.markSent(week: "2026-W52", profileID: kept)
        }
        try store.removeAll(for: gone)
        let text = try String(contentsOf: container.url.appendingPathComponent("digest.json"), encoding: .utf8)
        #expect(!text.contains(gone.uuidString))
        #expect(store.loadDigest().settings(for: kept).lastSentWeek == "2026-W52")
        #expect(store.loadDigest().isEnabled)
    }

    @Test func updateDigestLosesNoChange() async throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let url = container.url
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 40 {
                group.addTask { try? AlertStore(containerURL: url).updateDigest { $0.markSent(week: "2026-W52", profileID: UUID()) } }
            }
        }
        #expect(AlertStore(containerURL: url).loadDigest().sentWeeks?.count == 40)
    }

    // MARK: - Background pass

    /// Answers by host and query; can hang or fail, and change between runs.
    private actor Server: HTTPTransport {
        typealias Query = [String: String]
        enum Behavior { case answer, fail, hang }
        private var behavior: @Sendable (String, Query) -> Behavior
        private var before: (@Sendable (Query) -> Void)?
        private(set) var log: [(host: String, query: Query)] = []

        init(_ behavior: @escaping @Sendable (String, Query) -> Behavior = { _, _ in .answer }) { self.behavior = behavior }

        func set(_ behavior: @escaping @Sendable (String, Query) -> Behavior) { self.behavior = behavior; log = [] }
        func onRequest(_ action: @escaping @Sendable (Query) -> Void) { before = action }

        var digestHosts: [String] { log.filter { $0.query["period"] == "week" }.map(\.host) }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let query = queryDictionary(from: request.url)
            let host = request.url?.host ?? ""
            log.append((host, query))
            before?(query)
            switch behavior(host, query) {
            case .answer: break
            case .fail: throw URLError(.timedOut)
            case .hang: try await Task.sleep(for: .seconds(60))
            }
            let body = switch query["method"] {
            case "MultiSites.getAll":
                #"[{"idsite":3,"label":"Shop","nb_visits":1080,"previous_nb_visits":1000}]"#
            case "Goals.get": #"{"nb_conversions":2}"#
            default: "[]"
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private struct Fixture {
        let container: TempContainer
        let registry: ProfileRegistry
        let tokens: InMemoryTokenStore
        let store: AlertStore
        let profiles: [ServerProfile]
        var refresher: BackgroundRefresher
    }

    /// The first profile is the active one.
    private func fixture(_ server: Server, hosts: [String] = ["a.example.com"], digest: Bool = true) throws -> Fixture {
        let container = makeTempContainer()
        let registry = ProfileRegistry(containerURL: container.url)
        let cache = SnapshotCache(containerURL: container.url)
        let tokens = InMemoryTokenStore()
        let store = AlertStore(containerURL: container.url)
        let profiles = hosts.map { makeProfile(name: $0, baseURL: URL(string: "https://\($0)")!) }
        for profile in profiles {
            try tokens.save(token: "digest-tok", for: profile.id)
            _ = try registry.upsert(profile, activate: profile.id == profiles[0].id)
            try cache.saveSites([MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com", timezone: "UTC")], for: profile.id)
        }
        if digest { try store.updateDigest { $0.isEnabled = true } }
        let refresher = BackgroundRefresher(
            profileRegistry: registry, snapshotCache: cache, tokenStore: tokens, alertStore: store,
            apiClient: MatomoAPIClient(transport: server), calendar: zurich
        )
        return Fixture(container: container, registry: registry, tokens: tokens, store: store, profiles: profiles, refresher: refresher)
    }

    private var monday: Date { ISO8601DateFormatter().date(from: "2026-12-21T08:30:00+01:00")! }

    @Test func digestWithoutAnyRule() async throws {
        let server = Server()
        let f = try fixture(server)
        defer { f.container.cleanup() }
        #expect(f.refresher.shouldSchedule())

        #expect(await f.refresher.run(now: monday.addingTimeInterval(-86_400)).notifications.isEmpty)
        #expect(await server.digestHosts.isEmpty)

        let result = await f.refresher.run(now: monday)
        #expect(result.refreshed)
        #expect(result.notifications.map(\.title) == ["Last week: 1,080 visits (+8%)"])
        #expect(result.notifications.map(\.body) == ["Shop: 1,000 visits the week before."], "Only one server: no name")
        #expect(await server.log.allSatisfy { $0.query["method"] == "MultiSites.getAll" }, "No alert requests")
        #expect(Set(await server.log.compactMap { $0.query["date"] }) == ["today", "2026-12-14"])
        #expect(f.store.loadDigest().settings(for: f.profiles[0].id).lastSentWeek == "2026-W52")

        #expect(await f.refresher.run(now: monday.addingTimeInterval(1800)).notifications.isEmpty)
        #expect(await server.digestHosts.count == 1, "One request")
        #expect(await f.refresher.run(now: monday.addingTimeInterval(7 * 86_400)).notifications.count == 1)
    }

    @Test func scheduledOnlyWhenOnAndLive() throws {
        let f = try fixture(Server(), digest: false)
        defer { f.container.cleanup() }
        #expect(!f.refresher.shouldSchedule())
        try f.store.updateDigest { $0.isEnabled = true }
        #expect(f.refresher.shouldSchedule())
        _ = try f.registry.setDemoMode(true)
        #expect(!f.refresher.shouldSchedule())
    }

    @Test func demoModeSendsNoDigest() async throws {
        let server = Server()
        let f = try fixture(server)
        defer { f.container.cleanup() }
        _ = try f.registry.setDemoMode(true)
        #expect(await f.refresher.run(now: monday) == .nothing)
        #expect(await server.log.isEmpty)
    }

    /// The active server is the one that fails, so nothing else of the pass works either.
    @Test func aFailedServerIsRetriedWithoutRepeatingTheOther() async throws {
        let server = Server { host, _ in host == "a.example.com" ? .fail : .answer }
        let f = try fixture(server, hosts: ["a.example.com", "b.example.com"])
        defer { f.container.cleanup() }
        let first = await f.refresher.run(now: monday)
        #expect(first.notifications.map(\.deepLinkURL) == [DeepLinkRoute.overview(profileID: f.profiles[1].id).url])
        #expect(!first.refreshed)

        await server.set { _, _ in .answer }
        let second = await f.refresher.run(now: monday.addingTimeInterval(3600))
        #expect(first.notifications.map(\.body) == ["b.example.com: Shop: 1,000 visits the week before."])
        #expect(second.notifications.map(\.deepLinkURL) == [DeepLinkRoute.overview(profileID: f.profiles[0].id).url])
        #expect(await server.digestHosts == ["a.example.com"])
        #expect(await f.refresher.run(now: monday.addingTimeInterval(7200)).notifications.isEmpty)
    }

    @Test func digestAndAlertsDoNotStarveEachOther() async throws {
        let server = Server { _, query in query["period"] == "week" ? .hang : .answer }
        var f = try fixture(server)
        defer { f.container.cleanup() }
        f.refresher.timeLimit = .milliseconds(400)
        let rule = AlertRule(profileID: f.profiles[0].id, siteID: 3, kind: .goalConversions(goalID: 1))
        try f.store.saveRules([rule])
        #expect(await f.refresher.run(now: monday).notifications.map(\.title) == ["Conversions: Shop"])

        // The other way round: today's overview and the goals hang.
        await server.set { _, query in query["date"] == "today" ? .hang : .answer }
        #expect(await f.refresher.run(now: monday).notifications.map(\.title) == ["Last week: 1,080 visits (+8%)"])
    }

    /// More servers than turns, and one that always hangs: the others come first in the next run.
    @Test func aHangingServerDoesNotBlockTheOthersForever() async throws {
        let hosts = ["a.example.com", "b.example.com", "c.example.com"]
        let server = Server { host, query in host == "a.example.com" && query["period"] == "week" ? .hang : .answer }
        var f = try fixture(server, hosts: hosts)
        defer { f.container.cleanup() }
        f.refresher.timeLimit = .milliseconds(300)
        f.refresher.maximumConcurrentRequests = 1
        #expect(await f.refresher.run(now: monday).notifications.isEmpty)
        #expect(await f.refresher.run(now: monday).notifications.count == 2)
    }

    @Test func aCancelledRunKeepsTheDigestDue() async throws {
        let server = Server { _, query in query["period"] == "week" ? .hang : .answer }
        let f = try fixture(server)
        defer { f.container.cleanup() }
        let refresher = f.refresher, now = monday
        let run = Task { await refresher.run(now: now) }
        while await server.digestHosts.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        run.cancel()
        #expect(await run.value.notifications.isEmpty)
        await server.set { _, _ in .answer }
        #expect(await refresher.run(now: now).notifications.count == 1)
    }

    /// iOS can end the task while a slow server is still working on its summary; what is marked as sent by
    /// then must have been posted.
    @Test func alertsArePostedBeforeSlowDigestsFinish() async throws {
        actor Posted {
            var titles: [String] = []
            func add(_ title: String) { titles.append(title) }
        }
        let server = Server { _, query in query["period"] == "week" ? .hang : .answer }
        let f = try fixture(server)
        defer { f.container.cleanup() }
        try f.store.saveRules([AlertRule(profileID: f.profiles[0].id, siteID: 3, kind: .goalConversions(goalID: 1))])
        let refresher = f.refresher, now = monday, posted = Posted()
        let run = Task { await refresher.run(now: now) { await posted.add($0.title) } }
        let clock = ContinuousClock(), deadline = clock.now + .seconds(3)
        while await posted.titles.isEmpty, clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await posted.titles == ["Conversions: Shop"])
        run.cancel()
        #expect(await run.value.notifications.map(\.title) == ["Conversions: Shop"], "Listed, but not posted again")
        #expect(await posted.titles.count == 1)
    }

    @Test func overlappingRunsSendOneDigest() async throws {
        let server = Server()
        let f = try fixture(server)
        defer { f.container.cleanup() }
        let refresher = f.refresher, now = monday
        let counts = await withTaskGroup(of: Int.self) { group in
            for _ in 0 ..< 2 { group.addTask { await refresher.run(now: now).notifications.count } }
            return await group.reduce(0, +)
        }
        #expect(counts == 1)
    }

    /// Like turning the summary on late: a server added after this week's time starts next week.
    @Test func aServerAddedInsideTheWindowStartsNextWeek() async throws {
        let server = Server()
        let f = try fixture(server)
        defer { f.container.cleanup() }
        let added = ServerProfile(
            id: UUID(), name: "New", baseURL: URL(string: "https://new.example.com")!, authStyle: .postBody, allowInsecureHTTP: false,
            createdAt: monday.addingTimeInterval(600)
        )
        try f.tokens.save(token: "digest-tok", for: added.id)
        _ = try f.registry.upsert(added, activate: false)
        let tuesday = monday.addingTimeInterval(86_400)
        #expect(await f.refresher.run(now: tuesday).notifications.map(\.deepLinkURL) == [DeepLinkRoute.overview(profileID: f.profiles[0].id).url])
        #expect(await server.digestHosts == ["a.example.com"])
        // This Friday is after it was added.
        try f.store.updateDigest { $0.reschedule(weekday: 6, hour: 8, now: tuesday, calendar: zurich) }
        #expect(await f.refresher.run(now: monday.addingTimeInterval(4 * 86_400)).notifications.map(\.deepLinkURL)
            == [DeepLinkRoute.overview(profileID: added.id).url])
        #expect(await f.refresher.run(now: monday.addingTimeInterval(11 * 86_400)).notifications.count == 2)
    }

    @Test func aFailedSavePostsNothing() async throws {
        let f = try fixture(Server())
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.container.url.path)
            f.container.cleanup()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: f.container.url.path)
        #expect(await f.refresher.run(now: monday).notifications.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.container.url.path)
        #expect(await f.refresher.run(now: monday).notifications.count == 1)
        #expect(await f.refresher.run(now: monday).notifications.isEmpty)
    }

    /// What the old address or token answered is not the edited server's; it stays due and is asked next time.
    @Test(arguments: [true, false])
    func aServerEditedDuringARunGetsNoSummaryOfTheOldOne(changesToken: Bool) async throws {
        let server = Server()
        let f = try fixture(server, hosts: ["a.example.com", "b.example.com"])
        defer { f.container.cleanup() }
        let registry = f.registry, tokens = f.tokens, old = f.profiles[1]
        await server.onRequest { query in
            guard query["period"] == "week" else { return }
            if changesToken {
                try? tokens.save(token: "new-tok", for: old.id)
            } else {
                _ = try? registry.upsert(ServerProfile(
                    id: old.id, name: old.name, baseURL: URL(string: "https://moved.example.com")!, authStyle: old.authStyle,
                    allowInsecureHTTP: old.allowInsecureHTTP, createdAt: old.createdAt
                ), activate: false)
            }
        }
        #expect(await f.refresher.run(now: monday).notifications.map(\.deepLinkURL)
            == [DeepLinkRoute.overview(profileID: f.profiles[0].id).url])
        #expect(f.store.loadDigest().sentWeeks?.keys.contains(old.id.uuidString) == false)

        await server.onRequest { _ in }
        #expect(await f.refresher.run(now: monday.addingTimeInterval(1800)).notifications.map(\.deepLinkURL)
            == [DeepLinkRoute.overview(profileID: old.id).url])
    }

    @Test func turningItOffOrDeletingTheServerDuringARunCounts() async throws {
        let server = Server()
        let f = try fixture(server, hosts: ["a.example.com", "b.example.com"])
        defer { f.container.cleanup() }
        let registry = f.registry, store = f.store, deleted = f.profiles[1].id
        await server.onRequest { query in
            guard query["period"] == "week" else { return }
            var state = registry.load()
            state.profiles.removeAll { $0.id == deleted }
            try? registry.save(state)
            try? store.removeAll(for: deleted)
        }
        #expect(await f.refresher.run(now: monday).notifications.count == 1)
        #expect(store.loadDigest().sentWeeks?.keys.contains(deleted.uuidString) == false)

        await server.onRequest { _ in try? store.updateDigest { $0.isEnabled = false } }
        #expect(await f.refresher.run(now: monday.addingTimeInterval(7 * 86_400)).notifications.isEmpty)
    }
}
