import Foundation

extension DemoDataProvider {
    /// The site's year, made of the same figures as its dashboard: twelve months from January to December, each year
    /// before the running one 13 % lower than the next. In December the running year equals the dashboard's.
    public static func yearInReview(siteID: Int, year: Int, now: Date = Date()) -> YearInReview {
        let site = sites.first { $0.id == siteID } ?? sites[0]
        let today = DayStamp(date: now, calendar: site.calendar)
        let dashboard = dashboardSnapshot(siteID: site.id, preset: .year, now: now)
        let isSoFar = YearInReview.isSoFar(year: year, today: today)

        let begun = year < today.year ? 12 : today.month
        /// The visits of the same months, `yearsBack` years before the running one.
        func months(yearsBack: Int) -> [Int] {
            let factor = (0..<max(0, yearsBack)).reduce(1.0) { value, _ in value * 0.87 }
            return dashboard.sparkline.prefix(begun).map { Int((Double($0.visits) * factor).rounded()) }
        }
        let current = months(yearsBack: today.year - year)
        let visits = current.reduce(0, +)
        let previousVisits = months(yearsBack: today.year - year + 1).reduce(0, +)

        // The lists and totals are the dashboard's year, as large as this one.
        let share = Double(visits) / Double(max(1, dashboard.summary.visits))
        func scaled(_ value: Int) -> Int { Int((Double(value) * share).rounded()) }
        func scaledRows(_ rows: [RankedRow]) -> [RankedRow] {
            rows.map { RankedRow(id: $0.id, label: $0.label, value: scaled($0.value), code: $0.code) }
        }

        let best = current.enumerated().max { $0.element < $1.element } ?? (offset: 0, element: 0)
        let day = DayStamp(year: year, month: best.offset + 1, day: 7 + site.id * 3)
        let devices = breakdownRows(descriptorID: "devices.type", siteID: site.id, range: .preset(.year), now: now)
            .map { YearInReview.DeviceRow(label: $0.label, visits: $0.value) }
        let shop = ecommerceSnapshot(siteID: site.id, range: .preset(.year), now: now)?.summary

        return YearInReview(
            siteID: site.id, year: year, asOf: today, visits: visits, previousVisits: previousVisits,
            pageviews: scaled(dashboard.effectivePageviews.value),
            months: current.map(Optional.some) + [Int?](repeating: nil, count: 12 - begun),
            busiestDay: .init(day: isSoFar ? min(day, today) : day, visits: Int((Double(best.element) * 0.061).rounded())),
            topPages: YearInReview.topRows(from: [scaledRows(dashboard.topPages)]),
            // The demo's referrers are every kind in one list; direct visits have no source.
            topSources: YearInReview.topRows(from: [scaledRows(dashboard.topReferrers.filter { $0.label != "Direct Entry" })]),
            topCountry: scaledRows(dashboard.topCountries).first,
            phoneShare: YearInReview.phoneShare(of: devices),
            orders: shop.map { scaled($0.orders) }, revenue: shop.map { ($0.revenue * share).rounded() },
            yearsWithVisits: YearInReview.offeredYears(today: today), fetchedAt: now
        )
    }
}
