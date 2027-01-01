import Foundation

/// Demo segments (M4.3): each scales the site's numbers by a fixed share; the one marked "not processed"
/// returns nothing, like a segment on a server whose browser archiving is off.
extension DemoDataProvider {
    private static let demoSegments: [(segment: SavedSegment, share: Double)] = [
        (SavedSegment(id: 1, name: "Returning visitors", definition: "visitorType==returning"), 0.38),
        (SavedSegment(id: 2, name: "Smartphones", definition: "deviceType==smartphone"), 0.58),
        (SavedSegment(id: 3, name: "From Switzerland", definition: "countryCode==ch"), 0.61),
        (SavedSegment(id: 4, name: "Newsletter campaign", definition: "referrerName==newsletter-dezember", isPreProcessed: false), 0),
    ]

    public static func savedSegments(siteID: Int) -> [SavedSegment] {
        demoSegments.map(\.segment)
    }

    /// Share of visits in `segment` (1 for all visits; 0.5 for a definition the demo doesn't know).
    public static func segmentShare(_ segment: String?) -> Double {
        guard let segment, !segment.isEmpty else {
            return 1
        }
        return demoSegments.first { $0.segment.definition == segment }?.share ?? 0.5
    }

    public static func dashboardSnapshot(
        siteID: Int,
        range: DashboardRange,
        segment: String?,
        now: Date = Date()
    ) -> SiteDashboardSnapshot {
        let all = dashboardSnapshot(siteID: siteID, range: range, now: now)
        guard let segment, !segment.isEmpty else {
            return all
        }
        let share = segmentShare(segment)
        func scale(_ value: Int) -> Int { Int((Double(value) * share).rounded()) }
        func scale(_ value: Int?) -> Int? { value.map { Int((Double($0) * share).rounded()) } }
        func scaled(_ summary: VisitsSummary) -> VisitsSummary {
            VisitsSummary(
                visits: scale(summary.visits),
                uniqueVisitors: scale(summary.uniqueVisitors),
                users: scale(summary.users),
                actions: scale(summary.actions),
                pageviews: scale(summary.pageviews),
                uniquePageviews: scale(summary.uniquePageviews),
                actionsPerVisit: share > 0 ? summary.actionsPerVisit : nil,
                avgTimeOnSiteSeconds: share > 0 ? summary.avgTimeOnSiteSeconds : nil,
                bounceRate: share > 0 ? summary.bounceRate : nil
            )
        }
        func scaled(_ rows: [RankedRow]) -> [RankedRow] {
            rows.compactMap { row in
                let value = scale(row.value)
                return value > 0 ? RankedRow(id: row.id, label: row.label, value: value, code: row.code) : nil
            }
        }
        return SiteDashboardSnapshot(
            profileID: all.profileID,
            siteID: all.siteID,
            range: all.range,
            summary: scaled(all.summary),
            actionsSummary: all.actionsSummary.map {
                ActionsSummary(pageviews: scale($0.pageviews), uniquePageviews: scale($0.uniquePageviews))
            },
            sparkline: all.sparkline.map { point in
                SparklinePoint(
                    id: point.id,
                    dateKey: point.dateKey,
                    visits: scale(point.visits),
                    uniqueVisitors: scale(point.uniqueVisitors),
                    actions: scale(point.actions),
                    bounceRate: share > 0 ? point.bounceRate : nil,
                    avgTimeOnSiteSeconds: share > 0 ? point.avgTimeOnSiteSeconds : nil
                )
            },
            topPages: scaled(all.topPages),
            topReferrers: scaled(all.topReferrers),
            topCountries: scaled(all.topCountries),
            fetchedAt: all.fetchedAt,
            previousSummary: all.previousSummary.map(scaled),
            segment: segment,
            annotations: all.annotations
        )
    }
}
