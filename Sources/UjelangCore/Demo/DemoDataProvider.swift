import Foundation

/// Deterministic, offline sample analytics provider for App Review and interactive Demo Mode.
public enum DemoDataProvider: Sendable {
    public static let demoProfileID = UUID(uuidString: "00000000-0000-4000-8000-00000000DE10")!

    public static let demoProfile = ServerProfile(
        id: demoProfileID,
        name: "Demo (Sample Data)",
        baseURL: URL(string: "https://demo.qumara.com")!,
        authStyle: .postBody,
        allowInsecureHTTP: false,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    public static let sites: [MatomoSite] = siteSpecs.map(\.site)

    /// Returns a deterministic cross-site overview snapshot anchored to `now`.
    public static func overviewSnapshot(
        period: OverviewPeriod,
        now: Date = Date()
    ) -> OverviewSnapshot {
        let items = siteSpecs.enumerated().map { index, spec -> (index: Int, item: SiteOverviewItem) in
            let metrics: PeriodCounts
            switch period {
            case .today:
                metrics = spec.today
            case .yesterday:
                metrics = spec.yesterday
            case .last7:
                let visits = spec.dailyVisits30.suffix(7).reduce(0, +)
                let previousVisits = spec.dailyVisits30.dropLast(7).suffix(7).reduce(0, +)
                metrics = scaledCounts(visits: visits, previousVisits: previousVisits, spec: spec)
            case .last30:
                let visits = spec.dailyVisits30.reduce(0, +)
                let previousVisits = spec.monthlyVisits12.dropLast().last
                    ?? Int((Double(visits) * 0.92).rounded())
                metrics = scaledCounts(visits: visits, previousVisits: previousVisits, spec: spec)
            case .week:
                let visits = spec.dailyVisits30.suffix(7).reduce(0, +)
                let previousVisits = spec.dailyVisits30.dropLast(7).suffix(7).reduce(0, +)
                metrics = scaledCounts(visits: visits, previousVisits: previousVisits, spec: spec)
            case .month:
                let visits = spec.monthlyVisits12.last ?? 0
                let previousVisits = spec.monthlyVisits12.dropLast().last ?? 0
                metrics = scaledCounts(visits: visits, previousVisits: previousVisits, spec: spec)
            }
            let item = SiteOverviewItem(
                id: spec.site.id,
                label: spec.site.name,
                mainURL: spec.site.mainURL,
                visits: metrics.visits,
                previousVisits: metrics.previousVisits,
                pageviews: metrics.pageviews,
                actions: metrics.actions,
                revenue: totalRevenue(siteID: spec.site.id, visits: metrics.visits)
            )
            return (index: index, item: item)
        }
        .sorted { lhs, rhs in
            if lhs.item.visits != rhs.item.visits {
                return lhs.item.visits > rhs.item.visits
            }
            return lhs.index < rhs.index
        }
        .map(\.item)

        return OverviewSnapshot(
            profileID: demoProfileID,
            period: period,
            sites: items,
            fetchedAt: now
        )
    }

    /// Fixed "visitors in the last 30 minutes" for the real-time pill in Demo Mode (no polling, no network).
    public static func liveVisitors(siteID: Int) -> Int {
        guard let index = siteSpecs.firstIndex(where: { $0.site.id == siteID }) else {
            return 4
        }
        return [12, 5, 3][index % 3]
    }

    /// The site's countries with their shares of its visits, largest first; the visitor map's "Now" takes the first.
    static func countryShares(siteID: Int) -> [(code: String, weight: Double)] {
        (siteSpecs.first { $0.site.id == siteID }?.topCountries ?? []).map { ($0.code, $0.weight) }
    }

    /// Deterministic dashboard for a preset or a custom range. A custom range gives every calendar day a
    /// fixed value, so the same day reads the same in any range that contains it.
    public static func dashboardSnapshot(
        siteID: Int,
        range: DashboardRange,
        now: Date = Date()
    ) -> SiteDashboardSnapshot {
        guard case let .custom(start, end) = range else {
            return dashboardSnapshot(siteID: siteID, preset: range.preset ?? .today, now: now)
        }
        let spec = siteSpecs.first(where: { $0.site.id == siteID }) ?? siteSpecs[0]
        let dayCount = start.days(to: end) + 1
        let days = (0..<dayCount).map { start.adding(days: $0) }
        // Today and yesterday have the visits their own presets show, so that a range never has fewer than its days.
        let today = DayStamp(date: now)
        let yesterday = today.adding(days: -1)
        func visits(on day: DayStamp) -> Int {
            if day == today { return spec.today.visits }
            if day == yesterday { return spec.yesterday.visits }
            return customDayVisits(spec: spec, day: day)
        }
        let values = days.map { visits(on: $0) }
        let total = values.reduce(0, +)
        let previousEnd = start.adding(days: -1)
        let previousTotal = (0..<dayCount)
            .map { visits(on: previousEnd.adding(days: -$0)) }
            .reduce(0, +)

        let sparkline: [SparklinePoint]
        if dayCount <= DashboardRange.maxDailyBuckets {
            sparkline = zip(days, values).enumerated().map { index, pair in
                demoPoint(key: pair.0.matomoString, visits: pair.1, index: index)
            }
        } else {
            sparkline = stride(from: 0, to: dayCount, by: 7).enumerated().map { index, offset in
                let last = min(offset + 6, dayCount - 1)
                let visits = values[offset...last].reduce(0, +)
                return demoPoint(key: "\(days[offset].matomoString),\(days[last].matomoString)", visits: visits, index: index)
            }
        }

        let current = scaledCounts(visits: total, previousVisits: previousTotal, spec: spec)
        let previous = scaledCounts(visits: previousTotal, spec: spec)
        return makeDashboardSnapshot(
            spec: spec,
            siteID: siteID,
            range: range,
            summaryMetrics: current,
            sparkline: sparkline,
            previousSummary: fullSummary(for: spec, counts: previous),
            now: now
        )
    }

    /// Returns a deterministic per-site dashboard snapshot across all presets anchored to `now`.
    public static func dashboardSnapshot(
        siteID: Int,
        preset: DatePreset,
        now: Date = Date()
    ) -> SiteDashboardSnapshot {
        let spec = siteSpecs.first(where: { $0.site.id == siteID }) ?? siteSpecs[0]
        let summaryMetrics = summaryValues(for: spec, preset: preset)
        let sparkline = buildSparkline(for: spec, preset: preset, now: now)
        return makeDashboardSnapshot(
            spec: spec,
            siteID: siteID,
            range: .preset(preset),
            summaryMetrics: summaryMetrics,
            sparkline: sparkline,
            previousSummary: previousSummary(for: spec, preset: preset, current: summaryMetrics),
            now: now
        )
    }

    private static func fullSummary(for spec: DemoSiteSpec, counts: PeriodCounts) -> VisitsSummary {
        VisitsSummary(
            visits: counts.visits,
            uniqueVisitors: max(1, Int((Double(counts.visits) * spec.uniqueRatio).rounded())),
            users: max(1, Int((Double(counts.visits) * spec.userRatio).rounded())),
            actions: counts.actions,
            pageviews: counts.pageviews,
            uniquePageviews: max(1, Int((Double(counts.pageviews) * 0.81).rounded())),
            actionsPerVisit: spec.actionsPerVisit,
            avgTimeOnSiteSeconds: spec.avgTimeSeconds,
            bounceRate: FlexiblePercent(spec.bounceRate)
        )
    }

    private static func customDayVisits(spec: DemoSiteSpec, day: DayStamp) -> Int {
        let ordinal = DayStamp(year: 2000, month: 1, day: 1).days(to: day)
        let count = spec.dailyVisits30.count
        return spec.dailyVisits30[((ordinal % count) + count) % count]
    }

    private static func makeDashboardSnapshot(
        spec: DemoSiteSpec,
        siteID: Int,
        range: DashboardRange,
        summaryMetrics: PeriodCounts,
        sparkline: [SparklinePoint],
        previousSummary: VisitsSummary?,
        now: Date
    ) -> SiteDashboardSnapshot {

        let summary = VisitsSummary(
            visits: summaryMetrics.visits,
            uniqueVisitors: max(1, Int((Double(summaryMetrics.visits) * spec.uniqueRatio).rounded())),
            users: max(1, Int((Double(summaryMetrics.visits) * spec.userRatio).rounded())),
            actions: summaryMetrics.actions,
            pageviews: summaryMetrics.pageviews,
            uniquePageviews: max(1, Int((Double(summaryMetrics.pageviews) * 0.81).rounded())),
            actionsPerVisit: spec.actionsPerVisit,
            avgTimeOnSiteSeconds: spec.avgTimeSeconds,
            bounceRate: FlexiblePercent(spec.bounceRate)
        )

        let actionsSummary = ActionsSummary(
            pageviews: summaryMetrics.pageviews,
            uniquePageviews: summary.uniquePageviews
        )

        let topPages = spec.topPages.map { row in
            RankedRow(
                // As Matomo's flattened report: the row's id is the page's address.
                id: spec.site.mainURL + row.label,
                label: row.label,
                value: max(1, Int((Double(summaryMetrics.pageviews) * row.weight).rounded()))
            )
        }

        let topReferrers = spec.topReferrers.map { row in
            RankedRow(
                id: row.label,
                label: row.label,
                value: max(1, Int((Double(summaryMetrics.visits) * row.weight).rounded()))
            )
        }

        let topCountries = spec.topCountries.map { row in
            RankedRow(
                id: "\(row.code):\(row.label)",
                label: row.label,
                value: max(1, Int((Double(summaryMetrics.visits) * row.weight).rounded())),
                code: row.code
            )
        }

        return SiteDashboardSnapshot(
            profileID: demoProfileID,
            siteID: siteID,
            range: range,
            summary: summary,
            actionsSummary: actionsSummary,
            sparkline: sparkline,
            topPages: topPages,
            topReferrers: topReferrers,
            topCountries: topCountries,
            fetchedAt: now,
            previousSummary: previousSummary,
            annotations: demoAnnotations(siteID: siteID, sparkline: sparkline)
        )
    }

    /// Two notes in every demo chart: one starred near the end, one earlier, each on a bucket's first day.
    private static func demoAnnotations(siteID: Int, sparkline: [SparklinePoint]) -> [ChartAnnotation] {
        guard sparkline.count >= 4 else {
            return []
        }
        func firstDay(of point: SparklinePoint) -> String {
            let key = String(point.dateKey.split(separator: ",").first ?? "")
            return key.count == 7 ? key + "-01" : key
        }
        let recent = sparkline[sparkline.count - 3]
        let earlier = sparkline[max(0, sparkline.count / 3 - 1)]
        let notes: (String, String) = switch siteID {
        case 1: ("Newsletter sent", "Winter hiking series published")
        case 2: ("v3.0 docs release", "Search index rebuilt")
        default: ("Holiday sale started", "New product photos")
        }
        return [
            ChartAnnotation(dateKey: firstDay(of: earlier), note: notes.1, starred: false),
            ChartAnnotation(dateKey: firstDay(of: recent), note: notes.0, starred: true),
        ]
    }

    /// Mirrors the live comparison: visits for today/yesterday, additive fields for rolling ranges,
    /// the whole previous month or year for month/year.
    private static func previousSummary(
        for spec: DemoSiteSpec,
        preset: DatePreset,
        current: PeriodCounts
    ) -> VisitsSummary? {
        switch preset {
        case .today, .yesterday:
            return VisitsSummary(visits: current.previousVisits)
        case .last7:
            let visits = spec.dailyVisits30.dropLast(7).suffix(7).reduce(0, +)
            let scaled = scaledCounts(visits: visits, spec: spec)
            return VisitsSummary(visits: scaled.visits, actions: scaled.actions, pageviews: scaled.pageviews)
        case .last30:
            let scaled = scaledCounts(visits: current.previousVisits, spec: spec)
            return VisitsSummary(visits: scaled.visits, actions: scaled.actions, pageviews: scaled.pageviews)
        case .month:
            let visits = Int((Double(spec.dailyVisits30.reduce(0, +)) * 1.03).rounded())
            return fullSummary(for: spec, counts: scaledCounts(visits: visits, spec: spec))
        case .year:
            let visits = Int((Double(spec.monthlyVisits12.reduce(0, +)) * 0.87).rounded())
            return fullSummary(for: spec, counts: scaledCounts(visits: visits, spec: spec))
        }
    }

    // MARK: - Private Data Model & Helpers

    private struct PeriodCounts: Sendable {
        let visits: Int
        let previousVisits: Int
        let pageviews: Int
        let actions: Int
    }

    private struct WeightedLabel: Sendable {
        let label: String
        let weight: Double
    }

    private struct WeightedCountry: Sendable {
        let label: String
        let code: String
        let weight: Double
    }

    private struct DemoSiteSpec: Sendable {
        let site: MatomoSite
        let today: PeriodCounts
        let yesterday: PeriodCounts
        let dailyVisits30: [Int]
        let monthlyVisits12: [Int]
        let uniqueRatio: Double
        let userRatio: Double
        let actionsPerVisit: Double
        let avgTimeSeconds: Int
        let bounceRate: Double
        let topPages: [WeightedLabel]
        let topReferrers: [WeightedLabel]
        let topCountries: [WeightedCountry]
    }

    private static let siteSpecs: [DemoSiteSpec] = [
        DemoSiteSpec(
            site: MatomoSite(id: 1, name: "Alpenblog", mainURL: "https://alpenblog.ch", currency: "CHF", isEcommerce: true),
            today: PeriodCounts(visits: 1_420, previousVisits: 1_180, pageviews: 3_690, actions: 4_110),
            yesterday: PeriodCounts(visits: 1_180, previousVisits: 1_090, pageviews: 3_040, actions: 3_420),
            dailyVisits30: [
                980, 1_040, 1_110, 1_290, 1_360, 1_240, 1_080, 1_020, 1_150, 1_210,
                1_330, 1_410, 1_290, 1_120, 1_060, 1_190, 1_260, 1_340, 1_450, 1_310,
                1_140, 1_090, 1_220, 1_280, 1_390, 1_440, 1_320, 1_150, 1_180, 1_420,
            ],
            monthlyVisits12: [
                28_400, 26_900, 31_200, 33_800, 37_500, 42_100,
                48_600, 51_200, 44_300, 38_900, 34_100, 36_800,
            ],
            uniqueRatio: 0.84,
            userRatio: 0.18,
            actionsPerVisit: 2.9,
            avgTimeSeconds: 218,
            bounceRate: 41.6,
            topPages: [
                WeightedLabel(label: "/", weight: 0.28),
                WeightedLabel(label: "/touren/berner-oberland", weight: 0.21),
                WeightedLabel(label: "/huetten/sac-packliste", weight: 0.16),
                WeightedLabel(label: "/wetter/foehn-prognose", weight: 0.11),
                WeightedLabel(label: "/ueber", weight: 0.07),
            ],
            topReferrers: [
                WeightedLabel(label: "Google", weight: 0.44),
                WeightedLabel(label: "Direct Entry", weight: 0.27),
                WeightedLabel(label: "DuckDuckGo", weight: 0.12),
                WeightedLabel(label: "Mastodon", weight: 0.09),
                WeightedLabel(label: "sac-cas.ch", weight: 0.08),
            ],
            topCountries: [
                WeightedCountry(label: "Switzerland", code: "ch", weight: 0.56),
                WeightedCountry(label: "Germany", code: "de", weight: 0.22),
                WeightedCountry(label: "Austria", code: "at", weight: 0.11),
                WeightedCountry(label: "France", code: "fr", weight: 0.06),
                WeightedCountry(label: "United States", code: "us", weight: 0.05),
            ]
        ),
        DemoSiteSpec(
            site: MatomoSite(id: 2, name: "Kestrel Docs", mainURL: "https://kestrel-docs.dev"),
            today: PeriodCounts(visits: 640, previousVisits: 710, pageviews: 1_980, actions: 2_240),
            yesterday: PeriodCounts(visits: 710, previousVisits: 710, pageviews: 2_190, actions: 2_480),
            dailyVisits30: [
                580, 620, 690, 740, 710, 460, 420, 610, 660, 720,
                760, 730, 480, 440, 630, 680, 750, 790, 740, 490,
                450, 640, 700, 740, 780, 730, 510, 470, 710, 640,
            ],
            monthlyVisits12: [
                14_200, 15_100, 16_800, 17_400, 18_900, 19_200,
                18_100, 17_600, 19_800, 21_400, 20_600, 19_500,
            ],
            uniqueRatio: 0.79,
            userRatio: 0.24,
            actionsPerVisit: 3.5,
            avgTimeSeconds: 294,
            bounceRate: 34.2,
            topPages: [
                WeightedLabel(label: "/docs/getting-started", weight: 0.31),
                WeightedLabel(label: "/docs/swift-concurrency", weight: 0.22),
                WeightedLabel(label: "/api/authentication", weight: 0.18),
                WeightedLabel(label: "/guides/testing", weight: 0.14),
                WeightedLabel(label: "/changelog", weight: 0.08),
            ],
            topReferrers: [
                WeightedLabel(label: "Direct Entry", weight: 0.36),
                WeightedLabel(label: "GitHub", weight: 0.28),
                WeightedLabel(label: "Google", weight: 0.21),
                WeightedLabel(label: "DuckDuckGo", weight: 0.09),
                WeightedLabel(label: "swift.org", weight: 0.06),
            ],
            topCountries: [
                WeightedCountry(label: "United States", code: "us", weight: 0.38),
                WeightedCountry(label: "Germany", code: "de", weight: 0.20),
                WeightedCountry(label: "Switzerland", code: "ch", weight: 0.16),
                WeightedCountry(label: "United Kingdom", code: "gb", weight: 0.14),
                WeightedCountry(label: "France", code: "fr", weight: 0.12),
            ]
        ),
        DemoSiteSpec(
            site: MatomoSite(id: 3, name: "Atelier Nord", mainURL: "https://atelier-nord.ch"),
            today: PeriodCounts(visits: 185, previousVisits: 185, pageviews: 520, actions: 610),
            yesterday: PeriodCounts(visits: 185, previousVisits: 210, pageviews: 515, actions: 595),
            dailyVisits30: [
                150, 165, 175, 190, 210, 230, 195, 160, 170, 180,
                195, 215, 240, 200, 165, 175, 185, 205, 220, 235,
                195, 160, 170, 180, 200, 215, 225, 210, 185, 185,
            ],
            monthlyVisits12: [
                4_100, 3_950, 4_400, 4_850, 5_100, 5_400,
                4_900, 4_750, 5_300, 5_800, 6_250, 5_900,
            ],
            uniqueRatio: 0.88,
            userRatio: 0.12,
            actionsPerVisit: 3.3,
            avgTimeSeconds: 182,
            bounceRate: 46.8,
            topPages: [
                WeightedLabel(label: "/", weight: 0.34),
                WeightedLabel(label: "/kollektion/keramik", weight: 0.24),
                WeightedLabel(label: "/werkstatt/zurich", weight: 0.18),
                WeightedLabel(label: "/atelier/termine", weight: 0.13),
                WeightedLabel(label: "/kontakt", weight: 0.11),
            ],
            topReferrers: [
                WeightedLabel(label: "Instagram", weight: 0.38),
                WeightedLabel(label: "Direct Entry", weight: 0.29),
                WeightedLabel(label: "Google", weight: 0.20),
                WeightedLabel(label: "Pinterest", weight: 0.08),
                WeightedLabel(label: "Newsletter", weight: 0.05),
            ],
            topCountries: [
                WeightedCountry(label: "Switzerland", code: "ch", weight: 0.64),
                WeightedCountry(label: "Germany", code: "de", weight: 0.17),
                WeightedCountry(label: "Austria", code: "at", weight: 0.09),
                WeightedCountry(label: "France", code: "fr", weight: 0.06),
                WeightedCountry(label: "United States", code: "us", weight: 0.04),
            ]
        ),
    ]

    private static func summaryValues(for spec: DemoSiteSpec, preset: DatePreset) -> PeriodCounts {
        switch preset {
        case .today:
            return spec.today
        case .yesterday:
            return spec.yesterday
        case .last7:
            let visits = spec.dailyVisits30.suffix(7).reduce(0, +)
            return scaledCounts(visits: visits, spec: spec)
        case .last30:
            let visits = spec.dailyVisits30.reduce(0, +)
            return scaledCounts(visits: visits, spec: spec)
        case .month:
            let visits = Int((Double(spec.dailyVisits30.reduce(0, +)) * 0.88).rounded())
            return scaledCounts(visits: visits, spec: spec)
        case .year:
            let visits = spec.monthlyVisits12.reduce(0, +)
            return scaledCounts(visits: visits, spec: spec)
        }
    }

    private static func scaledCounts(
        visits: Int,
        previousVisits: Int? = nil,
        spec: DemoSiteSpec
    ) -> PeriodCounts {
        let pageviewsRatio = Double(spec.today.pageviews) / Double(max(1, spec.today.visits))
        let actionsRatio = Double(spec.today.actions) / Double(max(1, spec.today.visits))
        return PeriodCounts(
            visits: visits,
            previousVisits: previousVisits ?? Int((Double(visits) * 0.92).rounded()),
            pageviews: Int((Double(visits) * pageviewsRatio).rounded()),
            actions: Int((Double(visits) * actionsRatio).rounded())
        )
    }

    private static func buildSparkline(
        for spec: DemoSiteSpec,
        preset: DatePreset,
        now: Date
    ) -> [SparklinePoint] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        switch preset {
        case .today, .yesterday, .last7:
            let values = Array(spec.dailyVisits30.suffix(7))
            return dateSeries(
                values: values,
                component: .day,
                format: "yyyy-MM-dd",
                anchor: now,
                calendar: calendar
            )
        case .last30, .month:
            return dateSeries(
                values: spec.dailyVisits30,
                component: .day,
                format: "yyyy-MM-dd",
                anchor: now,
                calendar: calendar
            )
        case .year:
            return dateSeries(
                values: spec.monthlyVisits12,
                component: .month,
                format: "yyyy-MM",
                anchor: now,
                calendar: calendar
            )
        }
    }

    private static func dateSeries(
        values: [Int],
        component: Calendar.Component,
        format: String,
        anchor: Date,
        calendar: Calendar
    ) -> [SparklinePoint] {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format

        let total = values.count
        return values.enumerated().map { index, visits in
            let offset = index - (total - 1)
            let pointDate = calendar.date(byAdding: component, value: offset, to: anchor) ?? anchor
            return demoPoint(key: formatter.string(from: pointDate), visits: visits, index: index)
        }
    }

    /// A chart bucket with deterministic companions for the chart's metric switcher.
    private static func demoPoint(key: String, visits: Int, index: Int) -> SparklinePoint {
        SparklinePoint(
            dateKey: key,
            visits: visits,
            uniqueVisitors: Int((Double(visits) * 0.84).rounded()),
            actions: Int((Double(visits) * 2.9).rounded()),
            bounceRate: 36 + Double((index * 7) % 11),
            avgTimeOnSiteSeconds: 180 + (index * 37) % 75
        )
    }
}
