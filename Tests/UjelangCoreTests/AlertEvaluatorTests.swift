import Foundation
import Testing
@testable import UjelangCore

/// M5.4: spike and drop rules measured against the site's usual level.
@Suite("Alert Evaluator")
struct AlertEvaluatorTests {
    /// 2025-12-17T15:00:00Z
    private let now = Date(timeIntervalSince1970: 1_765_983_600)

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Complete days ending yesterday (2025-12-16), oldest first, plus an optional today value.
    private func history(_ completeDays: [Int], today: Int? = nil) -> [SparklinePoint] {
        var points: [SparklinePoint] = []
        for (offset, visits) in completeDays.reversed().enumerated() {
            let date = Self.utc.date(byAdding: .day, value: -(offset + 1), to: now)!
            points.append(SparklinePoint(dateKey: AlertEvaluator.dayKey(date, calendar: Self.utc), visits: visits))
        }
        points.reverse()
        if let today {
            points.append(SparklinePoint(dateKey: "2025-12-17", visits: today))
        }
        return points
    }

    private func rule(_ kind: AlertRule.Kind, lastFired: String? = nil) -> AlertRule {
        AlertRule(id: UUID(), profileID: UUID(), siteID: 3, kind: kind, lastFiredDay: lastFired)
    }

    private func evaluate(_ rule: AlertRule, _ history: [SparklinePoint], today: Int?) -> AlertFiring? {
        AlertEvaluator.evaluate(rule: rule, siteID: 3, siteName: "Shop", history: history, todayVisits: today, now: now, calendar: Self.utc)
    }

    @Test func usualLevelIsTheMedianOfTheLast14CompleteDays() {
        let days = Array(repeating: 100, count: 10) + [400, 400, 400, 1000, 90, 80]
        // Only the last 14 complete days count: 8×100, 3×400, 1000, 90, 80 → median of 14 = (100+100)/2.
        #expect(AlertEvaluator.usualLevel(history: history(days, today: 5000), now: now, calendar: Self.utc) == 100)
        #expect(AlertEvaluator.usualLevel(history: history([60, 70, 80, 90, 100, 110, 120, 130]), now: now, calendar: Self.utc) == 95)
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let days: [Int]
        let today: Int
        let kind: AlertRule.Kind
        let fires: Bool
        let isToday: Bool
        var testDescription: String { "\(kind) today=\(today) yesterday=\(days.last ?? 0)" }
    }

    static let cases: [Case] = [
        Case(days: Array(repeating: 200, count: 14), today: 300, kind: .spike(percent: 50), fires: true, isToday: true),
        Case(days: Array(repeating: 200, count: 14), today: 299, kind: .spike(percent: 50), fires: false, isToday: false),
        Case(days: Array(repeating: 200, count: 13) + [320], today: 10, kind: .spike(percent: 50), fires: true, isToday: false),
        Case(days: Array(repeating: 200, count: 13) + [100], today: 500, kind: .drop(percent: 50), fires: true, isToday: false),
        Case(days: Array(repeating: 200, count: 13) + [101], today: 0, kind: .drop(percent: 50), fires: false, isToday: false),
        // A quiet morning is no drop: the drop is judged on the completed previous day only.
        Case(days: Array(repeating: 200, count: 14), today: 3, kind: .drop(percent: 50), fires: false, isToday: false),
        Case(days: Array(repeating: 200, count: 14), today: 260, kind: .spike(percent: 30), fires: true, isToday: true),
    ]

    @Test(arguments: Self.cases)
    func spikeAndDropAgainstTheUsualLevel(_ c: Case) {
        let firing = evaluate(rule(c.kind), history(c.days, today: c.today), today: c.today)
        #expect((firing != nil) == c.fires)
        if let firing {
            #expect(firing.usualLevel == 200)
            #expect(firing.isToday == c.isToday)
            #expect(firing.dayKey == (c.isToday ? "2025-12-17" : "2025-12-16"))
        }
    }

    @Test func tooLittleHistoryOrTooSmallASiteNeverFires() {
        // 6 complete days: not enough history.
        #expect(evaluate(rule(.spike(percent: 50)), history(Array(repeating: 200, count: 6)), today: 2000) == nil)
        #expect(evaluate(rule(.drop(percent: 50)), history(Array(repeating: 200, count: 5) + [1]), today: 0) == nil)
        // 7 complete days is enough.
        #expect(evaluate(rule(.spike(percent: 50)), history(Array(repeating: 200, count: 7)), today: 2000) != nil)
        // Usual level below 50 visits: small sites don't flap.
        #expect(evaluate(rule(.spike(percent: 50)), history(Array(repeating: 49, count: 14)), today: 500) == nil)
        #expect(evaluate(rule(.spike(percent: 50)), history(Array(repeating: 50, count: 14)), today: 75) != nil)
    }

    @Test func eachRuleFiresAtMostOncePerDayAndAgainAfterTheRollover() {
        let points = history(Array(repeating: 200, count: 13) + [400], today: 400)
        #expect(evaluate(rule(.spike(percent: 50), lastFired: "2025-12-17"), points, today: 400) == nil)
        // Fired yesterday (about yesterday): today's own spike may fire again after the rollover.
        let afterRollover = evaluate(rule(.spike(percent: 50), lastFired: "2025-12-16"), points, today: 400)
        #expect(afterRollover?.isToday == true)
        // Fired yesterday: yesterday's spike is not reported a second time.
        #expect(evaluate(rule(.spike(percent: 50), lastFired: "2025-12-16"), points, today: 10) == nil)
        #expect(evaluate(rule(.drop(percent: 50), lastFired: "2025-12-17"), history(Array(repeating: 200, count: 13) + [10]), today: 0) == nil)
    }

    @Test func missingDaysDoNotCountAsHistory() {
        var points = history(Array(repeating: 200, count: 14), today: 400)
        points.removeSubrange(0 ..< 8) // only 6 complete days left
        #expect(evaluate(rule(.spike(percent: 50)), points, today: 400) == nil)
    }

    @Test func notificationTextNamesSiteDayVisitsAndUsualLevel() throws {
        let en = Locale(identifier: "en_US")
        let spike = try #require(evaluate(rule(.spike(percent: 50)), history(Array(repeating: 1_240, count: 14)), today: 2_300))
        let spikeNote = spike.notification(profileID: UUID(), locale: en)
        #expect(spikeNote.title == "Traffic spike: Shop")
        #expect(spikeNote.body == "Today so far: 2,300 visits, 85% above the usual 1,240 a day.")

        let drop = try #require(evaluate(rule(.drop(percent: 50)), history(Array(repeating: 1_050, count: 13) + [400]), today: 10))
        let dropNote = drop.notification(profileID: UUID(), locale: en)
        #expect(dropNote.title == "Traffic drop: Shop")
        #expect(dropNote.body == "Yesterday: 400 visits, 62% below the usual 1,050 a day.")
        #expect(dropNote.identifier.hasSuffix("2025-12-16"))
    }

    @Test func rulesRoundTripThroughTheStore() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        #expect(store.loadRules().isEmpty)
        let rules = [rule(.spike(percent: 50)), AlertRule(id: UUID(), profileID: UUID(), siteID: nil, kind: .drop(percent: 30), lastFiredDay: "2025-12-01")]
        try store.saveRules(rules)
        #expect(store.loadRules() == rules)
        #expect(FileManager.default.fileExists(atPath: container.url.appendingPathComponent("alerts.json").path))
    }

    // MARK: - No traffic

    /// 2025-12-17 at the given UTC hour.
    private func at(hour: Int, minute: Int = 0) -> Date {
        Self.utc.date(from: DateComponents(year: 2025, month: 12, day: 17, hour: hour, minute: minute))!
    }

    private func evaluate(_ rule: AlertRule, _ history: [SparklinePoint], today: Int?, at date: Date, calendar: Calendar = utc) -> AlertFiring? {
        AlertEvaluator.evaluate(rule: rule, siteID: 3, siteName: "Shop", history: history, todayVisits: today, now: date, calendar: calendar)
    }

    @Test func noTrafficFiresForZeroYesterdayAndForZeroTodayAfterNoon() {
        let normal = history(Array(repeating: 200, count: 14))
        let outage = history(Array(repeating: 200, count: 13) + [0])

        // Yesterday had no visits: reported in the morning already.
        let yesterday = evaluate(rule(.noTraffic), outage, today: 5, at: at(hour: 7))
        #expect(yesterday?.dayKey == "2025-12-16")
        #expect(yesterday?.isToday == false)

        // Still none today: only from 12:00 on.
        #expect(evaluate(rule(.noTraffic), normal, today: 0, at: at(hour: 11, minute: 59)) == nil)
        let today = evaluate(rule(.noTraffic), normal, today: 0, at: at(hour: 12))
        #expect(today?.dayKey == "2025-12-17")
        #expect(today?.isToday == true)
        #expect(evaluate(rule(.noTraffic), normal, today: 1, at: at(hour: 18)) == nil)

        // Noon is the calendar's noon: 11:30 UTC is 12:30 in Zurich.
        var zurich = Self.utc
        zurich.timeZone = TimeZone(identifier: "Europe/Zurich")!
        #expect(evaluate(rule(.noTraffic), normal, today: 0, at: at(hour: 11, minute: 30), calendar: zurich) != nil)
    }

    @Test func noTrafficSilentForSmallSites() {
        #expect(evaluate(rule(.noTraffic), history(Array(repeating: 49, count: 14)), today: 0, at: at(hour: 15)) == nil)
        #expect(evaluate(rule(.noTraffic), history(Array(repeating: 49, count: 13) + [0]), today: 0, at: at(hour: 15)) == nil)
        // Too little history.
        #expect(evaluate(rule(.noTraffic), history(Array(repeating: 200, count: 6)), today: 0, at: at(hour: 15)) == nil)
    }

    @Test func noTrafficNeedsAnAnswerThatSaysZero() {
        var points = history(Array(repeating: 200, count: 14))
        points.removeLast() // yesterday is missing, not zero
        #expect(evaluate(rule(.noTraffic), points, today: nil, at: at(hour: 15)) == nil)
    }

    @Test func noTrafficReportsEachDayOfAnOutageOnce() {
        let outage = history(Array(repeating: 200, count: 13) + [0])
        // Reported yesterday afternoon: silent this morning, today counts on its own after noon.
        let fired = rule(.noTraffic, lastFired: "2025-12-16")
        #expect(evaluate(fired, outage, today: 0, at: at(hour: 8)) == nil)
        #expect(evaluate(fired, outage, today: 0, at: at(hour: 13))?.dayKey == "2025-12-17")
        // Reported this morning: nothing more today.
        #expect(evaluate(rule(.noTraffic, lastFired: "2025-12-17"), outage, today: 0, at: at(hour: 13)) == nil)
    }

    // MARK: - Record

    @Test func recordNeeds28DaysAndFiresOncePerDay() {
        let full = history(Array(repeating: 200, count: 27) + [300])
        let firing = evaluate(rule(.record), full, today: 301)
        #expect(firing?.isToday == true)
        #expect(firing?.previousBest == 300)
        #expect(evaluate(rule(.record), full, today: 300) == nil, "A tie is no record")
        #expect(evaluate(rule(.record, lastFired: "2025-12-17"), full, today: 500) == nil)
        #expect(evaluate(rule(.record, lastFired: "2025-12-16"), full, today: 500) != nil)

        #expect(evaluate(rule(.record), history(Array(repeating: 200, count: 27)), today: 5000) == nil)
        var gap = full
        gap.remove(at: 10)
        #expect(evaluate(rule(.record), gap, today: 5000) == nil)
        // The best day lies 29 days back: outside the window.
        #expect(evaluate(rule(.record), history([900] + Array(repeating: 200, count: 28)), today: 250) != nil)
        // Small sites stay silent.
        #expect(evaluate(rule(.record), history(Array(repeating: 49, count: 28)), today: 500) == nil)
    }

    @Test func recordTreatsEmptyDaysBeforeTheFirstVisitAsNoHistory() {
        // Matomo also answers for days before the site existed, with empty buckets.
        let newSite = history(Array(repeating: 0, count: 20) + Array(repeating: 200, count: 10))
        #expect(evaluate(rule(.record), newSite, today: 500) == nil)
        // An empty day in between is a day of history.
        let quietDay = history(Array(repeating: 200, count: 20) + [0] + Array(repeating: 200, count: 9))
        #expect(evaluate(rule(.record), quietDay, today: 500) != nil)
    }

    // MARK: - Goal conversions

    private func goal(_ count: Int, _ state: GoalAlertState?, rule: AlertRule? = nil) -> (firing: AlertFiring?, state: GoalAlertState) {
        AlertEvaluator.evaluateGoal(
            rule: rule ?? self.rule(.goalConversions(goalID: 2)), siteID: 3, siteName: "Shop",
            conversionsToday: count, state: state, todayKey: "2025-12-17"
        )
    }

    @Test func goalAlertFiresOnlyOnIncrease() {
        let up = goal(5, GoalAlertState(dayKey: "2025-12-17", count: 2))
        #expect(up.firing?.newConversions == 3)
        #expect(up.firing?.totalConversions == 5)
        #expect(up.state == GoalAlertState(dayKey: "2025-12-17", count: 5))

        // Matomo re-archived to a lower number: stored, not reported.
        let down = goal(4, up.state)
        #expect(down.firing == nil)
        #expect(down.state.count == 4)
        #expect(goal(5, down.state).firing?.newConversions == 1)
    }

    @Test func goalAlertStartsFromZeroOnANewDay() {
        let nextDay = goal(3, GoalAlertState(dayKey: "2025-12-16", count: 40))
        #expect(nextDay.firing?.newConversions == 3)
        #expect(nextDay.state == GoalAlertState(dayKey: "2025-12-17", count: 3))
        #expect(goal(2, nil).firing?.newConversions == 2)
        #expect(goal(0, nil).firing == nil)
        #expect(goal(0, nil).state == GoalAlertState(dayKey: "2025-12-17", count: 0))
    }

    @Test func goalAlertSilentWhenRunTwiceWithSameCount() {
        let first = goal(3, nil)
        #expect(first.firing != nil)
        let second = goal(3, first.state)
        #expect(second.firing == nil)
        #expect(second.state == first.state)
    }

    @Test func evaluateLeavesGoalRulesToEvaluateGoal() {
        #expect(evaluate(rule(.goalConversions(goalID: nil)), history(Array(repeating: 200, count: 30)), today: 900) == nil)
    }

    // MARK: - Texts

    @Test func notificationTextsOfTheNewKinds() throws {
        let en = Locale(identifier: "en_US")
        let usual = history(Array(repeating: 1_240, count: 28))

        let none = try #require(evaluate(rule(.noTraffic), usual, today: 0)).notification(profileID: UUID(), locale: en)
        #expect(none.title == "No traffic: Shop")
        #expect(none.body == "No visits today so far. Usual: 1,240 a day.")
        let noneYesterday = try #require(evaluate(rule(.noTraffic), history(Array(repeating: 1_240, count: 13) + [0]), today: 8))
            .notification(profileID: UUID(), locale: en)
        #expect(noneYesterday.body == "No visits yesterday. Usual: 1,240 a day.")

        let record = try #require(evaluate(rule(.record), usual, today: 2_300)).notification(profileID: UUID(), locale: en)
        #expect(record.title == "Record day: Shop")
        #expect(record.body == "Today so far: 2,300 visits, more than on any of the last 28 days (previous best: 1,240).")

        var named = rule(.goalConversions(goalID: 2))
        named.goalName = "Newsletter"
        let three = try #require(goal(5, GoalAlertState(dayKey: "2025-12-17", count: 2), rule: named).firing)
            .notification(profileID: UUID(), locale: en)
        #expect(three.title == "Goal Newsletter: Shop")
        #expect(three.body == "3 new conversions today (5 in total)")
        let one = try #require(goal(6, GoalAlertState(dayKey: "2025-12-17", count: 5), rule: rule(.goalConversions(goalID: nil))).firing)
            .notification(profileID: UUID(), locale: en)
        #expect(one.title == "Conversions: Shop")
        #expect(one.body == "1 new conversion today (6 in total)")
        // Two goal notifications on one day don't replace each other.
        #expect(one.identifier != three.identifier)
    }

    @Test func newTextsShipInGerman() throws {
        let path = try #require(CoreResources.bundle.path(forResource: "de", ofType: "lproj"))
        let german = try #require(Bundle(path: path))
        func text(_ key: String) -> String { german.localizedString(forKey: key, value: "missing", table: nil) }
        #expect(text("No traffic: %@") == "Keine Besuche: %@")
        #expect(text("Record day: %@") == "Rekordtag: %@")
        #expect(String.localizedStringWithFormat(text("%lld new conversions today (%@ in total)"), 1, "5") == "1 neue Konversion heute (5 insgesamt)")
        #expect(String.localizedStringWithFormat(text("%lld new conversions today (%@ in total)"), 3, "5") == "3 neue Konversionen heute (5 insgesamt)")
        for key in [
            "No visits today so far. Usual: %@ a day.", "No visits yesterday. Usual: %@ a day.", "Goal %@: %@", "Conversions: %@",
            "Today so far: %@ visits, more than on any of the last 28 days (previous best: %@).",
        ] {
            #expect(text(key) != "missing" && text(key) != key)
        }
    }

    // MARK: - Storage

    /// Captured from version 1.0 (build 8) before the new kinds were added.
    private static let rulesWrittenBy10 = #"[{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E01","kind":{"spike":{"percent":50}},"lastFiredDay":"2025-12-17","profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10","siteID":3},{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E02","kind":{"drop":{"percent":40}},"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10"}]"#
    private static let profileOf10 = UUID(uuidString: "0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10")!

    private func rulesFile(_ container: TempContainer) -> URL {
        container.url.appendingPathComponent("alerts.json")
    }

    @Test func rulesFileWrittenBy10StillDecodes() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        try Data(Self.rulesWrittenBy10.utf8).write(to: rulesFile(container))
        let store = AlertStore(containerURL: container.url)
        let rules = store.loadRules()
        #expect(rules == [
            AlertRule(id: UUID(uuidString: "5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E01")!, profileID: Self.profileOf10, siteID: 3, kind: .spike(percent: 50), lastFiredDay: "2025-12-17"),
            AlertRule(id: UUID(uuidString: "5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E02")!, profileID: Self.profileOf10, siteID: nil, kind: .drop(percent: 40)),
        ])
        // Spike and drop are still written the way 1.0 reads them.
        try store.saveRules(rules)
        #expect(try String(contentsOf: rulesFile(container), encoding: .utf8) == Self.rulesWrittenBy10)
    }

    @Test func newKindsRoundTrip() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        var named = rule(.goalConversions(goalID: 4))
        named.goalName = "Newsletter"
        let rules = [rule(.noTraffic), rule(.record), rule(.goalConversions(goalID: nil)), named]
        try store.saveRules(rules)
        #expect(store.loadRules() == rules)
    }

    @Test func oneUnknownRuleNeitherHidesNorLosesTheOthers() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        let unknown = #"{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E03","kind":{"moonPhase":{"percent":50}},"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10"}"#
        try Data((Self.rulesWrittenBy10.dropLast() + "," + unknown + "]").utf8).write(to: rulesFile(container))
        let store = AlertStore(containerURL: container.url)
        #expect(store.loadRules().count == 2)

        // Saving keeps the rule it could not read.
        try store.saveRules(Array(store.loadRules().dropFirst()))
        #expect(store.loadRules().count == 1)
        #expect(try String(contentsOf: rulesFile(container), encoding: .utf8).contains("moonPhase"))

        // Deleting the server removes it with the others.
        try store.removeAll(for: Self.profileOf10)
        #expect(try String(contentsOf: rulesFile(container), encoding: .utf8) == "[]")
    }

    @Test func aFileThatCannotBeReadIsNeverOverwrittenWithoutACopy() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: rulesFile(container))
        let store = AlertStore(containerURL: container.url)
        #expect(store.loadRules().isEmpty)
        try store.removeAll(for: UUID())
        #expect(try String(contentsOf: rulesFile(container), encoding: .utf8) == "not json")

        // Adding an alert must still work; the damaged file is kept next to it.
        try store.saveRules([rule(.record)])
        #expect(store.loadRules().count == 1)
        let copy = container.url.appendingPathComponent("alerts-unreadable.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "not json")
    }

    /// What was counted at the old address says nothing about the new one. The rules are the user's.
    @Test func anotherAddressEndsTheHistoryButKeepsTheRules() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        let (moved, other) = (UUID(), UUID())
        let rules = [moved, other].map { AlertRule(profileID: $0, siteID: 3, kind: .goalConversions(goalID: 1)) }
        try store.saveRules(rules)
        for (id, rule) in zip([moved, other], rules) {
            for metric in [SiteMetric.visits, .revenue] {
                try store.saveHistory(.init(dayKey: "2025-12-17", points: []), profileID: id, siteID: 3, metric: metric)
            }
            try store.saveRunState(.init(siteListDay: "2025-12-17"), profileID: id)
            try store.saveGoalState(GoalAlertState(dayKey: "2025-12-17", count: 4), ruleID: rule.id)
        }
        store.removeHistory(for: moved)
        #expect(store.loadRules() == rules)
        for metric in [SiteMetric.visits, .revenue] {
            #expect(store.loadHistory(profileID: moved, siteID: 3, metric: metric) == nil)
            #expect(store.loadHistory(profileID: other, siteID: 3, metric: metric) != nil)
        }
        #expect(store.loadRunState(profileID: moved) == .init())
        #expect(store.loadRunState(profileID: other) != .init())
        #expect(store.loadGoalState(ruleID: rules[0].id) == nil)
        #expect(store.loadGoalState(ruleID: rules[1].id) != nil)
    }

    @Test func deletingARuleOrServerRemovesItsGoalState() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        let profileID = UUID()
        let rules = (0 ..< 3).map { _ in AlertRule(profileID: profileID, siteID: 3, kind: .goalConversions(goalID: nil)) }
            + [AlertRule(profileID: UUID(), siteID: 3, kind: .goalConversions(goalID: nil))]
        try store.saveRules(rules)
        let state = GoalAlertState(dayKey: "2025-12-17", count: 4)
        for rule in rules { try store.saveGoalState(state, ruleID: rule.id) }
        #expect(store.loadGoalState(ruleID: rules[0].id) == state)

        try store.saveRules(Array(rules.dropFirst()))
        #expect(store.loadGoalState(ruleID: rules[0].id) == nil)
        #expect(store.loadGoalState(ruleID: rules[1].id) == state)

        try store.removeAll(for: profileID)
        #expect(store.loadGoalState(ruleID: rules[1].id) == nil)
        #expect(store.loadGoalState(ruleID: rules[2].id) == nil)
        #expect(store.loadGoalState(ruleID: rules[3].id) == state)
    }

    // MARK: - N1.3 fix round 1

    @Test func noTrafficTodayNeedsNoonAtTheSiteAndOnTheDevice() {
        var tokyo = Self.utc
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let normal = history(Array(repeating: 200, count: 14))
        func fires(_ hour: Int, site: Calendar, device: Calendar) -> Bool {
            AlertEvaluator.evaluate(
                rule: rule(.noTraffic), siteID: 3, siteName: "Shop", history: normal, todayVisits: 0,
                now: at(hour: hour), calendar: site, deviceCalendar: device
            ) != nil
        }
        // 05:00 UTC is 14:00 in Tokyo.
        #expect(!fires(5, site: tokyo, device: Self.utc))
        #expect(!fires(5, site: Self.utc, device: tokyo))
        #expect(fires(12, site: tokyo, device: Self.utc))
    }

    /// A rule for all sites meets days that differ by one; they must not take turns firing.
    @Test func sitesOnDifferentDaysDoNotMakeARuleFireBackAndForth() {
        let points = history(Array(repeating: 200, count: 14))
        #expect(evaluate(rule(.spike(percent: 50), lastFired: "2025-12-18"), points, today: 900) == nil)
        // A day far ahead comes from a wrong clock and doesn't silence the rule for good.
        #expect(evaluate(rule(.spike(percent: 50), lastFired: "2030-01-01"), points, today: 900) != nil)
    }

    @Test func updateRulesLosesNoChange() async throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let url = container.url
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 40 {
                group.addTask {
                    // A store of its own each time, like the refresher and the settings screen.
                    try? AlertStore(containerURL: url).updateRules { $0.append(AlertRule(profileID: UUID(), siteID: 1, kind: .record)) }
                }
            }
        }
        #expect(AlertStore(containerURL: url).loadRules().count == 40)
    }

    @Test func matomoTimeZones() throws {
        func offset(_ zone: String?) -> Int? {
            MatomoSite(id: 1, name: "A", mainURL: "", timezone: zone).timeZone?.secondsFromGMT(for: now)
        }
        #expect(offset("UTC") == 0)
        #expect(offset("Europe/Zurich") == 3600)
        #expect(offset("UTC+2") == 7200)
        #expect(offset("UTC-3.5") == -12600)
        #expect(offset("UTC+5.75") == 20700)
        #expect(offset("UTC+99") == nil)
        #expect(offset("Mars/Base") == nil)
        #expect(offset(nil) == nil)
    }

    @Test func siteListKeepsZoneAndCurrencyWhenSavedFromTheOverview() throws {
        let old = try JSONDecoder().decode([MatomoSite].self, from: Data(#"[{"idsite":1,"name":"Shop","main_url":"https://shop.ch","currency":"CHF"}]"#.utf8))
        #expect(old.first?.timezone == nil)

        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        try cache.saveSites([MatomoSite(id: 1, name: "Shop", mainURL: "https://shop.ch", currency: "CHF", timezone: "UTC+2")], for: profileID)
        // The overview knows neither.
        try cache.saveOverviewSites([MatomoSite(id: 1, name: "New name", mainURL: "https://shop.ch")], for: profileID)
        #expect(cache.loadSites(for: profileID) == [
            MatomoSite(id: 1, name: "New name", mainURL: "https://shop.ch", currency: "CHF", timezone: "UTC+2"),
        ])
        // The server's own list says all there is to say: what it leaves out is gone.
        let listed = [MatomoSite(id: 1, name: "Shop", mainURL: "https://shop.ch")]
        try cache.saveSites(listed, for: profileID)
        #expect(cache.loadSites(for: profileID) == listed)
    }

    // MARK: - P2.4 New referrer, 404 spike, slow pages

    private let english = Locale(identifier: "en_US")

    private func rows(_ websites: [(String, Int)]) -> [RankedRow] {
        websites.map { RankedRow(id: $0.0, label: $0.0, value: $0.1) }
    }

    private func referrers(
        _ today: [(String, Int)], seed: [(String, Int)] = [], state: ReferrerAlertState?, on day: String = "2025-12-17"
    ) -> (firing: AlertFiring?, state: ReferrerAlertState) {
        AlertEvaluator.evaluateNewReferrers(
            rule: rule(.newReferrer), siteID: 3, siteName: "Alpenblog", today: rows(today), seed: rows(seed), state: state,
            todayKey: day
        )
    }

    @Test func newReferrerFirstRunOnlyLearns() {
        let first = referrers(
            [("news.ycombinator.com", 48), ("Example.org", 7)], seed: [("Example.org", 300), ("blog.example.com", 2)], state: nil
        )
        #expect(first.firing == nil)
        // Lower-cased, each once, the busiest of the 30 days and then today's last.
        #expect(first.state.known == ["blog.example.com", "news.ycombinator.com", "example.org"])
        // From then on only what is not in there counts.
        #expect(referrers([("news.ycombinator.com", 90)], state: first.state).firing == nil)
    }

    @Test func newReferrerFiresOncePerWebsite() throws {
        let today = [("news.ycombinator.com", 48), ("example.org", 20)]
        let first = referrers(today, state: ReferrerAlertState(known: ["example.org"]))
        let firing = try #require(first.firing)
        #expect(firing.detail == "news.ycombinator.com")
        #expect(firing.visits == 48)
        #expect(firing.dayKey == "2025-12-17")
        #expect(firing.isToday)
        let notification = firing.notification(profileID: UUID(), locale: english)
        #expect(notification.title == "New referrer: Alpenblog")
        #expect(notification.body == "news.ycombinator.com sent 48 visits today.")
        // All of today's websites are known now, in today's order at the end.
        #expect(first.state.known == ["news.ycombinator.com", "example.org"])

        // The same rows again, and the same website written differently: nothing.
        #expect(referrers(today, state: first.state).firing == nil)
        #expect(referrers([("News.YCombinator.com", 60)], state: first.state).firing == nil)
        // `lastFiredDay` plays no part: another website on the same day is announced, beside the first.
        let later = try #require(referrers(today + [("lobste.rs", 9)], state: first.state).firing)
        #expect(later.detail == "lobste.rs")
        #expect(later.notification(profileID: UUID(), locale: english).identifier != notification.identifier)
    }

    @Test func newReferrerNeedsFiveVisits() {
        let quiet = referrers([("a.example", 4)], state: ReferrerAlertState(known: []))
        #expect(quiet.firing == nil)
        // Not known yet: it was first seen today and can still be announced today.
        #expect(quiet.state.known.isEmpty)
        #expect(quiet.state.pending == ["a.example": "2025-12-17"])
        #expect(referrers([("a.example", 5)], state: ReferrerAlertState(known: [])).firing?.visits == 5)
        // Matomo's row for everything beyond its limit is no website, and neither is a row without a name.
        let others = referrers([("Others", 80), ("", 30), ("  ", 30)], state: ReferrerAlertState(known: []))
        #expect(others.firing == nil)
        #expect(others.state.known.isEmpty)
    }

    /// The 09:00 check sees a website with 2 visits; by 18:00 it has sent 300.
    @Test func newReferrerSeenBelowFiveIsAnnouncedOnceLaterThatDay() throws {
        let morning = referrers([("alpenblog.ch", 2)], state: ReferrerAlertState(known: ["example.org"]))
        #expect(morning.firing == nil)
        // Still small at noon, and for a while not among the rows at all: nothing changes.
        let noon = referrers([("Alpenblog.ch", 4)], state: morning.state)
        #expect(noon.firing == nil)
        let absent = referrers([], state: noon.state)
        #expect(absent.state == morning.state)
        let evening = referrers([("alpenblog.ch", 300)], state: absent.state)
        let firing = try #require(evening.firing)
        #expect(firing.detail == "alpenblog.ch")
        #expect(firing.visits == 300)
        #expect(evening.state.known == ["example.org", "alpenblog.ch"])
        #expect(evening.state.pending == nil)
        // Once.
        #expect(referrers([("alpenblog.ch", 400)], state: evening.state).firing == nil)
        #expect(referrers([("alpenblog.ch", 400)], state: evening.state, on: "2025-12-18").firing == nil)
    }

    /// A website that sent visits on an earlier day has sent visits before.
    @Test func newReferrerSeenBelowFiveIsKnownTheNextDay() {
        let today = referrers([("alpenblog.ch", 2), ("gone.example", 1)], state: ReferrerAlertState(known: ["example.org"]))
        #expect(today.state.pending == ["alpenblog.ch": "2025-12-17", "gone.example": "2025-12-17"])
        let tomorrow = referrers([("alpenblog.ch", 300), ("fresh.example", 3)], state: today.state, on: "2025-12-18")
        #expect(tomorrow.firing == nil)
        // Also the one that isn't among today's rows; a website of the new day waits in its place.
        #expect(tomorrow.state.known == ["example.org", "gone.example", "alpenblog.ch"])
        #expect(tomorrow.state.pending == ["fresh.example": "2025-12-18"])
        // A day that can't be read, or a clock that went back, counts as another day.
        let odd = ReferrerAlertState(known: [], pending: ["a.example": "soon", "b.example": "2025-12-19"])
        let result = referrers([("a.example", 50), ("b.example", 50)], state: odd)
        #expect(result.firing == nil)
        #expect(result.state == ReferrerAlertState(known: ["a.example", "b.example"]))
    }

    /// As 7764882 wrote it: no `pending`.
    @Test func referrerStateWithoutPendingStillDecodes() throws {
        let old = try JSONDecoder().decode(ReferrerAlertState.self, from: Data(#"{"known":["example.org","news.ycombinator.com"]}"#.utf8))
        #expect(old == ReferrerAlertState(known: ["example.org", "news.ycombinator.com"]))
        #expect(old.pending == nil)
        // Without waiting websites the file is written as before.
        #expect(String(decoding: try JSONEncoder().encode(old), as: UTF8.self) == #"{"known":["example.org","news.ycombinator.com"]}"#)
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        let state = ReferrerAlertState(known: ["example.org"], pending: ["alpenblog.ch": "2025-12-17"])
        let id = UUID()
        try store.saveReferrerState(state, ruleID: id)
        #expect(store.loadReferrerState(ruleID: id) == state)
    }

    @Test func newReferrerNamesThreeAndCountsTheRest() throws {
        let five = [("a.example", 50), ("b.example", 40), ("c.example", 30), ("d.example", 20), ("e.example", 10), ("f.example", 4)]
        let firing = try #require(referrers(five, state: ReferrerAlertState(known: [])).firing)
        #expect(firing.detail == "a.example, b.example, c.example")
        #expect(firing.unnamedCount == 2)
        #expect(firing.visits == 150)
        #expect(
            firing.notification(profileID: UUID(), locale: english).body
                == "a.example, b.example, c.example and 2 more together sent 150 visits today."
        )
        #expect(firing.websiteCount == 5)
        let two = try #require(referrers(Array(five.prefix(2)), state: ReferrerAlertState(known: [])).firing)
        #expect(two.unnamedCount == nil)
        // One website stays one, whatever its name.
        let comma = try #require(referrers([("Blog, the", 9)], state: ReferrerAlertState(known: [])).firing)
        #expect(comma.notification(profileID: UUID(), locale: english).body == "Blog, the sent 9 visits today.")
        #expect(two.notification(profileID: UUID(), locale: english).body == "a.example, b.example together sent 90 visits today.")
        // Out of order: the busiest are named.
        let unordered = try #require(referrers(five.reversed(), state: ReferrerAlertState(known: [])).firing)
        #expect(unordered.detail == "a.example, b.example, c.example")
    }

    @Test func knownReferrersAreCappedOldestFirst() {
        let known = (0 ..< AlertEvaluator.knownReferrerLimit).map { "site\($0).example" }
        let result = referrers([("site0.example", 1), ("new1.example", 20), ("new2.example", 30), ("small.example", 3)], state: ReferrerAlertState(known: known))
        // Known and waiting together stay within the limit.
        #expect(result.state.known.count == 1999)
        #expect(result.state.pending == ["small.example": "2025-12-17"])
        // Seen today is the newest; those that were seen longest ago made room.
        #expect(result.state.known.suffix(3) == ["site0.example", "new1.example", "new2.example"])
        #expect(result.state.known.first == "site4.example")
        // A first run with more than fits keeps the busiest of the 30 days and today's.
        let seed = (0 ..< 2500).map { ("seed\($0).example", 3000 - $0) }
        let first = referrers([("today.example", 1)], seed: seed, state: nil).state.known
        #expect(first.count == 2000)
        #expect(first.last == "today.example")
        #expect(first.contains("seed0.example") && !first.contains("seed2499.example"))
    }

    private func notFound(_ days: [Int], today: Int?, lastFired: String? = nil) -> AlertFiring? {
        AlertEvaluator.evaluateNotFound(
            rule: rule(.notFound, lastFired: lastFired), siteID: 3, siteName: "Shop", history: history(days, today: today),
            todayKey: "2025-12-17"
        )
    }

    @Test func notFoundNeedsTenAndThreeTimesTheUsual() throws {
        let usual = Array(repeating: 4, count: 14)
        let firing = try #require(notFound(usual, today: 37))
        #expect(firing.visits == 37)
        #expect(firing.usualLevel == 4)
        #expect(firing.dayKey == "2025-12-17")
        #expect(firing.isToday)
        let notification = firing.notification(profileID: UUID(), locale: english)
        #expect(notification.title == "Pages not found: Shop")
        #expect(notification.body == "37 pages not found today, usually 4 a day.")
        // Three times the usual.
        #expect(notFound(usual, today: 11) == nil)
        #expect(notFound(usual, today: 12) != nil)
        // And ten at least.
        #expect(notFound(Array(repeating: 2, count: 14), today: 9) == nil)
        #expect(notFound(Array(repeating: 2, count: 14), today: 10) != nil)
        // The median, not the mean: one bad day before does not raise the usual level. Only the 14 days before count.
        #expect(notFound(Array(repeating: 500, count: 6) + Array(repeating: 4, count: 13) + [500], today: 12) != nil)
        // Between two middle days: 4 and 6 are 5.
        #expect(notFound(Array(repeating: 4, count: 7) + Array(repeating: 6, count: 7), today: 14) == nil)
        #expect(notFound(Array(repeating: 4, count: 7) + Array(repeating: 6, count: 7), today: 15)?.usualLevel == 5)
    }

    @Test func notFoundTreatsMissingFolderAsZero() async throws {
        // A site that doesn't title its error page "404/…" has no such folder: every day is `[]`.
        let quiet = "{" + (3 ... 17).map { #""2025-12-\#(String(format: "%02d", $0))":[]"# }.joined(separator: ",") + "}"
        let transport = MockHTTPTransport { _ in (Data(quiet.utf8), 200) }
        let never = try await MatomoAPIClient(transport: transport).alertNotFoundHistory(profile: makeProfile(), token: "t", siteID: 3)
        #expect(never.count == 15)
        #expect(never.allSatisfy { $0.visits == 0 })
        #expect(never.map(\.dateKey) == never.map(\.dateKey).sorted())
        let query = try #require(await transport.recordedRequests().first.map { queryDictionary(from: $0.url) })
        #expect(query["method"] == "Actions.getPageTitles")
        #expect(query["idSite"] == "3")
        #expect(query["period"] == "day")
        #expect(query["date"] == "last15")
        #expect(query["filter_pattern"] == #"^\s*404(/|$)"#)
        #expect(query["filter_limit"] == "-1")
        #expect(query["flat"] == nil)
        #expect(
            AlertEvaluator.evaluateNotFound(rule: rule(.notFound), siteID: 3, siteName: "Shop", history: never, todayKey: "2025-12-17") == nil
        )

        // The folder among other rows, numbers as text, a day of its own shape, a key that is no day.
        let mixed = #"""
        {"2025-12-15":[{"label":" 404","nb_hits":"4","nb_visits":3}],
         "2025-12-16":[{"label":"404 tips","nb_hits":90},{"label":404,"nb_hits":6}],
         "2025-12-17":[{"label":"404","nb_visits":2}],
         "2025-12-14":{"label":"404","nb_hits":3},
         "total":[{"label":"404","nb_hits":99}]}
        """#
        let some = try await MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(mixed.utf8), 200) })
            .alertNotFoundHistory(profile: makeProfile(), token: "t", siteID: 3)
        // A row without readable views and a day that is no list are unknown, not 0.
        #expect(some == [SparklinePoint(dateKey: "2025-12-15", visits: 4), SparklinePoint(dateKey: "2025-12-16", visits: 6)])
        #expect(try await MatomoAPIClient(transport: MockHTTPTransport { _ in (Data("[]".utf8), 200) })
            .alertNotFoundHistory(profile: makeProfile(), token: "t", siteID: 3).isEmpty)

        // Without grouping at the slash, the default, every address is a row of its own.
        let ungrouped = #"""
        {"2025-12-15":[{"label":" 404/URL = /a/From = ","nb_hits":4},{"label":" 404/URL = /b/From = ","nb_hits":3},{"label":" 4045/x","nb_hits":9}]}
        """#
        let rows = try await MatomoAPIClient(transport: MockHTTPTransport { _ in (Data(ungrouped.utf8), 200) })
            .alertNotFoundHistory(profile: makeProfile(), token: "t", siteID: 3)
        #expect(rows == [SparklinePoint(dateKey: "2025-12-15", visits: 7)])

        // A usual level of 0 counts as 1: ten today are enough, and the text names what today was compared with.
        let zeros = Array(repeating: 0, count: 14)
        #expect(notFound(zeros, today: 9) == nil)
        let firing = try #require(notFound(zeros, today: 10))
        #expect(firing.usualLevel == 1)
        #expect(firing.notification(profileID: UUID(), locale: english).body == "10 pages not found today, usually 1 a day.")
    }

    @Test func notFoundFiresOncePerDay() {
        let usual = Array(repeating: 4, count: 14)
        #expect(notFound(usual, today: 37, lastFired: "2025-12-17") == nil)
        #expect(notFound(usual, today: 37, lastFired: "2025-12-16") != nil)
        // Without today's count, or without a day before, there is nothing to compare.
        #expect(notFound(usual, today: nil) == nil)
        #expect(notFound([], today: 37) == nil)
        // Seven earlier days at least, as for the other kinds.
        #expect(notFound(Array(repeating: 0, count: 1), today: 37) == nil)
        #expect(notFound(Array(repeating: 4, count: 6), today: 37) == nil)
        #expect(notFound(Array(repeating: 4, count: 7), today: 37) != nil)
    }

    /// The 14 days before yesterday (oldest first), yesterday (2025-12-16) and today.
    private func speed(_ before: [Double?], yesterday: Double?, today: Double? = 9) -> [PageSpeedDay] {
        (before + [yesterday, today]).reversed().enumerated().map { offset, seconds in
            let date = Self.utc.date(byAdding: .day, value: -offset, to: now)!
            return PageSpeedDay(dateKey: AlertEvaluator.dayKey(date, calendar: Self.utc), seconds: seconds)
        }.reversed()
    }

    private func slowPages(_ history: [PageSpeedDay], lastFired: String? = nil) -> AlertFiring? {
        AlertEvaluator.evaluateSlowPages(
            rule: rule(.slowPages, lastFired: lastFired), siteID: 3, siteName: "Shop", history: history, todayKey: "2025-12-17"
        )
    }

    @Test func slowPagesNeedsSevenDaysWithData() {
        let six: [Double?] = Array(repeating: nil, count: 8) + Array(repeating: 1.9, count: 6)
        #expect(slowPages(speed(six, yesterday: 9)) == nil)
        let seven: [Double?] = Array(repeating: nil, count: 7) + Array(repeating: 1.9, count: 7)
        #expect(slowPages(speed(seven, yesterday: 9)) != nil)
        // Days before the 14 don't help.
        #expect(slowPages(speed(Array(repeating: 1.9, count: 6) + Array(repeating: nil, count: 8) + Array(repeating: 1.9, count: 6), yesterday: 9)) == nil)
        // A day measured as 0 has no data.
        #expect(slowPages(speed(Array(repeating: 0, count: 8) + Array(repeating: 1.9, count: 6), yesterday: 9)) == nil)
    }

    @Test func slowPagesComparesYesterdayWithTheMedian() throws {
        let usual: [Double?] = Array(repeating: 1.9, count: 14)
        let firing = try #require(slowPages(speed(usual, yesterday: 3.4)))
        #expect(firing.seconds == 3.4)
        #expect(firing.usualSeconds == 1.9)
        #expect(firing.dayKey == "2025-12-16")
        #expect(!firing.isToday)
        let notification = firing.notification(profileID: UUID(), locale: english)
        #expect(notification.title == "Slow pages: Shop")
        #expect(notification.body == "Pages took 3.4 s on average yesterday, usually 1.9 s.")
        #expect(firing.notification(profileID: UUID(), locale: Locale(identifier: "de_CH")).body.contains("3.4"))
        #expect(firing.notification(profileID: UUID(), locale: Locale(identifier: "de_DE")).body.contains("3,4"))

        // One and a half times the usual.
        #expect(slowPages(speed(usual, yesterday: 2.8)) == nil)
        #expect(slowPages(speed(usual, yesterday: 2.9)) != nil)
        // And a second at least.
        let fast: [Double?] = Array(repeating: 0.5, count: 14)
        #expect(slowPages(speed(fast, yesterday: 0.99)) == nil)
        #expect(slowPages(speed(fast, yesterday: 1)) != nil)
        // The median: 1 and 3 are 2, and a single slow day before changes little.
        let split: [Double?] = Array(repeating: 1, count: 7) + Array(repeating: 3, count: 7)
        #expect(slowPages(speed(split, yesterday: 2.9)) == nil)
        #expect(slowPages(speed(split, yesterday: 3))?.usualSeconds == 2)
        #expect(slowPages(speed(Array(repeating: 1.9, count: 13) + [30], yesterday: 3.4)) != nil)

        // Today's seconds play no part, a yesterday without data doesn't fire, and one notification a day.
        #expect(slowPages(speed(usual, yesterday: 1.9, today: 30)) == nil)
        #expect(slowPages(speed(usual, yesterday: nil)) == nil)
        #expect(slowPages(Array(speed(usual, yesterday: 3.4).dropLast())) != nil)
        #expect(slowPages(speed(usual, yesterday: 3.4), lastFired: "2025-12-17") == nil)
        #expect(slowPages(speed(usual, yesterday: 3.4), lastFired: "2025-12-16") != nil)
    }

    /// `PagePerformance.get` may answer with keys that are no days.
    @Test func slowPagesIgnoresKeysThatAreNoDays() {
        let usual: [Double?] = Array(repeating: 1.9, count: 14)
        let stray = [
            PageSpeedDay(dateKey: "total", seconds: 99), PageSpeedDay(dateKey: "2025-12-16 00:00", seconds: 99),
            PageSpeedDay(dateKey: "2025-12-32", seconds: 99), PageSpeedDay(dateKey: "", seconds: 99),
        ]
        #expect(slowPages(speed(usual, yesterday: 1.9) + stray) == nil)
        #expect(slowPages(stray + speed(usual, yesterday: 3.4))?.seconds == 3.4)
        // Seven days of data must be days.
        let six: [Double?] = Array(repeating: nil, count: 8) + Array(repeating: 1.9, count: 6)
        #expect(slowPages(speed(six, yesterday: 9) + stray) == nil)
        #expect(slowPages(stray) == nil)
        #expect(slowPages([]) == nil)
    }

    @Test func alertReferrersAskForWebsitesWithoutTheSummaryRow() async throws {
        let answer = #"[{"label":"news.ycombinator.com","nb_visits":"48"},{"label":"Others","nb_visits":9,"issummaryrow":true}]"#
        let transport = MockHTTPTransport { _ in (Data(answer.utf8), 200) }
        let client = MatomoAPIClient(transport: transport)
        let today = try await client.alertReferrers(profile: makeProfile(), token: "t", siteID: 3, period: "day", date: "today", limit: 50)
        #expect(today.map(\.label) == ["news.ycombinator.com"])
        #expect(today.first?.value == 48)
        _ = try await client.alertReferrers(profile: makeProfile(), token: "t", siteID: 3, period: "range", date: "last30", limit: 500)
        let queries = await transport.recordedRequests().map { queryDictionary(from: $0.url) }
        #expect(queries.map { $0["method"] } == ["Referrers.getWebsites", "Referrers.getWebsites"])
        #expect(queries.map { $0["period"] } == ["day", "range"])
        #expect(queries.map { $0["date"] } == ["today", "last30"])
        #expect(queries.map { $0["filter_limit"] } == ["50", "500"])
        #expect(queries.allSatisfy { $0["idSite"] == "3" && $0["segment"] == nil })
    }

    @Test func watchdogTextsShipInGerman() throws {
        let path = try #require(CoreResources.bundle.path(forResource: "de", ofType: "lproj"))
        let german = try #require(Bundle(path: path))
        func text(_ key: String) -> String { german.localizedString(forKey: key, value: "missing", table: nil) }
        #expect(text("New referrer: %@") == "Neuer Verweis: %@")
        #expect(text("Pages not found: %@") == "Seiten nicht gefunden: %@")
        #expect(text("Slow pages: %@") == "Langsame Seiten: %@")
        // Reads right for 1 as well.
        #expect(
            String.localizedStringWithFormat(text("%@ pages not found today, usually %@ a day."), "10", "1")
                == "Heute 10 Seiten nicht gefunden, üblich: 1 pro Tag."
        )
        #expect(
            String.localizedStringWithFormat(text("%@ and %lld more together sent %@ visits today."), "a.ch, b.ch, c.ch", 2, "150")
                == "a.ch, b.ch, c.ch und 2 weitere haben heute zusammen 150 Besuche gebracht."
        )
        for key in [
            "%@ sent %@ visits today.", "%@ together sent %@ visits today.", "%@ pages not found today, usually %@ a day.",
            "Pages took %@ on average yesterday, usually %@.",
        ] {
            #expect(text(key) != "missing" && text(key) != key)
        }
    }

    /// As 1.1 (build 9) wrote its five kinds: no `metric` yet.
    private static let rulesWrittenBy11 = #"[{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E11","kind":{"spike":{"percent":50}},"lastFiredDay":"2025-12-17","profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10","siteID":3},{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E12","kind":{"drop":{"percent":40}},"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10"},{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E13","kind":{"noTraffic":{}},"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10"},{"id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E14","kind":{"record":{}},"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10","siteID":3},{"goalName":"Newsletter","id":"5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E15","kind":{"goalConversions":{"goalID":2}},"profileID":"0B6F0B5E-6C0F-4B53-9E0C-1D3C7C1D2A10","siteID":3}]"#

    @Test func rulesFileWrittenBy11StillDecodes() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        try Data(Self.rulesWrittenBy11.utf8).write(to: rulesFile(container))
        let store = AlertStore(containerURL: container.url)
        func id(_ last: Int) -> UUID { UUID(uuidString: "5E0C2B8A-3C55-4F0B-8F55-6A1B0C9D7E\(last)")! }
        let old = [
            AlertRule(id: id(11), profileID: Self.profileOf10, siteID: 3, kind: .spike(percent: 50), lastFiredDay: "2025-12-17"),
            AlertRule(id: id(12), profileID: Self.profileOf10, siteID: nil, kind: .drop(percent: 40)),
            AlertRule(id: id(13), profileID: Self.profileOf10, siteID: nil, kind: .noTraffic),
            AlertRule(id: id(14), profileID: Self.profileOf10, siteID: 3, kind: .record),
            AlertRule(id: id(15), profileID: Self.profileOf10, siteID: 3, kind: .goalConversions(goalID: 2), goalName: "Newsletter"),
        ]
        #expect(store.loadRules() == old)
        // The five are still written as 1.1 reads them, and the new kinds come back beside them.
        try store.saveRules(old)
        #expect(try String(contentsOf: rulesFile(container), encoding: .utf8) == Self.rulesWrittenBy11)
        let new = [AlertRule.Kind.newReferrer, .notFound, .slowPages].map { AlertRule(profileID: Self.profileOf10, siteID: 3, kind: $0) }
        try store.saveRules(old + new)
        #expect(store.loadRules() == old + new)
        #expect(new.allSatisfy { $0.kind.needsSite && $0.kind.percent == nil && $0.measuredMetric == .visits })
        #expect(old.map(\.kind.needsSite) == [false, false, false, false, true])
        // A state file that is missing, or that can't be read, is a first run.
        #expect(store.loadReferrerState(ruleID: new[0].id) == nil)
        try Data("{}".utf8).write(to: container.url.appendingPathComponent("alert-referrers-\(new[0].id.uuidString).json"))
        #expect(store.loadReferrerState(ruleID: new[0].id) == nil)
    }

    @Test func deletingRuleRemovesItsReferrerState() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let store = AlertStore(containerURL: container.url)
        let (profileID, otherID) = (UUID(), UUID())
        let rules = (0 ..< 3).map { _ in AlertRule(profileID: profileID, siteID: 3, kind: .newReferrer) }
            + [AlertRule(profileID: otherID, siteID: 3, kind: .newReferrer)]
        try store.saveRules(rules)
        let state = ReferrerAlertState(known: ["example.org", "news.ycombinator.com"])
        for rule in rules { try store.saveReferrerState(state, ruleID: rule.id) }
        #expect(store.loadReferrerState(ruleID: rules[0].id) == state)
        let file = container.url.appendingPathComponent("alert-referrers-\(rules[0].id.uuidString).json")
        #expect(FileManager.default.fileExists(atPath: file.path))

        try store.updateRules { $0.removeFirst() }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.loadReferrerState(ruleID: rules[1].id) == state)

        // Another address: what was known there is learnt again. The rules stay.
        store.removeHistory(for: profileID)
        #expect(store.loadReferrerState(ruleID: rules[1].id) == nil)
        #expect(store.loadRules().count == 3)
        try store.saveReferrerState(state, ruleID: rules[2].id)

        // The server is deleted.
        try store.removeAll(for: profileID)
        #expect(store.loadReferrerState(ruleID: rules[2].id) == nil)
        #expect(store.loadReferrerState(ruleID: rules[3].id) == state)
    }
}
