import Foundation
import Testing
import UjelangDesign
@testable import UjelangCore

@Suite("Models, Flexible Decoders & Formatting")
struct ModelsAndFormattingTests {
    @Test func datePresetMappingsMatchSpec() {
        #expect(DatePreset.today.summaryQuery == ("day", "today"))
        #expect(DatePreset.today.sparklineQuery == ("day", "last7"))
        #expect(DatePreset.yesterday.summaryQuery == ("day", "yesterday"))
        #expect(DatePreset.yesterday.sparklineQuery == ("day", "last7"))
        #expect(DatePreset.last7.summaryQuery == ("range", "last7"))
        #expect(DatePreset.last7.sparklineQuery == ("day", "last7"))
        #expect(DatePreset.last30.summaryQuery == ("range", "last30"))
        #expect(DatePreset.last30.sparklineQuery == ("day", "last30"))
        #expect(DatePreset.month.summaryQuery == ("month", "today"))
        #expect(DatePreset.month.sparklineQuery == ("day", "last30"))
        #expect(DatePreset.year.summaryQuery == ("year", "today"))
        #expect(DatePreset.year.sparklineQuery == ("month", "last12"))
    }

    @Test func decodesStringAndIntIDsAndMixedBounceRates() throws {
        let siteJSON = #"[{"idsite":"1","name":"Alpha","main_url":"https://alpha.example"},{"idsite":2,"name":"Beta","main_url":"https://beta.example"}]"#.data(using: .utf8)!
        let sites = try JSONDecoder().decode([MatomoSite].self, from: siteJSON)
        #expect(sites.map(\.id) == [1, 2])
        #expect(sites.map(\.name) == ["Alpha", "Beta"])
        #expect(sites.map(\.mainURL) == ["https://alpha.example", "https://beta.example"])

        let summaryStringPct = #"{"nb_visits":"1284","nb_actions":4901,"avg_time_on_site":222,"bounce_rate":"48%"}"#.data(using: .utf8)!
        let s1 = try JSONDecoder().decode(VisitsSummary.self, from: summaryStringPct)
        #expect(s1.visits == 1284)
        #expect(s1.uniqueVisitors == nil)
        #expect(s1.actions == 4901)
        #expect(s1.avgTimeOnSiteSeconds == 222)
        #expect(s1.bounceRate?.display == "48%")

        let summaryFloatPct = #"{"nb_visits":10,"bounce_rate":48.2}"#.data(using: .utf8)!
        let s2 = try JSONDecoder().decode(VisitsSummary.self, from: summaryFloatPct)
        #expect(s2.bounceRate?.display == "48.2%")

        let summaryEmptyPct = #"{"nb_visits":5,"bounce_rate":""}"#.data(using: .utf8)!
        let s3 = try JSONDecoder().decode(VisitsSummary.self, from: summaryEmptyPct)
        #expect(s3.bounceRate?.display == "n/a")
        #expect(s3.bounceRate?.numericValue == nil)

        let nullPct = try JSONDecoder().decode(FlexiblePercent.self, from: #"null"#.data(using: .utf8)!)
        #expect(nullPct.display == "n/a")
        #expect(nullPct.numericValue == nil)
    }

    @Test func decodesDateSeriesWithPHPEmptyArrayBuckets() throws {
        let seriesJSON = #"{"2026-05-20":{"nb_visits":8},"2026-05-19":[],"2026-05-21":{}}"#.data(using: .utf8)!
        let series = try JSONDecoder().decode(FlexibleDateSeries.self, from: seriesJSON)
        #expect(series.points.map(\.dateKey) == ["2026-05-19", "2026-05-20", "2026-05-21"])
        #expect(series.points.map(\.visits) == [0, 8, 0])

        let emptyTopLevel = try JSONDecoder().decode(FlexibleDateSeries.self, from: #"[]"#.data(using: .utf8)!)
        #expect(emptyTopLevel.points.isEmpty)
    }

    @Test func dateSeriesDecodesAllSummaryMetrics() throws {
        let json = #"""
        {"2026-05-20":{"nb_visits":"120","nb_uniq_visitors":98,"nb_actions":"410","bounce_rate":"45%","avg_time_on_site":"183"},
         "2026-05-21":{"nb_visits":80,"bounce_rate":0.5},
         "2026-05-22":[]}
        """#.data(using: .utf8)!
        let series = try JSONDecoder().decode(FlexibleDateSeries.self, from: json)
        let first = try #require(series.points.first)
        #expect(first.visits == 120)
        #expect(first.uniqueVisitors == 98)
        #expect(first.actions == 410)
        #expect(first.bounceRate == 45)
        #expect(first.avgTimeOnSiteSeconds == 183)
        #expect(series.points[1].uniqueVisitors == nil)
        #expect(series.points[2].visits == 0)
        #expect(series.points[2].actions == nil)

        // Values survive the cache round trip.
        let encoded = try JSONEncoder().encode(series)
        let decoded = try JSONDecoder().decode(FlexibleDateSeries.self, from: encoded)
        #expect(decoded.points.first == first)

        #expect(ChartMetric.bounceRate.value(of: first) == 45)
        #expect(ChartMetric.avgTime.value(of: first) == 183)
        #expect(ChartMetric.available(in: series.points) == ChartMetric.allCases)
        let visitsOnly = [SparklinePoint(dateKey: "2026-05-20", visits: 3)]
        #expect(ChartMetric.available(in: visitsOnly) == [.visits])
    }

    @Test func sparklinePointsFromOldCachesStillDecode() throws {
        let legacy = #"{"id":"2026-05-20","dateKey":"2026-05-20","visits":12}"#.data(using: .utf8)!
        let point = try JSONDecoder().decode(SparklinePoint.self, from: legacy)
        #expect(point.visits == 12)
        #expect(point.uniqueVisitors == nil)
        #expect(point.actions == nil)
        #expect(point.bounceRate == nil)
        #expect(point.avgTimeOnSiteSeconds == nil)
    }

    @Test func chartMetricFormatsValuesPerKind() {
        let en = Locale(identifier: "en_US")
        #expect(ChartMetric.visits.format(1234, locale: en) == "1,234")
        #expect(ChartMetric.bounceRate.format(45.26, locale: en) == "45.3%")
        #expect(ChartMetric.avgTime.format(183, locale: en) == "3m 3s")
        #expect(ChartMetric.visits.isAdditive)
        #expect(!ChartMetric.bounceRate.isAdditive)
        #expect(ChartMetric.bounceRate.value(of: VisitsSummary(visits: 1, bounceRate: FlexiblePercent(40))) == 40)
    }

    @Test func formatsTrendsDurationsFlagsAndDeepLinks() {
        let en = Locale(identifier: "en_US")
        #expect(MetricFormatter.trend(current: 1284, previous: 1142, locale: en) == TrendDelta(direction: .up, formatted: "▲ 12.4%"))
        #expect(MetricFormatter.trend(current: 612, previous: 631, locale: en) == TrendDelta(direction: .down, formatted: "▼ 3.0%"))
        #expect(MetricFormatter.trend(current: 87, previous: 87, locale: en) == TrendDelta(direction: .flat, formatted: "– 0%"))
        #expect(MetricFormatter.trend(current: 5, previous: 0, locale: en) == TrendDelta(direction: .new, formatted: "▲ new"))
        #expect(MetricFormatter.trend(current: 0, previous: 0, locale: en) == TrendDelta(direction: .flat, formatted: "– 0%"))
        #expect(MetricFormatter.duration(seconds: 45, locale: en) == "45s")
        #expect(MetricFormatter.duration(seconds: 222, locale: en) == "3m 42s")
        #expect(MetricFormatter.duration(seconds: 3665, locale: en) == "1h 1m 5s")
        #expect(MetricFormatter.percent(48.2, locale: en) == "48.2%")
        #expect(MetricFormatter.percent(nil, locale: en) == "n/a")
        #expect(MetricFormatter.flagEmoji(countryCode: "ch") == "🇨🇭")
        #expect(MetricFormatter.flagEmoji(countryCode: "xx") == nil)
        #expect(MetricFormatter.flagEmoji(countryCode: "o1") == nil)
        #expect(MetricFormatter.flagEmoji(countryCode: "a1") == nil)
        #expect(MetricFormatter.flagEmoji(countryCode: "a2") == nil)

        let pid = UUID()
        let siteRoute = DeepLinkRoute.site(profileID: pid, siteID: 42)
        #expect(DeepLinkRoute(url: siteRoute.url) == siteRoute)
        let overviewRoute = DeepLinkRoute.overview(profileID: pid)
        #expect(DeepLinkRoute(url: overviewRoute.url) == overviewRoute)
        #expect(DeepLinkRoute(url: URL(string: "https://example.com/overview/\(pid.uuidString)")!) == nil)
        #expect(DeepLinkRoute(url: URL(string: "qumara://site/not-a-uuid/42")!) == nil)
        #expect(DeepLinkRoute(url: URL(string: "qumara://site/\(pid.uuidString)/abc")!) == nil)
        #expect(DeepLinkRoute(url: URL(string: "qumara://unknown/\(pid.uuidString)")!) == nil)
    }

    @Test func decodesMultiSitesRankedRowsAndEffectivePageviewsFallback() throws {
        let multiSiteJSON = #"""
        [
          {"idsite":"3","label":"Alpenblog","main_url":"https://alpenblog.ch","nb_visits":"420","previous_nb_visits":380,"nb_pageviews":"1050","nb_actions":1200}
        ]
        """#.data(using: .utf8)!
        let overviewItems = try JSONDecoder().decode([SiteOverviewItem].self, from: multiSiteJSON)
        #expect(overviewItems.count == 1)
        #expect(overviewItems[0].id == 3)
        #expect(overviewItems[0].visits == 420)
        #expect(overviewItems[0].previousVisits == 380)
        #expect(overviewItems[0].pageviews == 1050)
        #expect(overviewItems[0].actions == 1200)

        let pageJSON = #"[{"label":"/guide","nb_hits":"91","nb_visits":70}]"#.data(using: .utf8)!
        let pages = try JSONDecoder().decode([RankedRow].self, from: pageJSON)
        #expect(pages.first?.label == "/guide")
        #expect(pages.first?.value == 91)

        let countryJSON = #"[{"label":"Switzerland","nb_visits":180,"code":"ch"}]"#.data(using: .utf8)!
        let countries = try JSONDecoder().decode([RankedRow].self, from: countryJSON)
        #expect(countries.first?.value == 180)
        #expect(countries.first?.code == "ch")

        let pid = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let withActions = SiteDashboardSnapshot(
            profileID: pid,
            siteID: 1,
            preset: .today,
            summary: VisitsSummary(visits: 100, actions: 350, pageviews: 250),
            actionsSummary: ActionsSummary(pageviews: 280, uniquePageviews: 210),
            sparkline: [SparklinePoint(id: "2026-05-20", dateKey: "2026-05-20", visits: 100)],
            topPages: pages,
            topReferrers: [],
            topCountries: countries,
            fetchedAt: now
        )
        #expect(withActions.effectivePageviews == ("Pageviews", 280))

        let fallbackSnapshot = SiteDashboardSnapshot(
            profileID: pid,
            siteID: 1,
            preset: .today,
            summary: VisitsSummary(visits: 100, actions: 350, pageviews: nil),
            actionsSummary: nil,
            sparkline: [],
            topPages: [],
            topReferrers: [],
            topCountries: [],
            fetchedAt: now
        )
        #expect(fallbackSnapshot.effectivePageviews == ("Actions", 350))

        let encoded = try JSONEncoder().encode(withActions)
        let decoded = try JSONDecoder().decode(SiteDashboardSnapshot.self, from: encoded)
        #expect(decoded == withActions)
    }

    @Test func flexibleIntRejectsOutOfRangeAndNonFiniteFloatsWithoutTrapping() throws {
        let validDouble = try JSONDecoder().decode(FlexibleInt.self, from: Data("42.9".utf8))
        #expect(validDouble.value == 42)

        let minIntDouble = try JSONDecoder().decode(
            FlexibleInt.self,
            from: Data("-9223372036854775808.0".utf8)
        )
        #expect(minIntDouble.value == Int.min)

        let validStringFloat = try JSONDecoder().decode(FlexibleInt.self, from: Data(#""99.7""#.utf8))
        #expect(validStringFloat.value == 99)

        let invalidPayloads = [
            "9223372036854775808.0",
            "1e30",
            "-1e30",
            #""9223372036854775808.0""#,
            #""1e30""#,
            #""-1e30""#,
            #""NaN""#,
            #""inf""#,
        ]
        for payload in invalidPayloads {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(FlexibleInt.self, from: Data(payload.utf8))
            }
        }
    }

    @Test func overviewAndWidgetPeriodMappingsAndCompactIntegers() {
        #expect(OverviewPeriod.today.matomoQuery == ("day", "today"))
        #expect(OverviewPeriod.yesterday.matomoQuery == ("day", "yesterday"))
        #expect(OverviewPeriod.last7.matomoQuery == ("range", "last7"))
        #expect(OverviewPeriod.last30.matomoQuery == ("range", "last30"))
        #expect(OverviewPeriod.week.matomoQuery == ("week", "today"))
        #expect(OverviewPeriod.month.matomoQuery == ("month", "today"))

        #expect(OverviewPeriod.today.shortLabel == "Today")
        #expect(OverviewPeriod.yesterday.shortLabel == "Yest")
        #expect(OverviewPeriod.last7.shortLabel == "7D")
        #expect(OverviewPeriod.last30.shortLabel == "30D")
        #expect(OverviewPeriod.week.shortLabel == "Wk")
        #expect(OverviewPeriod.month.shortLabel == "Mo")

        #expect(OverviewPeriod.today.kickerLabel == "TODAY")
        #expect(OverviewPeriod.yesterday.kickerLabel == "YESTERDAY")
        #expect(OverviewPeriod.last7.kickerLabel == "LAST 7 DAYS")
        #expect(OverviewPeriod.last30.kickerLabel == "LAST 30 DAYS")
        #expect(OverviewPeriod.week.kickerLabel == "THIS WEEK")
        #expect(OverviewPeriod.month.kickerLabel == "THIS MONTH")

        #expect(OverviewPeriod.today.accessibilityTitle == "Today")
        #expect(OverviewPeriod.yesterday.accessibilityTitle == "Yesterday")
        #expect(OverviewPeriod.last7.accessibilityTitle == "Last 7 Days")
        #expect(OverviewPeriod.last30.accessibilityTitle == "Last 30 Days")
        #expect(OverviewPeriod.week.accessibilityTitle == "This Week")
        #expect(OverviewPeriod.month.accessibilityTitle == "This Month")

        #expect(OverviewPeriod.last7.doubledRangeQuery?.period == "range")
        #expect(OverviewPeriod.last7.doubledRangeQuery?.date == "last14")
        #expect(OverviewPeriod.last30.doubledRangeQuery?.period == "range")
        #expect(OverviewPeriod.last30.doubledRangeQuery?.date == "last60")
        #expect(OverviewPeriod.today.doubledRangeQuery == nil)
        #expect(OverviewPeriod.yesterday.doubledRangeQuery == nil)
        #expect(OverviewPeriod.week.doubledRangeQuery == nil)
        #expect(OverviewPeriod.month.doubledRangeQuery == nil)
        #expect(DatePreset.last7.doubledRangeQuery?.date == "last14")
        #expect(DatePreset.last30.doubledRangeQuery?.date == "last60")
        #expect(DatePreset.today.doubledRangeQuery == nil)
        #expect(DatePreset.month.doubledRangeQuery == nil)

        #expect(WidgetPeriod.day.overviewPeriod == .today)
        #expect(WidgetPeriod.week.overviewPeriod == .week)
        #expect(WidgetPeriod.month.overviewPeriod == .month)

        #expect(WidgetPeriod.day.displayTitle == "1 Day")
        #expect(WidgetPeriod.week.displayTitle == "1 Week")
        #expect(WidgetPeriod.month.displayTitle == "1 Month")

        #expect(WidgetPeriod.day.shortBadge == "1D")
        #expect(WidgetPeriod.week.shortBadge == "1W")
        #expect(WidgetPeriod.month.shortBadge == "1M")

        // Rolling windows (appended; raw values of the original cases are unchanged).
        #expect(WidgetPeriod.allCases.map(\.rawValue) == ["day", "week", "month", "last7", "last30"])
        #expect(WidgetPeriod.last7.overviewPeriod == .last7)
        #expect(WidgetPeriod.last30.overviewPeriod == .last30)
        #expect(WidgetPeriod.last7.displayTitle == "Last 7 Days")
        #expect(WidgetPeriod.last30.displayTitle == "Last 30 Days")
        #expect(WidgetPeriod.last7.shortBadge == "7D")
        #expect(WidgetPeriod.last30.shortBadge == "30D")
        #expect(WidgetPeriod.last7.mediumHeaderLabel == "LAST 7 DAYS")
        #expect(WidgetPeriod.last30.mediumHeaderLabel == "LAST 30 DAYS")

        let en = Locale(identifier: "en_US")
        #expect(MetricFormatter.compactInteger(950, locale: en) == "950")
        #expect(MetricFormatter.compactInteger(1_420, locale: en) == "1,420")
        #expect(MetricFormatter.compactInteger(9_999, locale: en) == "9,999")
        #expect(MetricFormatter.compactInteger(10_000, locale: en) == "10K")
        #expect(MetricFormatter.compactInteger(36_800, locale: en) == "36.8K")
        #expect(MetricFormatter.compactInteger(128_400, locale: en) == "128K")
        #expect(MetricFormatter.compactInteger(1_250_000, locale: en) == "1.2M")
    }

    @Test func formatsNumbersForSwissGerman() {
        let deCH = Locale(identifier: "de_CH")
        #expect(MetricFormatter.integer(12_345, locale: deCH) == "12'345")
        #expect(MetricFormatter.trend(current: 1284, previous: 1142, locale: deCH).formatted == "▲ 12.4%")
        #expect(MetricFormatter.percent(48.2, locale: deCH) == "48.2%")
        #expect(MetricFormatter.duration(seconds: 222, locale: deCH) == "3min 42s")
        #expect(MetricFormatter.compactInteger(1_250_000, locale: deCH) == "1.2\u{00A0}Mio.")

        let deDE = Locale(identifier: "de_DE")
        #expect(MetricFormatter.trend(current: 612, previous: 631, locale: deDE).formatted == "▼ 3,0\u{00A0}%")
        #expect(MetricFormatter.integer(12_345, locale: deDE) == "12.345")
    }

    @Test func rankedRowAcceptsNumericLabel() throws {
        let json = #"[{"label":404,"nb_hits":"7"},{"label":2026.5,"nb_visits":3},{"label":true,"nb_visits":1,"code":49},{"label":"/home","nb_hits":2}]"#
        let rows = try JSONDecoder().decode([RankedRow].self, from: Data(json.utf8))
        #expect(rows.map(\.label) == ["404", "2026.5", "true", "/home"])
        #expect(rows.map(\.value) == [7, 3, 1, 2])
        #expect(rows[2].code == "49")
        #expect(rows[0].id == "404")

        // Round-trips through the cache encoding.
        let encoded = try JSONEncoder().encode(rows)
        #expect(try JSONDecoder().decode([RankedRow].self, from: encoded) == rows)
    }

    @Test func inkMutedMeetsWCAGAAOnCanvasAndSurface() {
        let palette = SwissPalette.self
        for (background, name) in [(palette.canvas, "canvas"), (palette.surface, "surface")] {
            #expect(palette.contrastRatio(palette.inkMuted.light, background.light) >= 4.5, "light \(name)")
            #expect(palette.contrastRatio(palette.inkMuted.dark, background.dark) >= 4.5, "dark \(name)")
        }
        // Sanity: black on white is 21:1, a color on itself 1:1.
        #expect(abs(palette.contrastRatio(0x000000, 0xFFFFFF) - 21) < 0.001)
        #expect(palette.contrastRatio(0x617085, 0x617085) == 1)
    }

    @Test func topSitesWidgetTextsMeetWCAGAA() {
        let palette = SwissPalette.self
        for background in [palette.comparisonTop, palette.comparisonBottom] {
            for (text, name) in [
                (palette.comparisonSecondary, "secondary"), (palette.comparisonGainText, "gain"), (palette.comparisonLossText, "loss"),
            ] {
                #expect(palette.contrastRatio(text.light, background.light) >= 4.5, "light \(name)")
                #expect(palette.contrastRatio(text.dark, background.dark) >= 4.5, "dark \(name)")
            }
        }
    }

    @Test func trendDeltaAccessibilityTextReadsWithoutGlyphs() {
        #expect(MetricFormatter.trend(current: 1124, previous: 1000).accessibilityText == "up 12.4 percent")
        #expect(MetricFormatter.trend(current: 970, previous: 1000).accessibilityText == "down 3.0 percent")
        #expect(MetricFormatter.trend(current: 5, previous: 0).accessibilityText == "new")
        #expect(MetricFormatter.trend(current: 5, previous: 5).accessibilityText == "no change")
        #expect(DatePreset.yesterday.accessibilityTitle == "Yesterday")
        #expect(DatePreset.year.accessibilityTitle == "This Year")
    }

    @Test func coreCatalogShipsGerman() throws {
        let bundle = CoreResources.bundle
        #expect(bundle.localizations.contains("de"))
        let path = try #require(bundle.path(forResource: "de", ofType: "lproj"))
        let german = try #require(Bundle(path: path))
        #expect(german.localizedString(forKey: "Today", value: nil, table: nil) == "Heute")
        #expect(german.localizedString(forKey: "Network error: %@", value: nil, table: nil) == "Netzwerkfehler: %@")
        #expect(
            german.localizedString(forKey: "Plain HTTP is only allowed on your local network or Tailscale. Use HTTPS.", value: nil, table: nil)
                == "Unverschlüsseltes HTTP ist nur im lokalen Netzwerk oder über Tailscale erlaubt. Verwende HTTPS."
        )
    }

    @Test func siteDisplayHost() {
        #expect(MatomoSite(id: 1, name: "A", mainURL: "https://alpenblog.ch/").displayHost == "alpenblog.ch")
        #expect(MatomoSite(id: 1, name: "A", mainURL: "  https://Docs.Example.dev:8443/path ").displayHost == "Docs.Example.dev")
        #expect(MatomoSite(id: 1, name: "A", mainURL: "not a url").displayHost == "not a url")
        #expect(MatomoSite.displayHost(forMainURL: "") == "")
    }
}
