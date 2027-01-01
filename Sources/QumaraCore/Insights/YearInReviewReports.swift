import Foundation

extension MatomoAPIClient {
    private enum YearPart: Hashable, Sendable {
        case sameDaysBefore, pageviews, months, days, pages, websites, searchEngines, socials, assistants, countries, phones, orders
    }

    private enum YearAnswer: Sendable {
        case number(Int?)
        case series([SparklinePoint])
        case rows([RankedRow])
        case devices([YearInReview.DeviceRow])
        case orders(EcommerceSummary)
    }

    /// One calendar year of a site, all visits. The visits of the years are asked for first and alone
    /// (`VisitsSummary.get`): Matomo counts every refused request against the user, so a refused token costs one, and
    /// a year without visits needs nothing more. The other reports load side by side; the first answer that refuses the
    /// token ends them all, and any other failure only leaves its part out.
    /// - Parameter today: in the site's time zone (`MatomoSite.calendar`).
    public func yearInReview(
        profile: ServerProfile, token: String, site: MatomoSite, year: Int, today: DayStamp, now: Date
    ) async throws -> YearInReview {
        let siteID = site.id
        // Up to today, so that the answer also says whether the running year has visits when the one before is shown.
        let years = try await visitsSparkline(
            profile: profile, token: token, siteID: siteID, period: "year", date: "\(year - 1)-01-01,\(today.matomoString)"
        )
        func visits(of year: Int) -> Int {
            years.first { $0.dateKey.prefix(4) == String(year) }?.visits ?? 0
        }
        let yearsWithVisits = years.filter { $0.visits > 0 }.compactMap { Int($0.dateKey.prefix(4)) }.sorted()
        guard visits(of: year) > 0 else {
            return YearInReview(siteID: siteID, year: year, asOf: today, visits: 0, yearsWithVisits: yearsWithVisits, fetchedAt: now)
        }

        let end = min(today, DayStamp(year: year, month: 12, day: 31)).matomoString
        let span = "\(year)-01-01,\(end)"
        let isSoFar = YearInReview.isSoFar(year: year, today: today)

        @Sendable func rows(_ descriptorID: String) async throws -> YearAnswer {
            guard let descriptor = BreakdownCatalog.descriptor(id: descriptorID) else {
                return .rows([])
            }
            // Two more than shown: the row for the rest and an unknown country are left out.
            return .rows(try await breakdown(
                descriptor, profile: profile, token: token, siteID: siteID, period: "year", date: end, limit: YearInReview.rowLimit + 2
            ))
        }

        @Sendable func ask(_ part: YearPart) async throws -> YearAnswer {
            switch part {
            case .sameDaysBefore:
                let last = YearInReview.sameDayAYearBefore(today).matomoString
                return .number(try await visitsSummary(
                    profile: profile, token: token, siteID: siteID, period: "range", date: "\(year - 1)-01-01,\(last)"
                ).visits)
            case .pageviews:
                return .number(try await actionsSummary(
                    profile: profile, token: token, siteID: siteID, period: "year", date: end
                ).pageviews)
            case .months, .days:
                return .series(try await visitsSparkline(
                    profile: profile, token: token, siteID: siteID, period: part == .months ? "month" : "day", date: span
                ))
            case .pages: return try await rows("pages.urls")
            case .websites: return try await rows("referrers.websites")
            case .searchEngines: return try await rows("referrers.search")
            case .socials: return try await rows("referrers.social")
            case .assistants: return try await rows("referrers.ai")
            case .countries: return try await rows("audience.country")
            case .phones:
                return .devices(try await perform(
                    profile: profile, token: token, method: "DevicesDetection.getType",
                    params: ["idSite": String(siteID), "period": "year", "date": end, "filter_limit": "50"]
                ))
            case .orders:
                return .orders(try await perform(
                    profile: profile, token: token, method: "Goals.get",
                    params: ["idSite": String(siteID), "period": "year", "date": end, "idGoal": "ecommerceOrder"]
                ))
            }
        }

        var parts: [YearPart] = [
            .pageviews, .months, .days, .pages, .websites, .searchEngines, .socials, .assistants, .countries, .phones,
        ]
        if isSoFar, visits(of: year - 1) > 0 {
            parts.append(.sameDaysBefore)
        }
        if site.isEcommerce == true {
            parts.append(.orders)
        }

        var answers: [YearPart: YearAnswer] = [:]
        var failures: [any Error] = []
        try await withThrowingTaskGroup(of: (YearPart, Result<YearAnswer, any Error>).self) { group in
            for part in parts {
                group.addTask {
                    (part, try await Self.captured { try await ask(part) })
                }
            }
            for try await (part, result) in group {
                switch result {
                case let .success(answer): answers[part] = answer
                case let .failure(error): failures.append(error)
                }
            }
        }

        func list(_ part: YearPart) -> [RankedRow]? {
            if case let .rows(rows)? = answers[part] { rows } else { nil }
        }
        func number(_ part: YearPart) -> Int? {
            if case let .number(number)? = answers[part] { number } else { nil }
        }
        func series(_ part: YearPart) -> [SparklinePoint] {
            if case let .series(points)? = answers[part] { points } else { [] }
        }

        // Without one of the three the order of the others would be wrong. Only newer servers have the assistants.
        var sources: [RankedRow] = []
        if let websites = list(.websites), let searchEngines = list(.searchEngines), let socials = list(.socials) {
            sources = YearInReview.topRows(from: [websites, searchEngines, socials, list(.assistants) ?? []])
        }
        if sources.isEmpty, !failures.contains(where: { ($0 as? MatomoError)?.stopsFurtherRequests == true }) {
            switch try await Self.captured({ try await rows("referrers.type") }) {
            case let .success(.rows(types)): sources = YearInReview.topRows(from: [types])
            case .success: break
            case let .failure(error): failures.append(error)
            }
        }

        try Task.checkCancellation()
        if failures.contains(where: { $0 is CancellationError }) {
            throw CancellationError()
        }

        var phoneShare: Double?
        if case let .devices(devices)? = answers[.phones] {
            phoneShare = YearInReview.phoneShare(of: devices)
        }
        var orders: EcommerceSummary?
        if case let .orders(summary)? = answers[.orders], summary.orders > 0 {
            orders = summary
        }
        let before: Int? = isSoFar ? number(.sameDaysBefore) : visits(of: year - 1)
        return YearInReview(
            siteID: siteID, year: year, asOf: today, visits: visits(of: year),
            previousVisits: before.flatMap { $0 > 0 ? $0 : nil },
            pageviews: number(.pageviews),
            months: YearInReview.months(from: series(.months), year: year),
            busiestDay: YearInReview.busiestDay(in: series(.days), year: year),
            topPages: YearInReview.topRows(from: [list(.pages) ?? []]),
            topSources: sources,
            topCountry: list(.countries)?.first { !$0.isSummaryRow && $0.value > 0 && $0.code?.lowercased() != "xx" },
            phoneShare: phoneShare, orders: orders?.orders, revenue: orders?.revenue,
            yearsWithVisits: yearsWithVisits,
            hasGaps: failures.contains { !BreakdownCatalog.isUnavailable($0) },
            fetchedAt: now
        )
    }
}
