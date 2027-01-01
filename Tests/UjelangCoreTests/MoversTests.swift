import Foundation
import Testing
@testable import UjelangCore

@Suite("What changed: movers")
struct MoversTests {
    private func row(_ label: String, _ value: Int, code: String? = nil) -> RankedRow {
        RankedRow(id: code.map { "\($0):\(label)" } ?? label, label: label, value: value, code: code)
    }

    private func rows(_ json: String) throws -> [RankedRow] {
        RankedRow.withUniqueIDs(try JSONDecoder().decode([RankedRow].self, from: Data(json.utf8)))
    }

    private var december: DashboardRange {
        .custom(start: DayStamp(year: 2026, month: 12, day: 1), end: DayStamp(year: 2026, month: 12, day: 14))
    }

    // MARK: - Calculation

    @Test func moversSubtractCurrentFromDoubledWindow() {
        let result = MoversCalculator.movers(
            current: [row("/pricing", 962), row("/", 400), row("/blog", 100)],
            baseline: .doubled([row("/pricing", 1_612), row("/", 1_000), row("/blog", 200), row("/gone", 80)])
        )
        #expect(result.risers == [Mover(id: "/pricing", label: "/pricing", code: nil, current: 962, previous: 650)])
        #expect(result.risers.first?.change == 312)
        #expect(result.risers.first?.percent == 48)
        // "/" went from 600 to 400; "/gone" had all its hits in the window before; "/blog" did not move.
        #expect(result.fallers.map(\.label) == ["/", "/gone"])
        #expect(result.fallers.map(\.previous) == [600, 80])
        #expect(result.fallers.map(\.current) == [400, 0])
        #expect(result.fallers.last?.percent == -100)
    }

    @Test func moversIgnoreLowVolumeLabels() {
        let result = MoversCalculator.movers(
            current: [row("a", 9), row("b", 10), row("c", 0)],
            baseline: .window([row("a", 1), row("b", 1), row("c", 9), row("d", 10)])
        )
        #expect(result.risers.map(\.label) == ["b"])
        #expect(result.fallers.map(\.label) == ["d"])
        let strict = MoversCalculator.movers(current: [row("b", 10)], baseline: .window([row("z", 5)]), minimumVolume: 11)
        #expect(strict.risers.isEmpty)
    }

    @Test func moversMarkLabelsAbsentFromBaselineAsNew() {
        let window = MoversCalculator.movers(current: [row("new", 40)], baseline: .window([row("old", 5)]))
        #expect(window.risers.map(\.previous) == [0])
        #expect(window.risers.first?.percent == nil)
        // Doubled window: everything happened in the current half.
        let doubled = MoversCalculator.movers(current: [row("new", 40)], baseline: .doubled([row("new", 40)]))
        #expect(doubled.risers.map(\.previous) == [0])
        #expect(doubled.risers.first?.percent == nil)
    }

    @Test func moversRankByAbsoluteChangeAndLimit() {
        let current = [row("tiny", 30), row("big", 5_200), row("mid", 300), row("same", 90), row("b", 60), row("a", 60)]
        let baseline = [row("tiny", 10), row("big", 5_000), row("mid", 200), row("same", 90), row("b", 10), row("a", 10)]
        let up = MoversCalculator.movers(current: current, baseline: .window(baseline))
        // Not by percent; equal changes in label order.
        #expect(up.risers.map(\.label) == ["big", "mid", "a"])
        #expect(up.fallers.isEmpty)
        let down = MoversCalculator.movers(current: baseline, baseline: .window(current), limit: 4)
        #expect(down.fallers.map(\.label) == ["big", "mid", "a", "b"])
    }

    // MARK: - Lists cut at the row limit

    @Test func labelsMissingFromACutBaselineAreUnknownNotNew() {
        let current = [row("a", 100), row("b", 60)]
        let cut = [row("x", 500), row("a", 120)]
        for baseline in [MoversBaseline.doubled(cut), .window(cut)] {
            let result = MoversCalculator.movers(current: current, baseline: baseline, rowLimit: 2)
            #expect(!result.risers.contains { $0.label == "b" })
        }
        // The same list, not cut off: the label really was not there.
        let complete = MoversCalculator.movers(current: current, baseline: .window(cut), rowLimit: 3)
        #expect(complete.risers.map(\.label) == ["b"])
        #expect(complete.risers.map(\.previous) == [0])
    }

    @Test func labelsMissingFromACutCurrentListDidNotFallToZero() {
        let current = [row("a", 100), row("b", 60)]
        let cut = MoversCalculator.movers(current: current, baseline: .window([row("a", 100), row("c", 50)]), rowLimit: 2)
        #expect(cut.fallers.isEmpty)
        let doubledCut = MoversCalculator.movers(current: current, baseline: .doubled([row("a", 200), row("c", 50)]), rowLimit: 2)
        #expect(doubledCut.fallers.isEmpty)
        let complete = MoversCalculator.movers(current: current, baseline: .window([row("a", 100), row("c", 50)]), rowLimit: 3)
        #expect(complete.fallers.map(\.label) == ["c"])
        #expect(complete.fallers.map(\.current) == [0])
    }

    /// The doubled window contains the current one, so a smaller value there says nothing about the one before.
    @Test func doubledValueBelowTheCurrentOneIsUnknownNotZero() {
        let result = MoversCalculator.movers(
            current: [row("less", 50), row("missing", 60), row("equal", 40)],
            baseline: .doubled([row("less", 45), row("equal", 40)])
        )
        #expect(result.risers.map(\.label) == ["equal"], "a doubled value equal to the current one is a true zero before")
        #expect(result.risers.map(\.previous) == [0])
        #expect(result.fallers.isEmpty)
    }

    /// No rows at all is a missing answer (e.g. a segment not archived for that window), not "everything is new".
    @Test func anEmptyBaselineGivesNoMovers() {
        for baseline in [MoversBaseline.window([]), .doubled([])] {
            let result = MoversCalculator.movers(current: [row("a", 50)], baseline: baseline, rowLimit: 100)
            #expect(result.risers.isEmpty)
            #expect(result.fallers.isEmpty)
        }
    }

    // MARK: - Matching

    @Test func summaryRowsAreNeverMoversAndMarkTheListAsCut() throws {
        let current = try rows(#"[{"label":"a","nb_visits":100},{"label":"b","nb_visits":60},{"label":"Others","nb_visits":900}]"#)
        let summaries = [
            #"{"label":"Others","nb_visits":10}"#,
            #"{"label":-1,"nb_visits":10}"#,
            #"{"label":"Autres","nb_visits":10,"issummaryrow":true}"#,
            #"{"label":"Autres","nb_visits":10,"is_summary":"1"}"#,
            #"{"label":"/blog/Others","nb_visits":10}"#,
        ]
        for summary in summaries {
            let baseline = try rows("[{\"label\":\"a\",\"nb_visits\":50},\(summary)]")
            let result = MoversCalculator.movers(current: current, baseline: .window(baseline), rowLimit: 100)
            // "b" may be inside the summary row, so it is not "new".
            #expect(result.risers.map(\.label) == ["a"], "\(summary)")
            #expect(result.fallers.isEmpty, "\(summary)")
        }
        // A real page of that name has an address.
        let page = try rows(#"[{"label":"/blog/Others","nb_visits":40,"url":"https://example.com/blog/Others"}]"#)
        #expect(MoversCalculator.movers(current: page, baseline: .window([row("/", 5)])).risers.map(\.label) == ["/blog/Others"])
    }

    @Test func summaryMarkerSurvivesTheCacheAndUniqueIDs() throws {
        let decoded = try rows(#"[{"label":"Autres","nb_visits":3},{"label":"Autres","nb_visits":9,"issummaryrow":true}]"#)
        #expect(decoded.map(\.isSummaryRow) == [false, true])
        let cached = try JSONDecoder().decode([RankedRow].self, from: JSONEncoder().encode(decoded))
        #expect(cached == decoded)
    }

    @Test func rowsMatchByLabelWhateverTheirIDSuffix() throws {
        // The same label twice: the second row's id ends in "#1" and the order differs between the lists.
        let current = try rows(#"[{"label":"a","nb_visits":60},{"label":"a","nb_visits":40},{"label":"b","nb_visits":20}]"#)
        let baseline = try rows(#"[{"label":"b","nb_visits":50},{"label":"a","nb_visits":30},{"label":"a","nb_visits":20}]"#)
        #expect(current[1].id == "a#1")
        let result = MoversCalculator.movers(current: current, baseline: .window(baseline))
        #expect(result.risers == [Mover(id: "a", label: "a", code: nil, current: 100, previous: 50)])
        #expect(result.fallers.map(\.id) == ["b"])
        // One of the two is behind the cut: the sum would be wrong.
        let cut = MoversCalculator.movers(current: current, baseline: .window(Array(baseline.prefix(2))), rowLimit: 2)
        #expect(!cut.risers.contains { $0.label == "a" })
    }

    @Test func countriesMatchByCode() {
        let result = MoversCalculator.movers(
            current: [row("Türkiye", 90, code: "tr"), row("Schweiz", 50, code: "CH")],
            baseline: .window([row("Turkey", 30, code: "tr"), row("Switzerland", 80, code: "ch")])
        )
        #expect(result.risers == [Mover(id: "tr", label: "Türkiye", code: "tr", current: 90, previous: 30)])
        #expect(result.fallers.map(\.label) == ["Schweiz"])
        #expect(result.fallers.map(\.change) == [-30])
    }

    // MARK: - Ranges

    @Test func moversBaselineQueryOnlyForRollingAndCustomRanges() throws {
        #expect(try #require(DashboardRange.preset(.last7).moversBaselineQuery) == ("range", "last14", true))
        #expect(try #require(DashboardRange.preset(.last30).moversBaselineQuery) == ("range", "last60", true))
        #expect(try #require(december.moversBaselineQuery) == ("range", "2026-11-17,2026-11-30", false))
        for preset in [DatePreset.today, .yesterday, .month, .year] {
            #expect(DashboardRange.preset(preset).moversBaselineQuery == nil)
            #expect(DashboardRange.preset(preset).moversCaption == nil)
        }
        #expect(DashboardRange.preset(.last7).moversCaption?.contains("7") == true)
        #expect(december.moversCaption == december.comparisonCaption)
    }

    @Test func aSingleDayHasNoMovers() {
        let day = DayStamp(year: 2026, month: 12, day: 1)
        let single = DashboardRange.custom(start: day, end: day)
        #expect(single.moversBaselineQuery == nil)
        #expect(single.moversCaption == nil)
        #expect(DemoDataProvider.movers(siteID: 1, range: single) == nil)
        #expect(DashboardRange.custom(start: day, end: day.adding(days: 1)).moversBaselineQuery != nil)
    }

    // MARK: - Text

    @Test func signedNumbersFollowTheLocale() {
        let en = Locale(identifier: "en_US")
        let de = Locale(identifier: "de_DE")
        #expect(MetricFormatter.signedInteger(1_312, locale: en) == "+1,312")
        #expect(MetricFormatter.signedInteger(-312, locale: en) == "-312")
        #expect(MetricFormatter.signedPercent(48, locale: en) == "+48%")
        #expect(MetricFormatter.signedPercent(-33.4, locale: en) == "-33%")
        #expect(MetricFormatter.signedPercent(0.42, locale: en) == "+0.4%")
        #expect(MetricFormatter.signedPercent(48, locale: de) == "+48\u{00A0}%")
        let new = Mover(id: "a", label: "a", code: nil, current: 20, previous: 0)
        #expect(MetricFormatter.moverChange(new) == MetricFormatter.trend(current: 1, previous: 0).accessibilityText)
        let up = Mover(id: "a", label: "a", code: nil, current: 148, previous: 100)
        #expect(MetricFormatter.moverChange(up, locale: en) == "+48%")
    }

    // MARK: - Cache

    @Test func moversCacheChecksRangeAndSegmentAndIsDeletedWithTheProfile() throws {
        let container = makeTempContainer()
        defer { container.cleanup() }
        let cache = SnapshotCache(containerURL: container.url)
        let profileID = UUID()
        func snapshot(_ range: DashboardRange, _ segment: String?, value: Int) -> MoversSnapshot {
            MoversSnapshot(
                profileID: profileID, siteID: 3, range: range, segment: segment,
                sections: ["pages.urls": .init(risers: [Mover(id: "/", label: "/", code: nil, current: value, previous: 0)], fallers: [])],
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        }
        let all = snapshot(.preset(.last7), nil, value: 10)
        let swiss = snapshot(.preset(.last7), "countryCode==ch", value: 11)
        let custom = snapshot(december, "", value: 12)
        for item in [all, swiss, custom] { try cache.saveMovers(item) }

        #expect(cache.loadMovers(profileID: profileID, siteID: 3, range: .preset(.last7)) == all)
        #expect(cache.loadMovers(profileID: profileID, siteID: 3, range: .preset(.last7), segment: "countryCode==ch") == swiss)
        #expect(cache.loadMovers(profileID: profileID, siteID: 3, range: december, segment: "") == custom)
        #expect(cache.loadMovers(profileID: profileID, siteID: 4, range: .preset(.last7)) == nil)
        // Same "custom" slot, other dates.
        let other = DashboardRange.custom(start: DayStamp(year: 2026, month: 11, day: 1), end: DayStamp(year: 2026, month: 11, day: 3))
        #expect(cache.loadMovers(profileID: profileID, siteID: 3, range: other) == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: cache.snapshotsDirectoryURL.path)
        #expect(names.contains("movers-\(profileID.uuidString)-3-last7.json"))
        #expect(names.contains("movers-\(profileID.uuidString)-3-custom.json"))
        #expect(names.count == 3)

        cache.deleteAll(for: profileID)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.snapshotsDirectoryURL.path).isEmpty)
    }

    // MARK: - Demo Mode

    @Test func demoMoversMatchTheDemoRowsOfTheSameRangeAndSegment() throws {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        for site in DemoDataProvider.sites {
            for range in [DashboardRange.preset(.last7), .preset(.last30), december] {
                for segment in [nil, "countryCode==ch"] {
                    let demo = try #require(DemoDataProvider.movers(siteID: site.id, range: range, segment: segment, now: now))
                    #expect(demo == DemoDataProvider.movers(siteID: site.id, range: range, segment: segment, now: now))
                    #expect(demo.range == range)
                    #expect(demo.segment == segment)
                    #expect(Set(demo.sections.keys) == Set(MoversSnapshot.reportIDs))
                    for (id, section) in demo.sections {
                        #expect(!section.risers.isEmpty && !section.fallers.isEmpty, "\(site.name) \(id)")
                        let rows = DemoDataProvider.breakdownRows(descriptorID: id, siteID: site.id, range: range, segment: segment, now: now)
                        for mover in section.risers + section.fallers {
                            #expect(rows.first { $0.label == mover.label }?.value == mover.current)
                        }
                    }
                }
            }
            #expect(DemoDataProvider.movers(siteID: site.id, range: .preset(.today), now: now) == nil)
            let empty = DemoDataProvider.movers(
                siteID: site.id, range: .preset(.last7), segment: "referrerName==newsletter-dezember", now: now
            )
            #expect(empty?.hasMovers == false)
        }
    }
}
