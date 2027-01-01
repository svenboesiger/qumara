import Foundation

/// Result of validating Matomo server connectivity and resolved authentication style.
public struct ConnectionTestResult: Sendable, Equatable {
    public let resolvedAuthStyle: AuthStyle
    public let sites: [MatomoSite]

    public init(resolvedAuthStyle: AuthStyle, sites: [MatomoSite]) {
        self.resolvedAuthStyle = resolvedAuthStyle
        self.sites = sites
    }
}

/// Async client for Matomo Analytics API endpoints with redacted error reporting and concurrent dashboard loading.
public struct MatomoAPIClient: Sendable {
    private struct MatomoAPIErrorPayload: Decodable {
        let result: String
        let message: String?
    }

    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionTransport.matomo()) {
        self.transport = transport
    }

    /// Tests connectivity to a Matomo server and discovers accessible sites.
    /// In `.auto` mode, tries `.postBody` first and falls back only to `.header`, never to `.query`.
    public func testConnection(
        baseURL: URL,
        token: String,
        selection: AuthSelection,
        allowInsecureHTTP: Bool
    ) async throws -> ConnectionTestResult {
        let explicitStyle: AuthStyle? = switch selection {
        case .auto: nil
        case .postBody: .postBody
        case .header: .header
        case .query: .query
        }

        if let style = explicitStyle {
            return try await fetchSitesForConnectionTest(
                baseURL: baseURL,
                token: token,
                authStyle: style,
                allowInsecureHTTP: allowInsecureHTTP
            )
        }

        do {
            return try await fetchSitesForConnectionTest(
                baseURL: baseURL,
                token: token,
                authStyle: .postBody,
                allowInsecureHTTP: allowInsecureHTTP
            )
        } catch let firstError as MatomoError where Self.shouldFallbackFromPostBodyToHeader(firstError) {
            // The header retry only counts if it proves the token works: a failure, or an empty site list
            // (what Matomo returns for an anonymous request), reports the original POST error instead.
            let retried: ConnectionTestResult
            do {
                retried = try await fetchSitesForConnectionTest(
                    baseURL: baseURL,
                    token: token,
                    authStyle: .header,
                    allowInsecureHTTP: allowInsecureHTTP
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw firstError
            }
            guard !retried.sites.isEmpty else {
                throw firstError
            }
            return retried
        }
    }

    /// Lists all sites the token can view (`SitesManager.getSitesWithAtLeastViewAccess`).
    public func listSites(profile: ServerProfile, token: String) async throws -> [MatomoSite] {
        try await perform(
            profile: profile,
            token: token,
            method: "SitesManager.getSitesWithAtLeastViewAccess",
            params: [:]
        )
    }

    /// All sites the token can view, busiest first (`MultiSites.getAll`, no row limit). `period` and `date`
    /// are Matomo's own (`day`/`today`, `week`/`2026-12-14`, …). Matomo adds the previous period's visits only
    /// for a single date without "last" or "previous" in it; see `SiteOverviewItem.reportsPreviousVisits`.
    public func sitesOverview(
        profile: ServerProfile, token: String, period: String, date: String
    ) async throws -> [SiteOverviewItem] {
        try await perform(
            profile: profile,
            token: token,
            method: "MultiSites.getAll",
            params: [
                "enhanced": "1",
                "period": period,
                "date": date,
                "filter_sort_column": "nb_visits",
                "filter_sort_order": "desc",
                "filter_limit": "-1",
            ]
        )
    }

    /// Fetches ranked overview metrics across all accessible sites (`sitesOverview`).
    /// For rolling ranges (`last7`, `last30`), also fetches the doubled window (`last14`, `last60`)
    /// concurrently; the prior window is `doubled − current`, so no date is computed on the device.
    ///
    /// Every period but yesterday is still running. With `toDate`, each row also gets the period before up to
    /// the same point (`SiteOverviewItem.previousVisitsToDate`), for a change that doesn't read every morning as
    /// a drop.
    /// - Parameter timeZones: the websites' time zones by site id; a site that is missing counts in the device's.
    public func topSitesOverview(
        profile: ServerProfile,
        token: String,
        period: OverviewPeriod,
        toDate detail: ToDateDetail = .none,
        now: Date = Date(),
        timeZones: [Int: TimeZone] = [:]
    ) async throws -> [SiteOverviewItem] {
        // Only after the overview has answered: a refused token must not be sent more often than needed.
        let items = try await wholePeriodsOverview(profile: profile, token: token, period: period)
        guard !items.isEmpty, detail != .none,
              let toDate = await previousToDate(
                  profile: profile, token: token, period: period, detail: detail, now: now, timeZones: timeZones
              )
        else {
            return items
        }
        return items.map { item in
            // A window asked for on its own stands in for the one Matomo sent, which is the whole period before.
            guard item.reportsVisits else {
                return item
            }
            let progress = DayProgress(now: now, timeZone: timeZones[item.id] ?? toDate.timeZone)
            if let wholeBySiteID = toDate.wholeBySiteID {
                return item.comparing(withVisitsToDate: wholeBySiteID[item.id].map {
                    progress.visitsToDate(
                        whole: $0, days: toDate.days, lastDayHours: toDate.cutsLastDay ? toDate.hoursBySiteID?[item.id] : []
                    )
                })
            }
            guard item.reportsPreviousVisits else {
                return item
            }
            if toDate.isWholePeriodBefore {
                // Week and month without their window: the share of the period that is over, as Matomo's own
                // overview does it.
                let share = min(1, (Double(toDate.days - 1) + (toDate.cutsLastDay ? progress.dayFraction : 1)) / Double(toDate.periodDays))
                return item.comparing(withVisitsToDate: Int((Double(item.previousVisits) * share).rounded()))
            }
            return item.comparing(withVisitsToDate: progress.visitsToDate(
                whole: item.previousVisits, days: toDate.days, lastDayHours: toDate.hoursBySiteID?[item.id]
            ))
        }
    }

    /// What `previousToDate` found: the hours of the comparison window's last day for every site, and the
    /// window's visits where the overview's own answer doesn't hold them (week and month).
    private struct OverviewToDate: Sendable {
        let timeZone: TimeZone
        /// Days in the comparison window, its last day included.
        let days: Int
        /// Days in the whole period before (week and month).
        let periodDays: Int
        let cutsLastDay: Bool
        let hoursBySiteID: [Int: [HourRow]]?
        let wholeBySiteID: [Int: Int]?
        /// `previous_nb_visits` is the whole week or month before, not the window: it is cut by its share.
        let isWholePeriodBefore: Bool
    }

    /// How `topSitesOverview` finds the period before up to the same point.
    public enum ToDateDetail: Sendable {
        /// Not at all: the rows compare with the whole period before.
        case none
        /// From the time of day alone, without a request: half of yesterday by noon. For work in the background.
        case estimated
        /// From the hours of the comparison window's last day: one or two more requests, sent after the overview
        /// has answered. Where they fail, the estimate stands in.
        case exact
    }

    private func previousToDate(
        profile: ServerProfile, token: String, period: OverviewPeriod, detail: ToDateDetail, now: Date,
        timeZones: [Int: TimeZone]
    ) async -> OverviewToDate? {
        // Explicit dates are the same for every site: they are worked out in the time zone most sites are in.
        let timeZone = Dictionary(grouping: timeZones.values, by: \.identifier)
            .max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.value.first ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = DayStamp(date: now, calendar: calendar)

        let window: PreviousToDate
        // Today's counterpart is asked for as "yesterday", which the server reads in each site's own time zone.
        var hoursDate: String?
        var asksForWindow = false
        var periodDays = 1
        switch period {
        case .yesterday:
            return nil
        case .today:
            window = PreviousToDate(period: .day, today: today)
            hoursDate = "yesterday"
        case .last7:
            window = PreviousToDate(period: .rolling(days: 7), today: today)
        case .last30:
            window = PreviousToDate(period: .rolling(days: 30), today: today)
        case .week:
            window = PreviousToDate(period: .week, today: today)
            asksForWindow = true
            periodDays = 7
        case .month:
            window = PreviousToDate(period: .month, today: today)
            asksForWindow = true
            periodDays = window.start.days(to: DayStamp(year: today.year, month: today.month, day: 1))
        }
        guard detail == .exact else {
            // Nothing is asked, and no task is started for it: a background pass has little time.
            return OverviewToDate(
                timeZone: timeZone, days: window.dayCount, periodDays: periodDays, cutsLastDay: window.cutsLastDay,
                hoursBySiteID: nil, wholeBySiteID: nil, isWholePeriodBefore: asksForWindow
            )
        }

        async let hoursTask: [Int: [HourRow]]? = window.cutsLastDay
            ? try? await hoursOfAllSites(profile: profile, token: token, date: hoursDate ?? window.lastDay.matomoString)
            : nil
        async let windowTask: [SiteOverviewItem]? = asksForWindow
            ? try? await perform(
                profile: profile, token: token, method: "MultiSites.getAll",
                params: ["enhanced": "0", "period": "range", "date": window.dateParameter, "filter_limit": "-1"]
            )
            : nil
        let (hours, windowItems) = await (hoursTask, windowTask)
        return OverviewToDate(
            timeZone: timeZone,
            days: window.dayCount,
            periodDays: periodDays,
            cutsLastDay: window.cutsLastDay,
            hoursBySiteID: hours,
            wholeBySiteID: windowItems.map { items in
                Dictionary(items.filter(\.reportsVisits).map { ($0.id, $0.visits) }, uniquingKeysWith: { first, _ in first })
            },
            isWholePeriodBefore: asksForWindow && windowItems == nil
        )
    }

    /// `VisitTime.getVisitInformationPerServerTime` for every site the token can view, `period=day`: the visits
    /// of every hour of `date` ("yesterday" or "yyyy-MM-dd") by site id, each in its website's time zone.
    func hoursOfAllSites(profile: ServerProfile, token: String, date: String) async throws -> [Int: [HourRow]] {
        let answer: HourlyVisitsAnswer = try await perform(
            profile: profile, token: token, method: "VisitTime.getVisitInformationPerServerTime",
            params: ["idSite": "all", "period": "day", "date": date, "hideFutureHoursWhenToday": "0"]
        )
        return Dictionary(answer.days.compactMap { key, rows in Int(key).map { ($0, rows) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The visits of every hour of one day of one site (`date`: "today", "yesterday" or "yyyy-MM-dd"), in its time
    /// zone. Today's hours that are still to come are there with no visits.
    public func hoursOfDay(
        profile: ServerProfile, token: String, siteID: Int, date: String, segment: String? = nil
    ) async throws -> [HourRow] {
        let answer: TodayHoursAnswer = try await perform(
            profile: profile, token: token, method: "VisitTime.getVisitInformationPerServerTime",
            params: Self.reportParams(
                ["hideFutureHoursWhenToday": "0"], siteID: siteID, period: "day", date: date,
                segment: segment
            )
        )
        return answer.rows
    }

    /// The overview with the whole period before as its comparison.
    private func wholePeriodsOverview(
        profile: ServerProfile,
        token: String,
        period: OverviewPeriod
    ) async throws -> [SiteOverviewItem] {
        let query = period.matomoQuery
        guard let doubledQuery = period.doubledRangeQuery else {
            return try await sitesOverview(profile: profile, token: token, period: query.period, date: query.date)
        }

        async let currentTask = sitesOverview(profile: profile, token: token, period: query.period, date: query.date)
        async let doubledTask: [SiteOverviewItem]? = try? await perform(
            profile: profile,
            token: token,
            method: "MultiSites.getAll",
            params: [
                "enhanced": "0",
                "period": doubledQuery.period,
                "date": doubledQuery.date,
                "filter_limit": "-1",
            ]
        )

        let currentItems = try await currentTask
        // Without the doubled window, a previous count of 0 only says that Matomo doesn't compare ranges.
        let doubledItems = await doubledTask ?? []
        let doubledVisitsBySiteID = Dictionary(
            doubledItems.filter(\.reportsVisits).map { ($0.id, $0.visits) },
            uniquingKeysWith: { first, _ in first }
        )

        return currentItems.map { item in
            guard item.previousVisits == 0, item.reportsVisits else { return item }
            // Fewer visits in the doubled window than in its second half: the answers don't fit together.
            let priorVisits = doubledVisitsBySiteID[item.id].flatMap { $0 >= item.visits ? $0 - item.visits : nil }
            return SiteOverviewItem(
                id: item.id,
                label: item.label,
                mainURL: item.mainURL,
                visits: item.visits,
                previousVisits: priorVisits ?? 0,
                pageviews: item.pageviews,
                actions: item.actions,
                revenue: item.revenue,
                reportsPreviousVisits: priorVisits != nil
            )
        }
    }

    /// Fetches aggregate visit KPIs for a single site (`VisitsSummary.get`).
    public func visitsSummary(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String,
        segment: String? = nil
    ) async throws -> VisitsSummary {
        try await perform(
            profile: profile,
            token: token,
            method: "VisitsSummary.get",
            params: [
                "idSite": String(siteID),
                "period": period,
                "date": date,
                "segment": segment ?? "",
            ]
        )
    }

    /// Fetches time-series visit counts for the dashboard sparkline (`VisitsSummary.get`).
    public func visitsSparkline(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String,
        segment: String? = nil
    ) async throws -> [SparklinePoint] {
        let series: FlexibleDateSeries = try await perform(
            profile: profile,
            token: token,
            method: "VisitsSummary.get",
            params: [
                "idSite": String(siteID),
                "period": period,
                "date": date,
                "segment": segment ?? "",
            ]
        )
        return series.points
    }

    /// Fetches pageview totals for a single site (`Actions.get`).
    public func actionsSummary(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String,
        segment: String? = nil
    ) async throws -> ActionsSummary {
        try await perform(
            profile: profile,
            token: token,
            method: "Actions.get",
            params: [
                "idSite": String(siteID),
                "period": period,
                "date": date,
                "segment": segment ?? "",
            ]
        )
    }

    /// Fetches one catalog report, sorted by its own column, top `limit` rows.
    /// `segment` is a Matomo segment definition (`nil`: all visits).
    public func breakdown(
        _ descriptor: BreakdownDescriptor,
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String,
        segment: String? = nil,
        limit: Int = 50
    ) async throws -> [RankedRow] {
        var params = descriptor.extraParams
        params["idSite"] = String(siteID)
        params["period"] = period
        params["date"] = date
        params["filter_sort_column"] = descriptor.sortColumn
        params["filter_sort_order"] = "desc"
        params["filter_limit"] = String(limit)
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        let rows: [RankedRow] = try await perform(
            profile: profile,
            token: token,
            method: descriptor.method,
            params: params,
            valueColumn: descriptor.sortColumn
        )
        return RankedRow.withUniqueIDs(rows)
    }

    /// Top pages sorted by hits (`Actions.getPageUrls`, flattened).
    public func topPages(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil, limit: Int = 50
    ) async throws -> [RankedRow] {
        try await breakdown(Self.descriptor("pages.urls"), profile: profile, token: token, siteID: siteID,
                            period: period, date: date, segment: segment, limit: limit)
    }

    /// Top referring websites sorted by visits (`Referrers.getWebsites`).
    public func topReferrers(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil, limit: Int = 50
    ) async throws -> [RankedRow] {
        try await breakdown(Self.descriptor("referrers.websites"), profile: profile, token: token, siteID: siteID,
                            period: period, date: date, segment: segment, limit: limit)
    }

    /// Top visitor countries sorted by visits (`UserCountry.getCountry`).
    public func topCountries(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil, limit: Int = 50
    ) async throws -> [RankedRow] {
        try await breakdown(Self.descriptor("audience.country"), profile: profile, token: token, siteID: siteID,
                            period: period, date: date, segment: segment, limit: limit)
    }

    private static let labelAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._"
    )

    private static func descriptor(_ id: String) -> BreakdownDescriptor {
        guard let descriptor = BreakdownCatalog.descriptor(id: id) else {
            preconditionFailure("Missing catalog entry \(id)")
        }
        return descriptor
    }

    /// One row's daily values over the last 30 days (`API.getRowEvolution`), in the report's value column.
    /// The label is percent-encoded once more, as Matomo's own pages send it: the server splits a plain one at every
    /// comma ("Zürich, Switzerland") and decodes the parts itself.
    public func rowEvolution(
        _ descriptor: BreakdownDescriptor,
        label: String,
        profile: ServerProfile,
        token: String,
        siteID: Int,
        segment: String? = nil
    ) async throws -> RowEvolution {
        try await perform(
            profile: profile,
            token: token,
            method: "API.getRowEvolution",
            params: [
                "idSite": String(siteID),
                "period": "day",
                "date": "last30",
                "apiModule": descriptor.apiModule,
                "apiAction": descriptor.apiAction,
                "label": label.addingPercentEncoding(withAllowedCharacters: Self.labelAllowed) ?? label,
                "column": descriptor.sortColumn,
                "segment": segment ?? "",
            ],
            valueColumn: descriptor.sortColumn
        )
    }

    // MARK: - Page detail

    /// One page's figures for the period (`Actions.getPageUrl`, `pageUrl`); `nil` when the server returns no row.
    /// Matomo sends no load time here, see `pageLoadTime`.
    public func pageMetrics(
        url: String, profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil
    ) async throws -> PageMetrics? {
        let answer: PageMetricsAnswer = try await perform(
            profile: profile, token: token, method: "Actions.getPageUrl",
            params: Self.reportParams(["pageUrl": url], siteID: siteID, period: period, date: date, segment: segment)
        )
        return answer.metrics
    }

    /// One page's average load time in seconds. Matomo adds load times to the list of pages only, so the page is looked
    /// up among the 500 most viewed (`pageSpeedRows`); `nil` when it isn't there or has no timing data.
    public func pageLoadTime(
        url: String, profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil
    ) async throws -> Double? {
        try await pageSpeedRows(
            profile: profile, token: token, siteID: siteID, period: period, date: date, segment: segment, limit: 500
        ).first { $0.url == url && $0.seconds > 0 }?.seconds
    }

    /// `Actions.getPageUrl`, `period=day`, `date=last30`: the page's `nb_hits` per day in `visits`; a day without a
    /// row is 0.
    public func pageTrend(
        url: String, profile: ServerProfile, token: String, siteID: Int, segment: String? = nil
    ) async throws -> [SparklinePoint] {
        let days: RowEvolution = try await perform(
            profile: profile, token: token, method: "Actions.getPageUrl",
            params: Self.reportParams(["pageUrl": url], siteID: siteID, period: "day", date: "last30", segment: segment),
            valueColumn: "nb_hits"
        )
        return days.points
    }

    /// `Transitions.getTransitionsForAction`, `actionName=<url>`, `actionType=url`, `limitBeforeGrouping=5`.
    public func pageTransitions(
        url: String, profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil
    ) async throws -> PageTransitions {
        try await perform(
            profile: profile, token: token, method: "Transitions.getTransitionsForAction",
            params: Self.reportParams(
                ["actionName": url, "actionType": "url", "limitBeforeGrouping": "5"],
                siteID: siteID, period: period, date: date, segment: segment
            )
        )
    }

    /// `VisitTime.getVisitInformationPerServerTime`, `period=day`, `date=previous<days>`, `hideFutureHoursWhenToday=0`:
    /// the visits of every hour of the last `days` complete days by "yyyy-MM-dd", in the website's time zone.
    public func hourlyVisits(
        profile: ServerProfile, token: String, siteID: Int, days: Int = 28, segment: String? = nil
    ) async throws -> [String: [HourRow]] {
        let answer: HourlyVisitsAnswer = try await perform(
            profile: profile, token: token, method: "VisitTime.getVisitInformationPerServerTime",
            params: Self.reportParams(
                ["hideFutureHoursWhenToday": "0"], siteID: siteID, period: "day", date: "previous\(days)", segment: segment
            )
        )
        return answer.days
    }

    /// `VisitTime.getVisitInformationPerServerTime`, `period=day`, `date=today`, `hideFutureHoursWhenToday=1`: the
    /// visits of every hour of today until now, of all visitors, in the website's time zone. The server decides which
    /// day today is and which hours are over; the hours it leaves out are not filled in.
    public func todayByHour(profile: ServerProfile, token: String, siteID: Int) async throws -> [HourRow] {
        let answer: TodayHoursAnswer = try await perform(
            profile: profile, token: token, method: "VisitTime.getVisitInformationPerServerTime",
            params: Self.reportParams(["hideFutureHoursWhenToday": "1"], siteID: siteID, period: "day", date: "today", segment: nil)
        )
        return answer.rows
    }

    // MARK: - Monthly target

    /// `VisitsSummary.get`, `period=day`, `date=last31`: the visits of each of the last 31 days of all visitors, today
    /// included, oldest first. Enough to cover any month to date; a day without visits is 0.
    public func targetDays(profile: ServerProfile, token: String, siteID: Int) async throws -> [SparklinePoint] {
        try await visitsSparkline(profile: profile, token: token, siteID: siteID, period: "day", date: "last31")
    }

    // MARK: - Page speed

    /// The average load time of the period and its six phases (`PagePerformance.get`).
    public func pageSpeed(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String, segment: String? = nil
    ) async throws -> PageSpeed {
        try await perform(
            profile: profile, token: token, method: "PagePerformance.get",
            params: Self.reportParams([:], siteID: siteID, period: period, date: date, segment: segment)
        )
    }

    /// `PagePerformance.get`, `period=day`, `date=last<days>`: the average load time of each of the last `days` days,
    /// today included, oldest first. A day without timing data has no seconds.
    public func pageSpeedHistory(
        profile: ServerProfile, token: String, siteID: Int, days: Int = 30, segment: String? = nil
    ) async throws -> [PageSpeedDay] {
        let answer: PageSpeedHistoryAnswer = try await perform(
            profile: profile, token: token, method: "PagePerformance.get",
            params: Self.reportParams([:], siteID: siteID, period: "day", date: "last\(days)", segment: segment)
        )
        return answer.days
    }

    /// `Actions.getPageUrls`, `flat=1`, sorted by `nb_hits`: the `limit` most viewed pages with their average load
    /// time, for `PageSpeedRanking.slowest`.
    public func pageSpeedRows(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String, segment: String? = nil,
        limit: Int = 100
    ) async throws -> [PageSpeedRow] {
        let list: PageSpeedRowList = try await perform(
            profile: profile, token: token, method: "Actions.getPageUrls",
            params: Self.reportParams(
                ["flat": "1", "filter_sort_column": "nb_hits", "filter_sort_order": "desc", "filter_limit": String(limit)],
                siteID: siteID, period: period, date: date, segment: segment
            ),
            valueColumn: "nb_hits"
        )
        return list.rows
    }

    private static func reportParams(
        _ page: [String: String], siteID: Int, period: String, date: String, segment: String?
    ) -> [String: String] {
        var params = page
        params["idSite"] = String(siteID)
        params["period"] = period
        params["date"] = date
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        return params
    }

    /// Annotations for the site in the window (`Annotations.getAll`). Unlike the reports, this method can't read
    /// `last7` with a period other than `range`; it wants the last period and their number instead (`today`, `lastN=7`).
    public func annotations(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String
    ) async throws -> [ChartAnnotation] {
        var params = ["idSite": String(siteID), "period": period, "date": date]
        if period != "range", date.hasPrefix("last"), let count = Int(date.dropFirst("last".count)) {
            params["date"] = "today"
            params["lastN"] = String(count)
        }
        let list: ChartAnnotationList = try await perform(
            profile: profile, token: token, method: "Annotations.getAll", params: params
        )
        return list.annotations
    }

    /// Segments saved in Matomo's segment editor that apply to the site (`SegmentEditor.getAll`).
    public func savedSegments(profile: ServerProfile, token: String, siteID: Int) async throws -> [SavedSegment] {
        let list: SavedSegmentList = try await perform(
            profile: profile,
            token: token,
            method: "SegmentEditor.getAll",
            params: ["idSite": String(siteID)]
        )
        return SavedSegment.applicable(list.segments, to: siteID)
    }

    /// The site's goals (`Goals.getGoals`); empty when it has none.
    public func goals(profile: ServerProfile, token: String, siteID: Int) async throws -> [MatomoGoal] {
        let list: MatomoGoalList = try await perform(
            profile: profile,
            token: token,
            method: "Goals.getGoals",
            params: ["idSite": String(siteID)]
        )
        return list.goals
    }

    /// Conversions for one goal, or for all goals when `goalID` is `nil` (`Goals.get`).
    public func goalSummary(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String,
        goalID: Int? = nil,
        segment: String? = nil
    ) async throws -> GoalSummary {
        var params = ["idSite": String(siteID), "period": period, "date": date]
        if let goalID {
            params["idGoal"] = String(goalID)
        }
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        return try await perform(profile: profile, token: token, method: "Goals.get", params: params)
    }

    // MARK: - Ecommerce

    /// Orders and abandoned carts of a shop (`Goals.get`). Orders are required and asked for first; when only
    /// the abandoned carts fail, their two numbers are `nil`.
    public func ecommerceSummary(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String, segment: String? = nil
    ) async throws -> EcommerceSummary {
        func answer(_ goal: String) async throws -> EcommerceSummary {
            var params = ["idSite": String(siteID), "period": period, "date": date, "idGoal": goal]
            if let segment, !segment.isEmpty {
                params["segment"] = segment
            }
            return try await perform(profile: profile, token: token, method: "Goals.get", params: params)
        }
        let orders = try await answer("ecommerceOrder")
        do {
            return orders.withAbandonedCarts(try await answer("ecommerceAbandonedCart"))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return orders.withAbandonedCarts(nil)
        }
    }

    /// Products sold, highest revenue first (`Goals.getItemsName`, `getItemsSku` or `getItemsCategory`).
    public func products(
        _ dimension: ProductDimension, profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil, limit: Int = 50
    ) async throws -> [ProductRow] {
        var params = [
            "idSite": String(siteID), "period": period, "date": date,
            "filter_sort_column": "revenue", "filter_sort_order": "desc", "filter_limit": String(limit),
        ]
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        let rows: [ProductRow] = try await perform(
            profile: profile, token: token, method: dimension.method, params: params
        )
        return ProductRow.withUniqueIDs(rows)
    }

    // MARK: - Alerts

    /// Daily visits for alerts (`VisitsSummary.get`). Unlike `visitsSparkline`, a day whose visit count
    /// is missing or unreadable is left out instead of counting as 0; `[]` is a day without visits.
    func alertHistory(profile: ServerProfile, token: String, siteID: Int, days: Int) async throws -> [SparklinePoint] {
        let series: AlertVisitsSeries = try await perform(
            profile: profile, token: token, method: "VisitsSummary.get",
            params: ["idSite": String(siteID), "period": "day", "date": "last\(days)"]
        )
        return series.points
    }

    /// Daily revenue of all goals and orders for alerts (`Goals.get` without `idGoal`), in whole currency units as
    /// the points' `visits`. A day whose revenue is missing or unreadable is left out; `[]` is a day without any.
    func alertRevenueHistory(profile: ServerProfile, token: String, siteID: Int, days: Int) async throws -> [SparklinePoint] {
        let series: AlertRevenueSeries = try await perform(
            profile: profile, token: token, method: "Goals.get",
            params: ["idSite": String(siteID), "period": "day", "date": "last\(days)"]
        )
        return series.points
    }

    /// Today's conversions for alerts (`Goals.get`). Unlike `goalSummary`, an answer without a readable
    /// count is an error instead of 0; `[]` is a day without conversions.
    func alertConversions(profile: ServerProfile, token: String, siteID: Int, goalID: Int?) async throws -> Int {
        var params = ["idSite": String(siteID), "period": "day", "date": "today"]
        if let goalID {
            params["idGoal"] = String(goalID)
        }
        let answer: AlertConversions = try await perform(profile: profile, token: token, method: "Goals.get", params: params)
        return answer.count
    }

    /// Referring websites for the new-referrer alert (`Referrers.getWebsites`), most visits first, without the row
    /// that stands for everything beyond the limit. A failed request is an error, never an empty list.
    func alertReferrers(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String, limit: Int
    ) async throws -> [RankedRow] {
        try await topReferrers(profile: profile, token: token, siteID: siteID, period: period, date: date, limit: limit)
            .filter { !$0.isSummaryRow }
    }

    /// Views of the 404 page on each of the last `days` days, today included, oldest first, as the points' `visits`
    /// (`Actions.getPageTitles`, filtered to the titles "404/URL = …" of Matomo's guide to 404 tracking, or to the folder
    /// "404" on a server that groups titles at the slash). A site that doesn't track them that way has 0 every day.
    func alertNotFoundHistory(profile: ServerProfile, token: String, siteID: Int, days: Int = 15) async throws -> [SparklinePoint] {
        let series: AlertNotFoundSeries = try await perform(
            profile: profile, token: token, method: "Actions.getPageTitles",
            params: ["idSite": String(siteID), "period": "day", "date": "last\(days)", "filter_pattern": #"^\s*404(/|$)"#, "filter_limit": "-1"]
        )
        return series.points
    }

    /// Activity in the last `lastMinutes` minutes (`Live.getCounters`). Throws when the Live plugin is
    /// disabled or the token may not read visitor logs; callers hide the feature then.
    public func liveCounters(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        lastMinutes: Int = 30,
        segment: String? = nil
    ) async throws -> LiveCounters {
        let rows: [LiveCounters] = try await perform(
            profile: profile,
            token: token,
            method: "Live.getCounters",
            params: [
                "idSite": String(siteID),
                "lastMinutes": String(lastMinutes),
                "segment": segment ?? "",
            ]
        )
        return rows.first ?? LiveCounters(visits: 0, actions: 0, visitors: 0)
    }

    /// Visits of the period, newest first, with their actions (`Live.getLastVisitsDetails`), and the number of visits
    /// the server sent, for paging. Errors carry no server text, which could echo the visitor filter or a visit (see
    /// `VisitLogPrivacy`).
    public func visitLogPage(
        profile: ServerProfile, token: String, siteID: Int, period: String, date: String,
        segment: String? = nil, limit: Int = 25, offset: Int = 0
    ) async throws -> VisitLogPage {
        var params = [
            "idSite": String(siteID),
            "period": period,
            "date": date,
            "filter_limit": String(limit),
            "filter_offset": String(offset),
            "doNotFetchActions": "0",
        ]
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        do {
            return try await perform(
                profile: profile, token: token, method: "Live.getLastVisitsDetails", params: params
            )
        } catch let error as MatomoError {
            throw VisitLogPrivacy.sanitized(error)
        }
    }

    /// Loads a full site dashboard concurrently.
    /// `visitsSummary` and `visitsSparkline` are required; `actionsSummary` and breakdown lists degrade gracefully on error,
    /// except when the token is refused.
    public func fetchSiteDashboard(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        preset: DatePreset
    ) async throws -> SiteDashboardSnapshot {
        try await fetchSiteDashboard(profile: profile, token: token, siteID: siteID, range: .preset(preset))
    }

    /// Loads a full site dashboard for a preset or custom range, with the comparison window filled for
    /// every range. Breakdown lists use the same `(period, date)` as the summary. The first answer that
    /// refuses the token ends the load, because Matomo counts every refused request against the user.
    ///
    /// A range that includes today is compared with the window before only up to the same point: the hours of
    /// that window's last day are asked for, too (`DayProgress.summaryToDate`).
    /// - Parameter summaryFirst: asks for the visits alone before the rest, for a token that was refused the last time.
    /// - Parameter timeZone: the website's time zone, for today's date and the time of day there.
    public func fetchSiteDashboard(
        profile: ServerProfile,
        token: String,
        siteID: Int,
        range: DashboardRange,
        segment: String? = nil,
        summaryFirst: Bool = false,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) async throws -> SiteDashboardSnapshot {
        let segment = (segment?.isEmpty ?? true) ? nil : segment
        let summaryQuery = range.summaryQuery
        let sparklineQuery = range.sparklineQuery
        let comparison = range.comparison
        var siteCalendar = Calendar(identifier: .gregorian)
        siteCalendar.timeZone = timeZone
        let toDate = range.previousToDate(today: DayStamp(date: now, calendar: siteCalendar))
        let progress = DayProgress(now: now, timeZone: timeZone)

        @Sendable func askForSummary() async throws -> VisitsSummary {
            try await visitsSummary(
                profile: profile, token: token, siteID: siteID,
                period: summaryQuery.period, date: summaryQuery.date, segment: segment
            )
        }

        var summary = summaryFirst ? try await askForSummary() : nil
        var sparkline: [SparklinePoint]?
        var actions: Result<ActionsSummary, Error> = .failure(CancellationError())
        var pages: Result<[RankedRow], Error> = .failure(CancellationError())
        var referrers: Result<[RankedRow], Error> = .failure(CancellationError())
        var countries: Result<[RankedRow], Error> = .failure(CancellationError())
        var comparisonResult: Result<ComparisonData?, Error> = .failure(CancellationError())
        var annotationsResult: Result<[ChartAnnotation], Error> = .failure(CancellationError())
        var lastDayHours: Result<[HourRow], Error>?

        try await withThrowingTaskGroup(of: DashboardPart.self) { group in
            if summary == nil {
                group.addTask { .summary(try await askForSummary()) }
            }
            group.addTask {
                let points = try await visitsSparkline(
                    profile: profile, token: token, siteID: siteID,
                    period: sparklineQuery.period, date: sparklineQuery.date, segment: segment
                )
                // The hours follow the chart in the same task: were they a request of their own beside the
                // others, a refused token would be sent once more.
                guard let toDate, toDate.cutsLastDay else {
                    return .sparkline(points, lastDayHours: nil)
                }
                return .sparkline(points, lastDayHours: try await Self.captured {
                    try await hoursOfDay(
                        profile: profile, token: token, siteID: siteID,
                        date: range.preset == .today ? "yesterday" : toDate.lastDay.matomoString, segment: segment
                    )
                })
            }
            group.addTask {
                .comparison(try await Self.captured { () async throws -> ComparisonData? in
                    switch comparison {
                    case .dayBefore:
                        return nil
                    case let .doubledRange(period, date):
                        return .doubled(try await visitsSummary(
                            profile: profile, token: token, siteID: siteID, period: period, date: date, segment: segment
                        ))
                    case let .firstBucket(period, date):
                        guard let toDate else {
                            return .series(try await visitsSparkline(
                                profile: profile, token: token, siteID: siteID, period: period, date: date, segment: segment
                            ))
                        }
                        // The month or year before up to today's counterpart, from the archives of whole months
                        // and days: a range over them would have to be put together by the server first.
                        let lastMonth = DayStamp(year: toDate.lastDay.year, month: toDate.lastDay.month, day: 1)
                        let days = try await visitsSparkline(
                            profile: profile, token: token, siteID: siteID, period: "day",
                            date: "\(max(toDate.start, lastMonth).matomoString),\(toDate.lastDay.matomoString)", segment: segment
                        )
                        let months: [SparklinePoint] = toDate.start < lastMonth
                            ? try await visitsSparkline(
                                profile: profile, token: token, siteID: siteID, period: "month",
                                date: "\(toDate.start.matomoString),\(lastMonth.adding(days: -1).matomoString)", segment: segment
                            )
                            : []
                        return .parts(months + days)
                    case let .range(period, date):
                        return .summary(try await visitsSummary(
                            profile: profile, token: token, siteID: siteID, period: period, date: date, segment: segment
                        ))
                    }
                })
            }
            group.addTask {
                .actions(try await Self.captured {
                    try await actionsSummary(
                        profile: profile, token: token, siteID: siteID,
                        period: summaryQuery.period, date: summaryQuery.date, segment: segment
                    )
                })
            }
            group.addTask {
                .pages(try await Self.captured {
                    try await topPages(
                        profile: profile, token: token, siteID: siteID,
                        period: summaryQuery.period, date: summaryQuery.date, segment: segment
                    )
                })
            }
            group.addTask {
                .referrers(try await Self.captured {
                    try await topReferrers(
                        profile: profile, token: token, siteID: siteID,
                        period: summaryQuery.period, date: summaryQuery.date, segment: segment
                    )
                })
            }
            // Annotations are per site, never segmented; a failure only leaves the chart without notes.
            group.addTask {
                .annotations(try await Self.captured {
                    try await annotations(
                        profile: profile, token: token, siteID: siteID, period: sparklineQuery.period, date: sparklineQuery.date
                    )
                })
            }
            group.addTask {
                .countries(try await Self.captured {
                    try await topCountries(
                        profile: profile, token: token, siteID: siteID,
                        period: summaryQuery.period, date: summaryQuery.date, segment: segment
                    )
                })
            }
            // The first error that reaches this loop ends it, which cancels the requests still open.
            for try await part in group {
                switch part {
                case let .summary(value): summary = value
                case let .sparkline(value, hours):
                    sparkline = value
                    lastDayHours = hours
                case let .comparison(value): comparisonResult = value
                case let .actions(value): actions = value
                case let .pages(value): pages = value
                case let .referrers(value): referrers = value
                case let .countries(value): countries = value
                case let .annotations(value): annotationsResult = value
                }
            }
        }
        guard let summary, let sparkline else {
            throw CancellationError()
        }

        try Task.checkCancellation()
        for result in [
            actions.map { _ in () },
            pages.map { _ in () },
            referrers.map { _ in () },
            countries.map { _ in () },
            comparisonResult.map { _ in () },
            annotationsResult.map { _ in () },
            lastDayHours?.map { _ in () } ?? .success(()),
        ] {
            if case let .failure(error) = result, error is CancellationError {
                throw error
            }
        }

        var incomplete: [DashboardSection] = []
        if case .failure = actions { incomplete.append(.actions) }
        if case .failure = pages { incomplete.append(.pages) }
        if case .failure = referrers { incomplete.append(.referrers) }
        if case .failure = countries { incomplete.append(.countries) }

        return SiteDashboardSnapshot(
            profileID: profile.id,
            siteID: siteID,
            range: range,
            summary: summary,
            actionsSummary: try? actions.get(),
            sparkline: sparkline,
            topPages: (try? pages.get()) ?? [],
            topReferrers: (try? referrers.get()) ?? [],
            topCountries: (try? countries.get()) ?? [],
            fetchedAt: Date(),
            incompleteSections: incomplete,
            previousSummary: Self.previousSummary(
                range: range,
                current: summary,
                sparkline: sparkline,
                comparison: (try? comparisonResult.get()) ?? nil
            ).map { previous in
                guard let toDate else { return previous }
                return progress.summaryToDate(
                    previous, days: toDate.dayCount, lastDayHours: toDate.cutsLastDay ? try? lastDayHours?.get() : []
                )
            },
            segment: segment,
            annotations: try? annotationsResult.get()
        )
    }

    /// What the comparison request returned, per `DashboardComparison` kind.
    enum ComparisonData: Sendable {
        case doubled(VisitsSummary)
        case series([SparklinePoint])
        case summary(VisitsSummary)
        /// Months and days that add up to the period before, to date.
        case parts([SparklinePoint])
    }

    /// The comparison window for the dashboard deltas:
    /// - today/yesterday: the day before, from the day sparkline (which ends today in the site's time zone);
    /// - rolling presets: doubled window minus the current one (additive fields only);
    /// - month/year: the months and days of the previous month or year up to today's counterpart (`.parts`);
    /// - custom ranges: the equally long range just before, with every metric.
    static func previousSummary(
        range: DashboardRange,
        current: VisitsSummary,
        sparkline: [SparklinePoint],
        comparison: ComparisonData?
    ) -> VisitsSummary? {
        func difference(_ total: Int?, _ part: Int?) -> Int? {
            guard let total, let part else {
                return nil
            }
            return max(0, total - part)
        }

        switch (range.comparison, comparison) {
        case (.dayBefore, _):
            let sorted = sparkline.sorted { $0.dateKey < $1.dateKey }
            let offset = range.preset == .yesterday ? 3 : 2
            guard sorted.count >= offset else {
                return nil
            }
            return VisitsSummary(visits: sorted[sorted.count - offset].visits)
        case let (.doubledRange, .doubled(doubled)?):
            return VisitsSummary(
                visits: max(0, doubled.visits - current.visits),
                actions: difference(doubled.actions, current.actions),
                pageviews: difference(doubled.pageviews, current.pageviews)
            )
        case let (.firstBucket, .series(points)?):
            let sorted = points.sorted { $0.dateKey < $1.dateKey }
            guard sorted.count >= 2 else {
                return nil
            }
            return sorted[0].summary
        case let (.firstBucket, .parts(points)?):
            guard !points.isEmpty else {
                return nil
            }
            let actions = points.compactMap(\.actions)
            return VisitsSummary(
                visits: points.reduce(0) { $0 + $1.visits },
                actions: actions.count == points.count ? actions.reduce(0, +) : nil
            )
        case let (.range, .summary(previous)?):
            return previous
        default:
            return nil
        }
    }

    /// One answer of `fetchSiteDashboard`; those that may fail carry their outcome.
    private enum DashboardPart: Sendable {
        case summary(VisitsSummary)
        case sparkline([SparklinePoint], lastDayHours: Result<[HourRow], Error>?)
        case comparison(Result<ComparisonData?, Error>)
        case actions(Result<ActionsSummary, Error>)
        case pages(Result<[RankedRow], Error>)
        case referrers(Result<[RankedRow], Error>)
        case countries(Result<[RankedRow], Error>)
        case annotations(Result<[ChartAnnotation], Error>)
    }

    /// Runs an optional sub-request and keeps its outcome instead of throwing. Only a refused token is
    /// thrown: it stops every other request, too. Not private: the year in review loads the same way.
    static func captured<T: Sendable>(_ operation: () async throws -> T) async throws -> Result<T, Error> {
        do {
            return .success(try await operation())
        } catch let error as MatomoError where error.refusesTokenForEveryReport {
            throw error
        } catch {
            return .failure(error)
        }
    }

    /// The reports the site's server describes (`API.getReportMetadata`).
    public func reportMetadata(profile: ServerProfile, token: String, siteID: Int) async throws -> [ReportMetadata] {
        let list: ReportMetadataList = try await perform(
            profile: profile,
            token: token,
            method: "API.getReportMetadata",
            params: ["idSites": String(siteID), "hideMetricsDoc": "1", "showSubtableReports": "0"]
        )
        return list.reports
    }

    /// The numbers of a totals report. `period` and `date` are Matomo's own keywords (`day`/`today`,
    /// `range`/`last7`, …); the report's own parameters can never replace the request's.
    public func reportTotals(
        _ report: ReportMetadata,
        profile: ServerProfile,
        token: String,
        siteID: Int,
        period: String,
        date: String,
        segment: String? = nil
    ) async throws -> ReportTotals {
        var params = ReportMetadata.sanitizedParameters(report.parameters)
        params["idSite"] = String(siteID)
        params["period"] = period
        params["date"] = date
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        let payload: ReportTotalsPayload = try await perform(
            profile: profile, token: token, method: report.method, params: params
        )
        return ReportTotals(columns: payload.columns, percentColumns: payload.percentColumns, metrics: report.metrics)
    }

    /// Not private: the map's live request is an extension in a file of its own (`LiveCountries.swift`), which the
    /// source guard reads.
    func perform<T: Decodable>(
        profile: ServerProfile,
        token: String,
        method: String,
        params: [String: String],
        valueColumn: String? = nil
    ) async throws -> T {
        try await perform(
            baseURL: profile.baseURL,
            token: token,
            authStyle: profile.authStyle,
            allowInsecureHTTP: profile.allowInsecureHTTP,
            method: method,
            params: params,
            valueColumn: valueColumn
        )
    }

    private func perform<T: Decodable>(
        baseURL: URL,
        token: String,
        authStyle: AuthStyle,
        allowInsecureHTTP: Bool,
        method: String,
        params: [String: String],
        valueColumn: String? = nil
    ) async throws -> T {
        let request = try MatomoRequestBuilder.buildRequest(
            baseURL: baseURL,
            token: token,
            authStyle: authStyle,
            allowInsecureHTTP: allowInsecureHTTP,
            method: method,
            params: params
        )

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let matomoError as MatomoError {
            throw matomoError
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        } catch {
            throw MatomoError.networkError(
                detail: TokenRedactor.redact(error.localizedDescription, knownTokens: [token])
            )
        }

        let decoder = JSONDecoder()
        if let valueColumn {
            decoder.userInfo[.rankedRowValueColumn] = valueColumn
        }

        // `RedirectGuard` refused to follow: name the target so the user can fix the server URL.
        if (300..<400).contains(response.statusCode) {
            let location = response.value(forHTTPHeaderField: "Location")
                .flatMap { URL(string: $0, relativeTo: request.url)?.absoluteURL }
            let target = location?.host(percentEncoded: false) ?? String(localized: "another address", bundle: .module)
            throw MatomoError.httpError(
                statusCode: response.statusCode,
                message: TokenRedactor.redact(
                    String(localized: "The server redirected to \(target). Update the server URL.", bundle: .module),
                    knownTokens: [token]
                )
            )
        }

        guard response.statusCode == 200 else {
            let errorMessage = extractErrorMessage(from: data, decoder: decoder, token: token)
            throw MatomoError.httpError(statusCode: response.statusCode, message: errorMessage)
        }

        // Probe for Matomo's HTTP 200 error envelope before decoding target models, because types with
        // all-optional fields (e.g., VisitsSummary) would otherwise decode as default zeros.
        if let payload = try? decoder.decode(MatomoAPIErrorPayload.self, from: data),
           payload.result.lowercased() == "error"
        {
            let rawMessage = payload.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (rawMessage?.isEmpty == false) ? rawMessage! : String(localized: "Unknown Matomo API error.", bundle: .module)
            throw MatomoError.apiError(
                message: TokenRedactor.redact(message, knownTokens: [token])
            )
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw MatomoError.decodingError(
                detail: TokenRedactor.redact(String(describing: error), knownTokens: [token])
            )
        }
    }

    private func fetchSitesForConnectionTest(
        baseURL: URL,
        token: String,
        authStyle: AuthStyle,
        allowInsecureHTTP: Bool
    ) async throws -> ConnectionTestResult {
        let sites: [MatomoSite] = try await perform(
            baseURL: baseURL,
            token: token,
            authStyle: authStyle,
            allowInsecureHTTP: allowInsecureHTTP,
            method: "SitesManager.getSitesWithAtLeastViewAccess",
            params: [:]
        )
        return ConnectionTestResult(resolvedAuthStyle: authStyle, sites: sites)
    }

    private func extractErrorMessage(from data: Data, decoder: JSONDecoder, token: String) -> String? {
        if let payload = try? decoder.decode(MatomoAPIErrorPayload.self, from: data),
           let message = payload.message?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty
        {
            return TokenRedactor.redact(message, knownTokens: [token])
        }
        guard let rawText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawText.isEmpty
        else {
            return nil
        }
        // Redact before truncating so partial tokens are never exposed at the cutoff boundary.
        let redacted = TokenRedactor.redact(rawText, knownTokens: [token])
        if redacted.count > 240 {
            return String(redacted.prefix(240)) + "…"
        }
        return redacted
    }

    private static func shouldFallbackFromPostBodyToHeader(_ error: MatomoError) -> Bool {
        switch error {
        case .apiError:
            return true
        case .httpError(let statusCode, _):
            return [400, 401, 403, 405].contains(statusCode)
        case .decodingError, .insecureTransportBlocked, .missingCredentials, .networkError, .noAccessibleSites:
            return false
        }
    }
}
