import Foundation

/// A Matomo site returned by `SitesManager.getSitesWithAtLeastViewAccess`.
public struct MatomoSite: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let name: String
    public let mainURL: String
    /// ISO 4217 code from `SitesManager` (`currency`), used for goal revenue; `nil` when not reported.
    public let currency: String?
    /// The site's time zone as Matomo names it ("Europe/Zurich", "UTC+2"); `nil` when not known.
    public let timezone: String?
    /// Whether the site is a shop (`ecommerce`); `nil` when not known, as in lists written by 1.0 and 1.1.
    public let isEcommerce: Bool?

    public init(
        id: Int, name: String, mainURL: String, currency: String? = nil, timezone: String? = nil, isEcommerce: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.mainURL = mainURL
        self.currency = currency
        self.timezone = timezone
        self.isEcommerce = isEcommerce
    }

    /// `timezone` as a time zone, including Matomo's manual offsets such as "UTC-3.5".
    public var timeZone: TimeZone? {
        guard let timezone else { return nil }
        if timezone.hasPrefix("UTC"), timezone.count > 3 {
            guard let hours = Double(timezone.dropFirst(3)), abs(hours) <= 14 else { return nil }
            return TimeZone(secondsFromGMT: Int((hours * 3600).rounded()))
        }
        return TimeZone(identifier: timezone)
    }

    /// Days as the server counts them for this site; with the device's time zone when the site's is not known. For
    /// comparing when something was loaded.
    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone ?? .current
        return calendar
    }

    /// This site with the currency, time zone and shop flag of `other` where it has none itself. Overview
    /// rows carry none of them, so a list built from them would lose all three.
    public func filled(from other: MatomoSite?) -> MatomoSite {
        guard let other, other.id == id else { return self }
        return MatomoSite(
            id: id, name: name, mainURL: mainURL,
            currency: currency ?? other.currency, timezone: timezone ?? other.timezone,
            isEcommerce: isEcommerce ?? other.isEcommerce
        )
    }

    /// Host of `mainURL` for display ("alpenblog.ch"), or the trimmed `mainURL` when it has no host.
    public var displayHost: String {
        Self.displayHost(forMainURL: mainURL)
    }

    /// Host of a Matomo `main_url` for display, or the trimmed string when it has no host.
    public static func displayHost(forMainURL mainURL: String) -> String {
        let trimmed = mainURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let host = url.host(percentEncoded: false),
              !host.isEmpty
        else {
            return trimmed
        }
        return host
    }

    private enum CodingKeys: String, CodingKey {
        case id = "idsite"
        case name
        case mainURL = "main_url"
        case currency
        case timezone
        case isEcommerce = "ecommerce"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(FlexibleInt.self, forKey: .id).value
        self.name = try container.decode(String.self, forKey: .name)
        self.mainURL = try container.decodeIfPresent(String.self, forKey: .mainURL) ?? ""
        let currency = (try? container.decodeIfPresent(String.self, forKey: .currency))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currency = (currency?.isEmpty ?? true) ? nil : currency
        let timezone = (try? container.decodeIfPresent(String.self, forKey: .timezone))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.timezone = (timezone?.isEmpty ?? true) ? nil : timezone
        self.isEcommerce = switch (try? container.decodeIfPresent(FlexibleString.self, forKey: .isEcommerce))??.value {
        case "1", "true": true
        case "0", "false": false
        default: nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(mainURL, forKey: .mainURL)
        try container.encodeIfPresent(currency, forKey: .currency)
        try container.encodeIfPresent(timezone, forKey: .timezone)
        try container.encodeIfPresent(isEcommerce, forKey: .isEcommerce)
    }
}

extension Sequence<MatomoSite> {
    /// The websites' time zones by site id, as far as the server told them.
    public var timeZonesByID: [Int: TimeZone] {
        Dictionary(compactMap { site in site.timeZone.map { (site.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }
}

/// What a site widget or an alert is about: visits, or the site's total revenue (goals and orders).
public enum SiteMetric: String, Codable, Sendable, CaseIterable {
    case visits
    case revenue
}

/// A single site row returned by `MultiSites.getAll` with `enhanced=1`.
public struct SiteOverviewItem: Codable, Sendable, Identifiable, Hashable {
    public let id: Int
    public let label: String
    public let mainURL: String
    public let visits: Int
    public let previousVisits: Int
    public let pageviews: Int
    public let actions: Int
    /// `false` when the server's answer had no visit count, so `visits` is 0 without anyone saying so.
    public private(set) var reportsVisits: Bool
    /// `false` when the answer had no previous visit count, so `previousVisits` is unknown rather than 0.
    /// That Matomo sends `previous_nb_visits` when asked for an explicit date (the weekly summary's Monday)
    /// is read in its source, not checked on a server.
    public let reportsPreviousVisits: Bool
    /// Revenue of all goals and orders in the site's currency; `nil` when the server didn't say, and in caches
    /// written before 1.2.
    public let revenue: Double?
    /// The visits of the period before up to the point this one has reached (yesterday until the same time of
    /// day, last week until the same weekday and time). `nil` for a period that is over, where `previousVisits`
    /// is already a fair comparison, and in caches written before 1.4.
    public let previousVisitsToDate: Int?

    /// What `visits` is compared with for a change: the period before up to the same point where the period
    /// is still running, else the whole period before.
    public var comparableVisits: Int {
        previousVisitsToDate ?? previousVisits
    }

    public init(
        id: Int,
        label: String,
        mainURL: String,
        visits: Int,
        previousVisits: Int,
        pageviews: Int,
        actions: Int,
        revenue: Double? = nil,
        reportsPreviousVisits: Bool = true,
        previousVisitsToDate: Int? = nil
    ) {
        self.id = id
        self.label = label
        self.mainURL = mainURL
        self.visits = visits
        self.previousVisits = previousVisits
        self.pageviews = pageviews
        self.actions = actions
        self.reportsVisits = true
        self.reportsPreviousVisits = reportsPreviousVisits
        self.revenue = revenue
        self.previousVisitsToDate = previousVisitsToDate
    }

    /// The same row with the period before cut at the point this period has reached.
    public func comparing(withVisitsToDate previousVisitsToDate: Int?) -> SiteOverviewItem {
        var copy = SiteOverviewItem(
            id: id, label: label, mainURL: mainURL, visits: visits, previousVisits: previousVisits, pageviews: pageviews,
            actions: actions, revenue: revenue, reportsPreviousVisits: reportsPreviousVisits,
            previousVisitsToDate: previousVisitsToDate
        )
        copy.reportsVisits = reportsVisits
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id = "idsite"
        case label
        case mainURL = "main_url"
        case visits = "nb_visits"
        case previousVisits = "previous_nb_visits"
        case pageviews = "nb_pageviews"
        case actions = "nb_actions"
        case revenue
        case previousVisitsToDate = "qumara_previous_nb_visits_to_date"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(FlexibleInt.self, forKey: .id).value
        self.label = try container.decode(String.self, forKey: .label)
        self.mainURL = try container.decodeIfPresent(String.self, forKey: .mainURL) ?? ""
        let visits = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .visits))?.value
        self.visits = visits ?? 0
        self.reportsVisits = visits != nil
        let previousVisits = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .previousVisits))?.value
        self.previousVisits = previousVisits ?? 0
        self.reportsPreviousVisits = previousVisits != nil
        self.pageviews = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .pageviews))?.value ?? 0
        self.actions = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .actions))?.value ?? 0
        self.revenue = (try? container.decodeIfPresent(FlexibleDouble.self, forKey: .revenue))??.value
        self.previousVisitsToDate = (try? container.decodeIfPresent(Int.self, forKey: .previousVisitsToDate)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(mainURL, forKey: .mainURL)
        try container.encode(visits, forKey: .visits)
        // Left out when unknown, so that a cache doesn't turn it into 0.
        if reportsPreviousVisits {
            try container.encode(previousVisits, forKey: .previousVisits)
        }
        try container.encode(pageviews, forKey: .pageviews)
        try container.encode(actions, forKey: .actions)
        try container.encodeIfPresent(revenue, forKey: .revenue)
        try container.encodeIfPresent(previousVisitsToDate, forKey: .previousVisitsToDate)
    }
}

/// Core visit metrics returned by `VisitsSummary.get`.
public struct VisitsSummary: Codable, Sendable, Equatable {
    public let visits: Int
    public let uniqueVisitors: Int?
    public let users: Int?
    public let actions: Int?
    public let pageviews: Int?
    public let uniquePageviews: Int?
    public let actionsPerVisit: Double?
    public let avgTimeOnSiteSeconds: Int?
    public let bounceRate: FlexiblePercent?

    public init(
        visits: Int,
        uniqueVisitors: Int? = nil,
        users: Int? = nil,
        actions: Int? = nil,
        pageviews: Int? = nil,
        uniquePageviews: Int? = nil,
        actionsPerVisit: Double? = nil,
        avgTimeOnSiteSeconds: Int? = nil,
        bounceRate: FlexiblePercent? = nil
    ) {
        self.visits = visits
        self.uniqueVisitors = uniqueVisitors
        self.users = users
        self.actions = actions
        self.pageviews = pageviews
        self.uniquePageviews = uniquePageviews
        self.actionsPerVisit = actionsPerVisit
        self.avgTimeOnSiteSeconds = avgTimeOnSiteSeconds
        self.bounceRate = bounceRate
    }

    private enum CodingKeys: String, CodingKey {
        case visits = "nb_visits"
        case uniqueVisitors = "nb_uniq_visitors"
        case users = "nb_users"
        case actions = "nb_actions"
        case pageviews = "nb_pageviews"
        case uniquePageviews = "nb_uniq_pageviews"
        case actionsPerVisit = "nb_actions_per_visit"
        case avgTimeOnSiteSeconds = "avg_time_on_site"
        case bounceRate = "bounce_rate"
    }

    public init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            self.init(visits: 0)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            visits: try container.decodeIfPresent(FlexibleInt.self, forKey: .visits)?.value ?? 0,
            uniqueVisitors: try container.decodeIfPresent(FlexibleInt.self, forKey: .uniqueVisitors)?.value,
            users: try container.decodeIfPresent(FlexibleInt.self, forKey: .users)?.value,
            actions: try container.decodeIfPresent(FlexibleInt.self, forKey: .actions)?.value,
            pageviews: try container.decodeIfPresent(FlexibleInt.self, forKey: .pageviews)?.value,
            uniquePageviews: try container.decodeIfPresent(FlexibleInt.self, forKey: .uniquePageviews)?.value,
            actionsPerVisit: try container.decodeIfPresent(FlexibleDouble.self, forKey: .actionsPerVisit)?.value,
            avgTimeOnSiteSeconds: try container.decodeIfPresent(FlexibleInt.self, forKey: .avgTimeOnSiteSeconds)?.value,
            bounceRate: try container.decodeIfPresent(FlexiblePercent.self, forKey: .bounceRate)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(visits, forKey: .visits)
        try container.encodeIfPresent(uniqueVisitors, forKey: .uniqueVisitors)
        try container.encodeIfPresent(users, forKey: .users)
        try container.encodeIfPresent(actions, forKey: .actions)
        try container.encodeIfPresent(pageviews, forKey: .pageviews)
        try container.encodeIfPresent(uniquePageviews, forKey: .uniquePageviews)
        try container.encodeIfPresent(actionsPerVisit, forKey: .actionsPerVisit)
        try container.encodeIfPresent(avgTimeOnSiteSeconds, forKey: .avgTimeOnSiteSeconds)
        try container.encodeIfPresent(bounceRate, forKey: .bounceRate)
    }
}

/// Pageview totals returned by `Actions.get`.
public struct ActionsSummary: Codable, Sendable, Equatable {
    public let pageviews: Int?
    public let uniquePageviews: Int?

    public init(pageviews: Int? = nil, uniquePageviews: Int? = nil) {
        self.pageviews = pageviews
        self.uniquePageviews = uniquePageviews
    }

    private enum CodingKeys: String, CodingKey {
        case pageviews = "nb_pageviews"
        case uniquePageviews = "nb_uniq_pageviews"
    }

    public init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            self.init(pageviews: nil, uniquePageviews: nil)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pageviews: try container.decodeIfPresent(FlexibleInt.self, forKey: .pageviews)?.value,
            uniquePageviews: try container.decodeIfPresent(FlexibleInt.self, forKey: .uniquePageviews)?.value
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(pageviews, forKey: .pageviews)
        try container.encodeIfPresent(uniquePageviews, forKey: .uniquePageviews)
    }
}

/// A breakdown row for top pages, referrers, or countries.
extension CodingUserInfoKey {
    /// Column a report's rows take their value from (`String`), ahead of the default order.
    static let rankedRowValueColumn = CodingUserInfoKey(rawValue: "rankedRowValueColumn")!
}

/// A coding key for column names known only at run time.
struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { self.stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

public struct RankedRow: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let value: Int
    public let code: String?
    /// The server marked this row as its summary row; see `isSummaryRow`.
    private let isMarkedAsSummary: Bool

    public init(id: String, label: String, value: Int, code: String? = nil) {
        self.init(id: id, label: label, value: value, code: code, isMarkedAsSummary: false)
    }

    private init(id: String, label: String, value: Int, code: String?, isMarkedAsSummary: Bool) {
        self.id = id
        self.label = label
        self.value = value
        self.code = code
        self.isMarkedAsSummary = isMarkedAsSummary
    }

    /// `true` for the row Matomo folds everything beyond its own row cap into: marked by the server, still
    /// carrying its raw label -1, or named "Others" ("Andere" with a German token). In a flattened report a
    /// folder can have one too ("/blog/Others"); a real page of that name has an address as its id.
    public var isSummaryRow: Bool {
        let names = ["Others", "Andere"]
        return isMarkedAsSummary || label == "-1" || names.contains(label)
            || (names.contains { label.hasSuffix("/" + $0) } && !id.contains("://"))
    }

    private enum CodingKeys: String, CodingKey {
        case summaryRow = "issummaryrow"
        case summaryRowMetadata = "is_summary"
        case id
        case label
        case value
        case hits = "nb_hits"
        case events = "nb_events"
        case visits = "nb_visits"
        case code
        case url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let label = try container.decodeIfPresent(FlexibleString.self, forKey: .label)?.value ?? ""
        let code = try container.decodeIfPresent(FlexibleString.self, forKey: .code)?.value
        let url = try container.decodeIfPresent(String.self, forKey: .url)

        let decodedValue: Int
        if let column = decoder.userInfo[.rankedRowValueColumn] as? String,
           let dynamic = try? decoder.container(keyedBy: AnyCodingKey.self),
           let reported = try? dynamic.decodeIfPresent(FlexibleInt.self, forKey: AnyCodingKey(column))?.value
        {
            // The report's own value column (e.g. `entry_nb_visits`), when the request named one.
            decodedValue = reported
        } else if let cached = try container.decodeIfPresent(FlexibleInt.self, forKey: .value)?.value {
            decodedValue = cached
        } else if let hits = try container.decodeIfPresent(FlexibleInt.self, forKey: .hits)?.value {
            decodedValue = hits
        } else if let events = try container.decodeIfPresent(FlexibleInt.self, forKey: .events)?.value {
            decodedValue = events
        } else if let visits = try container.decodeIfPresent(FlexibleInt.self, forKey: .visits)?.value {
            decodedValue = visits
        } else {
            decodedValue = 0
        }

        let explicitID = try container.decodeIfPresent(String.self, forKey: .id)
        let derivedID: String
        if let explicitID {
            derivedID = explicitID
        } else if let url, !url.isEmpty {
            derivedID = url
        } else if let code, !code.isEmpty {
            derivedID = "\(code):\(label)"
        } else {
            derivedID = label
        }

        self.id = derivedID
        self.label = label
        self.value = decodedValue
        self.code = code
        self.isMarkedAsSummary = [CodingKeys.summaryRow, .summaryRowMetadata].contains { key in
            ["true", "1"].contains((try? container.decodeIfPresent(FlexibleString.self, forKey: key))?.value)
        }
    }

    /// Matomo 6 folds rows beyond its cap into one "Others" row, which can share a label with a real row.
    /// A list needs distinct ids, so repeats get a numeric suffix; first occurrences keep theirs.
    public static func withUniqueIDs(_ rows: [RankedRow]) -> [RankedRow] {
        var seen: [String: Int] = [:]
        return rows.map { row in
            let count = seen[row.id, default: 0]
            seen[row.id] = count + 1
            guard count > 0 else {
                return row
            }
            return RankedRow(
                id: "\(row.id)#\(count)", label: row.label, value: row.value, code: row.code,
                isMarkedAsSummary: row.isMarkedAsSummary
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encode(value, forKey: .value)
        try container.encodeIfPresent(code, forKey: .code)
        if isMarkedAsSummary {
            try container.encode(true, forKey: .summaryRow)
        }
    }
}

/// A single data point in a site's visits sparkline series.
public struct SparklinePoint: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let dateKey: String
    public let visits: Int
    /// Further `VisitsSummary.get` metrics of the bucket, for the chart's metric switcher.
    /// `nil` when the server did not report them, and in caches written before these fields existed.
    public let uniqueVisitors: Int?
    public let actions: Int?
    /// Bounce rate in percent (45 means 45 %).
    public let bounceRate: Double?
    public let avgTimeOnSiteSeconds: Int?

    public init(
        id: String,
        dateKey: String,
        visits: Int,
        uniqueVisitors: Int? = nil,
        actions: Int? = nil,
        bounceRate: Double? = nil,
        avgTimeOnSiteSeconds: Int? = nil
    ) {
        self.id = id
        self.dateKey = dateKey
        self.visits = visits
        self.uniqueVisitors = uniqueVisitors
        self.actions = actions
        self.bounceRate = bounceRate
        self.avgTimeOnSiteSeconds = avgTimeOnSiteSeconds
    }

    public init(
        dateKey: String,
        visits: Int,
        uniqueVisitors: Int? = nil,
        actions: Int? = nil,
        bounceRate: Double? = nil,
        avgTimeOnSiteSeconds: Int? = nil
    ) {
        self.init(
            id: dateKey,
            dateKey: dateKey,
            visits: visits,
            uniqueVisitors: uniqueVisitors,
            actions: actions,
            bounceRate: bounceRate,
            avgTimeOnSiteSeconds: avgTimeOnSiteSeconds
        )
    }

    /// The bucket's metrics as a summary (no pageviews: `VisitsSummary.get` series do not carry them).
    public var summary: VisitsSummary {
        VisitsSummary(
            visits: visits,
            uniqueVisitors: uniqueVisitors,
            actions: actions,
            avgTimeOnSiteSeconds: avgTimeOnSiteSeconds,
            bounceRate: bounceRate.map { FlexiblePercent($0) }
        )
    }
}

/// Cached snapshot of the cross-site overview for a profile and period.
public struct OverviewSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let period: OverviewPeriod
    public let sites: [SiteOverviewItem]
    public let fetchedAt: Date

    public init(
        profileID: UUID,
        period: OverviewPeriod,
        sites: [SiteOverviewItem],
        fetchedAt: Date
    ) {
        self.profileID = profileID
        self.period = period
        self.sites = sites
        self.fetchedAt = fetchedAt
    }

    /// `true` when `other` holds the same numbers, ignoring when they were fetched.
    public func hasSameData(as other: OverviewSnapshot?) -> Bool {
        guard let other else {
            return false
        }
        return profileID == other.profileID && period == other.period && sites == other.sites
    }
}

/// Optional parts of a site dashboard that may fail on their own without failing the whole dashboard.
public enum DashboardSection: String, Codable, Sendable, CaseIterable {
    case actions
    case pages
    case referrers
    case countries
}

/// Cached snapshot of a single site's dashboard across KPIs, sparkline, and breakdowns.
public struct SiteDashboardSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    /// What this snapshot covers. Caches written before custom ranges hold only `preset`.
    public let range: DashboardRange
    public let summary: VisitsSummary
    public let actionsSummary: ActionsSummary?
    public let sparkline: [SparklinePoint]
    public let topPages: [RankedRow]
    public let topReferrers: [RankedRow]
    public let topCountries: [RankedRow]
    public let fetchedAt: Date
    /// Sections whose request failed in this fetch (`nil` in caches written before this field existed).
    /// Their rows are empty, or carried over from an earlier cache by `fillingIncompleteSections(from:)`.
    public let incompleteSections: [DashboardSection]?
    /// The comparison window for the hero delta (`nil` when unknown, and in caches written before this field).
    /// Only additive fields are set for rolling ranges; only `visits` for today/yesterday.
    public let previousSummary: VisitsSummary?
    /// The Matomo segment definition these numbers are for; `nil` for all visits (and in older caches).
    public let segment: String?
    /// Annotations in the chart window; `nil` when they could not be loaded (and in older caches).
    public let annotations: [ChartAnnotation]?

    public var preset: DatePreset? {
        range.preset
    }

    public init(
        profileID: UUID,
        siteID: Int,
        range: DashboardRange,
        summary: VisitsSummary,
        actionsSummary: ActionsSummary?,
        sparkline: [SparklinePoint],
        topPages: [RankedRow],
        topReferrers: [RankedRow],
        topCountries: [RankedRow],
        fetchedAt: Date,
        incompleteSections: [DashboardSection]? = nil,
        previousSummary: VisitsSummary? = nil,
        segment: String? = nil,
        annotations: [ChartAnnotation]? = nil
    ) {
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.annotations = annotations
        self.profileID = profileID
        self.siteID = siteID
        self.range = range
        self.summary = summary
        self.actionsSummary = actionsSummary
        self.sparkline = sparkline
        self.topPages = topPages
        self.topReferrers = topReferrers
        self.topCountries = topCountries
        self.fetchedAt = fetchedAt
        self.incompleteSections = (incompleteSections?.isEmpty ?? true) ? nil : incompleteSections
        self.previousSummary = previousSummary
    }

    public init(
        profileID: UUID,
        siteID: Int,
        preset: DatePreset,
        summary: VisitsSummary,
        actionsSummary: ActionsSummary?,
        sparkline: [SparklinePoint],
        topPages: [RankedRow],
        topReferrers: [RankedRow],
        topCountries: [RankedRow],
        fetchedAt: Date,
        incompleteSections: [DashboardSection]? = nil,
        previousSummary: VisitsSummary? = nil
    ) {
        self.init(
            profileID: profileID,
            siteID: siteID,
            range: .preset(preset),
            summary: summary,
            actionsSummary: actionsSummary,
            sparkline: sparkline,
            topPages: topPages,
            topReferrers: topReferrers,
            topCountries: topCountries,
            fetchedAt: fetchedAt,
            incompleteSections: incompleteSections,
            previousSummary: previousSummary
        )
    }

    private enum CodingKeys: String, CodingKey {
        case profileID, siteID, range, preset, summary, actionsSummary, sparkline
        case topPages, topReferrers, topCountries, fetchedAt, incompleteSections, previousSummary, segment, annotations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let range: DashboardRange
        if let stored = try container.decodeIfPresent(DashboardRange.self, forKey: .range) {
            range = stored
        } else {
            range = .preset(try container.decode(DatePreset.self, forKey: .preset))
        }
        self.init(
            profileID: try container.decode(UUID.self, forKey: .profileID),
            siteID: try container.decode(Int.self, forKey: .siteID),
            range: range,
            summary: try container.decode(VisitsSummary.self, forKey: .summary),
            actionsSummary: try container.decodeIfPresent(ActionsSummary.self, forKey: .actionsSummary),
            sparkline: try container.decode([SparklinePoint].self, forKey: .sparkline),
            topPages: try container.decode([RankedRow].self, forKey: .topPages),
            topReferrers: try container.decode([RankedRow].self, forKey: .topReferrers),
            topCountries: try container.decode([RankedRow].self, forKey: .topCountries),
            fetchedAt: try container.decode(Date.self, forKey: .fetchedAt),
            incompleteSections: try container.decodeIfPresent([DashboardSection].self, forKey: .incompleteSections),
            previousSummary: try container.decodeIfPresent(VisitsSummary.self, forKey: .previousSummary),
            segment: try container.decodeIfPresent(String.self, forKey: .segment),
            annotations: try? container.decodeIfPresent([ChartAnnotation].self, forKey: .annotations)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(profileID, forKey: .profileID)
        try container.encode(siteID, forKey: .siteID)
        try container.encode(range, forKey: .range)
        // Keeps preset files readable by builds that predate custom ranges.
        try container.encodeIfPresent(preset, forKey: .preset)
        try container.encode(summary, forKey: .summary)
        try container.encodeIfPresent(actionsSummary, forKey: .actionsSummary)
        try container.encode(sparkline, forKey: .sparkline)
        try container.encode(topPages, forKey: .topPages)
        try container.encode(topReferrers, forKey: .topReferrers)
        try container.encode(topCountries, forKey: .topCountries)
        try container.encode(fetchedAt, forKey: .fetchedAt)
        try container.encodeIfPresent(incompleteSections, forKey: .incompleteSections)
        try container.encodeIfPresent(previousSummary, forKey: .previousSummary)
        try container.encodeIfPresent(segment, forKey: .segment)
        try container.encodeIfPresent(annotations, forKey: .annotations)
    }

    public func isIncomplete(_ section: DashboardSection) -> Bool {
        incompleteSections?.contains(section) ?? false
    }

    /// Copies the rows of failed sections from `cached` (same profile, site and range), so a failed
    /// breakdown request never overwrites good cached rows with an empty list. Sections stay marked
    /// incomplete, so the UI can still tell the rows are not from this fetch.
    public func fillingIncompleteSections(from cached: SiteDashboardSnapshot?) -> SiteDashboardSnapshot {
        guard let cached,
              let incomplete = incompleteSections,
              cached.profileID == profileID,
              cached.siteID == siteID,
              cached.range == range,
              cached.segment == segment
        else {
            return self
        }
        return SiteDashboardSnapshot(
            profileID: profileID,
            siteID: siteID,
            range: range,
            summary: summary,
            actionsSummary: incomplete.contains(.actions) ? (actionsSummary ?? cached.actionsSummary) : actionsSummary,
            sparkline: sparkline,
            topPages: incomplete.contains(.pages) && topPages.isEmpty ? cached.topPages : topPages,
            topReferrers: incomplete.contains(.referrers) && topReferrers.isEmpty ? cached.topReferrers : topReferrers,
            topCountries: incomplete.contains(.countries) && topCountries.isEmpty ? cached.topCountries : topCountries,
            fetchedAt: fetchedAt,
            incompleteSections: incomplete,
            previousSummary: previousSummary,
            segment: segment,
            annotations: annotations ?? cached.annotations
        )
    }

    /// `true` when `other` holds the same numbers, ignoring when they were fetched.
    public func hasSameData(as other: SiteDashboardSnapshot?) -> Bool {
        guard let other else {
            return false
        }
        return profileID == other.profileID
            && siteID == other.siteID
            && range == other.range
            && segment == other.segment
            && annotations == other.annotations
            && summary == other.summary
            && actionsSummary == other.actionsSummary
            && sparkline == other.sparkline
            && topPages == other.topPages
            && topReferrers == other.topReferrers
            && topCountries == other.topCountries
    }

    /// Returns Pageviews from `Actions.get` or `VisitsSummary`, falling back to Actions (`nb_actions`).
    public var effectivePageviews: (label: String, value: Int) {
        if let pageviews = actionsSummary?.pageviews ?? summary.pageviews {
            return (String(localized: "Pageviews", bundle: .module), pageviews)
        }
        return (String(localized: "Actions", bundle: .module), summary.actions ?? 0)
    }
}

/// The widget extension's own cache for one site (`widget-site-<profile>-<site>.json`).
/// Widgets write only this file, never the app's `dashboard-*` snapshots.
public struct WidgetSiteSnapshot: Codable, Sendable, Equatable {
    public let profileID: UUID
    public let siteID: Int
    public let siteName: String
    public let visitsToday: Int
    public let previousVisits: Int?
    public let sparkline: [SparklinePoint]
    /// `nil` means top pages were never fetched for this site (as opposed to an empty list).
    public let topPages: [RankedRow]?
    public let fetchedAt: Date
    /// `nil` when the server didn't say, and in files written before 1.2.
    public let revenueToday: Double?
    /// The same.
    public let pageviewsToday: Int?

    public init(
        profileID: UUID,
        siteID: Int,
        siteName: String,
        visitsToday: Int,
        previousVisits: Int?,
        sparkline: [SparklinePoint],
        topPages: [RankedRow]?,
        fetchedAt: Date,
        revenueToday: Double? = nil,
        pageviewsToday: Int? = nil
    ) {
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.visitsToday = visitsToday
        self.previousVisits = previousVisits
        self.sparkline = sparkline
        self.topPages = topPages
        self.fetchedAt = fetchedAt
        self.revenueToday = revenueToday
        self.pageviewsToday = pageviewsToday
    }
}
