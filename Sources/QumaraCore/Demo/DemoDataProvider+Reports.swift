import Foundation

/// Demo rows for every catalog report (M4), scaled from the demo dashboard's totals for the range.
extension DemoDataProvider {
    public static func breakdownRows(
        descriptorID: String,
        siteID: Int,
        range: DashboardRange,
        segment: String? = nil,
        now: Date = Date()
    ) -> [RankedRow] {
        let dashboard = dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now)
        switch descriptorID {
        case "pages.urls": return dashboard.topPages
        case "referrers.websites": return dashboard.topReferrers
        case "audience.country": return dashboard.topCountries
        default: break
        }
        guard let table = reportTables[descriptorID] else {
            return []
        }
        let base: Int = switch descriptorID.split(separator: ".").first {
        case "pages": dashboard.effectivePageviews.value
        case "events": max(1, dashboard.summary.visits / 3)
        default: dashboard.summary.visits
        }
        // Weights are shares of the range's total, so the sites differ through their totals.
        guard base > 0 else {
            return []
        }
        // Entry and exit pages come with their address, like the page URLs.
        let address = BreakdownCatalog.pageListIDs.contains(descriptorID) ? sites.first { $0.id == siteID }?.mainURL ?? "" : ""
        let rows = table.map { entry in
            RankedRow(id: address + entry.label, label: entry.label, value: max(1, Int((Double(base) * entry.weight).rounded())))
        }
        return rows.sorted { $0.value == $1.value ? $0.label < $1.label : $0.value > $1.value }
    }

    // MARK: - Page detail

    /// One page's figures, last 30 days and transitions, the same for an address every time. The pageviews are
    /// those of the page's row in the demo's Page URLs, when it has one.
    public static func pageDetail(
        url: String, siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> (metrics: PageMetrics, trend: [SparklinePoint], transitions: PageTransitions) {
        let seed = url.unicodeScalars.reduce(siteID) { ($0 &* 31 &+ Int($1.value)) % 9_973 }
        let dashboard = dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now)
        let total = max(1, dashboard.effectivePageviews.value)
        let pages = dashboard.topPages
        let pageviews = pages.first { $0.pageURL == url }?.value ?? max(1, Int(Double(total) * Double(6 + seed % 30) / 1_000))
        func part(_ share: Double, of whole: Int) -> Int { Int((Double(whole) * share).rounded()) }
        // The load time Page Speed shows for this page, when it lists it.
        let listedLoadTime = pageSpeed(siteID: siteID, range: range, segment: segment, now: now).rows
            .first { $0.url == url }?.seconds

        let visits = max(1, part(0.78, of: pageviews))
        let entries = part(0.22 + Double(seed % 20) / 100, of: pageviews)
        let exits = part(0.18 + Double(seed % 15) / 100, of: pageviews)
        let metrics = PageMetrics(
            pageviews: pageviews,
            visits: visits,
            entries: entries,
            exits: exits,
            bounceRate: FlexiblePercent(Double(28 + seed % 31)),
            exitRate: FlexiblePercent((Double(exits) / Double(visits) * 1_000).rounded() / 10),
            avgTimeOnPageSeconds: 35 + seed % 120,
            avgLoadTimeSeconds: listedLoadTime ?? 0.4 + Double(seed % 90) / 100
        )

        // The page's share of a usual day, in the week cycle of `rowEvolution`.
        let today = DayStamp(date: now)
        let usualDay = dashboardSnapshot(siteID: siteID, preset: .today, now: now).effectivePageviews.value
        let base = Double(usualDay) * Double(pageviews) / Double(total) * segmentShare(segment)
        let phase = Double(seed % 7)
        let trend = (0..<30).map { index -> SparklinePoint in
            let weekly = 1 + 0.22 * sin((Double(index) + phase) * 2 * .pi / 7)
            let drift = 1 + Double(index) * 0.008
            return SparklinePoint(
                dateKey: today.adding(days: index - 29).matomoString, visits: max(1, Int((base * weekly * drift).rounded()))
            )
        }

        // Matomo names pages in transitions by host and path.
        let host = sites.first { $0.id == siteID }?.displayHost ?? ""
        let others = pages.filter { $0.pageURL != url }.map { host + $0.label }
        func flows(_ labels: [String], _ shares: [Double], of whole: Int) -> [PageFlow] {
            zip(labels, shares).compactMap { label, share in
                let count = part(share, of: whole)
                return count > 0 ? PageFlow(id: label, label: label, count: count) : nil
            }
        }
        let transitions = PageTransitions(
            pageviews: pageviews,
            entries: entries,
            exits: exits,
            loops: part(0.02, of: pageviews),
            previousPages: flows(others, [0.34, 0.19, 0.08], of: pageviews - entries),
            followingPages: flows(Array(others.reversed()), [0.31, 0.2, 0.09], of: pageviews - exits),
            referrers: flows(["search", "direct", "website", "social"], [0.44, 0.31, 0.16, 0.09], of: entries),
            outlinks: flows(["sbb.ch", "meteoschweiz.admin.ch"], [0.03, 0.012], of: pageviews),
            downloads: flows([host + "/files/wanderkarte.pdf"], [0.015], of: pageviews),
            searchesBefore: part(0.018, of: pageviews),
            searchesAfter: part(0.011, of: pageviews)
        )
        return (metrics, trend, transitions)
    }

    // MARK: - Page speed

    /// A phase's share of the load time: network, server, transfer, DOM processing, DOM completion, on load.
    private static let phaseShares: [Double] = [0.08, 0.27, 0.06, 0.36, 0.19, 0.04]

    /// The page speed report: the period's average and phases, the last 30 days, and the demo's pages with their
    /// load times; the same every time. A segment without visits has no timing data.
    public static func pageSpeed(
        siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> (speed: PageSpeed, history: [PageSpeedDay], rows: [PageSpeedRow]) {
        let pages = breakdownRows(descriptorID: "pages.urls", siteID: siteID, range: range, segment: segment, now: now)
        guard !pages.isEmpty else {
            return (PageSpeed(), [], [])
        }
        func hundredths(_ value: Double) -> Double { (value * 100).rounded() / 100 }
        // The sites differ a little; the phases are rounded first, so that they add up to the headline.
        let average = 0.9 + Double(siteID % 5) * 0.14
        let phases = phaseShares.map { hundredths(average * $0) }
        let speed = PageSpeed(
            network: phases[0], server: phases[1], transfer: phases[2], domProcessing: phases[3],
            domCompletion: phases[4], onLoad: phases[5], total: hundredths(phases.reduce(0, +))
        )
        let today = DayStamp(date: now)
        let history = (0..<30).map { index -> PageSpeedDay in
            let weekly = 1 + 0.1 * sin(Double(index + siteID) * 2 * .pi / 7)
            // A slow release in the third week.
            let bump = (17...19).contains(index) ? 1.45 : 1
            return PageSpeedDay(dateKey: today.adding(days: index - 29).matomoString, seconds: hundredths(average * weekly * bump))
        }
        let rows = pages.enumerated().map { index, page -> PageSpeedRow in
            let seed = page.label.unicodeScalars.reduce(siteID) { ($0 &* 31 &+ Int($1.value)) % 9_973 }
            return PageSpeedRow(
                id: page.id, label: page.label, url: page.pageURL, hits: page.value,
                seconds: hundredths(average * (0.6 + Double(seed % 170) / 100) + Double(index % 3) * 0.11)
            )
        }
        return (speed, history, rows)
    }

    // MARK: - Best times

    /// How a day's visits spread over its hours: quiet at night, busiest before noon, a second rise in the evening.
    private static let hourWeights: [Double] = [
        0.6, 0.4, 0.3, 0.3, 0.4, 0.8, 1.8, 3.4, 5.2, 6.6, 7.4, 7.0,
        6.2, 5.8, 5.6, 5.4, 5.6, 6.0, 6.4, 6.8, 6.2, 4.6, 2.6, 1.2,
    ]

    /// The visits of every hour of the last `days` complete days, as `MatomoAPIClient.hourlyVisits` answers. A day
    /// has the visits the demo's custom ranges give it; weekends start later and last longer.
    public static func hourlyVisits(
        siteID: Int, days: Int = 28, segment: String? = nil, now: Date = Date()
    ) -> [String: [HourRow]] {
        let today = DayStamp(date: now)
        let share = segmentShare(segment)
        var result: [String: [HourRow]] = [:]
        for offset in 1...max(1, days) {
            let day = today.adding(days: -offset)
            let visits = dashboardSnapshot(siteID: siteID, range: .custom(start: day, end: day), now: now).summary.visits
            let shift = day.weekdayIndex >= 5 ? 2 : 0
            let weights = (0..<24).map { hourWeights[($0 - shift + 24) % 24] }
            let total = weights.reduce(0, +)
            result[day.matomoString] = weights.enumerated().map { hour, weight in
                HourRow(hour: hour, visits: Int((Double(visits) * share * weight / total).rounded()))
            }
        }
        return result
    }

    /// Today's visits by hour until the hour of `now`, as `MatomoAPIClient.todayByHour` answers; together they are
    /// the site's visits of today in the demo's overview. None for a site the demo does not have.
    public static func todayByHour(siteID: Int, now: Date = Date(), calendar: Calendar = .current) -> [HourRow] {
        guard let visits = overviewSnapshot(period: .today, now: now).sites.first(where: { $0.id == siteID })?.visits else {
            return []
        }
        let hour = min(max(calendar.component(.hour, from: now), 0), 23)
        let weights = hourWeights[...hour]
        let total = weights.reduce(0, +)
        var passed = 0.0
        var counted = 0
        return weights.enumerated().map { index, weight in
            passed += weight
            let until = Int((Double(visits) * passed / total).rounded())
            defer { counted = until }
            return HourRow(hour: index, visits: until - counted)
        }
    }

    /// `visits` of one day spread over its hours until `lastHour`, for the dashboard's "Visits by hour".
    public static func dayByHour(visits: Int, lastHour: Int = 23) -> [HourRow] {
        let weights = hourWeights[...min(max(lastHour, 0), 23)]
        let total = weights.reduce(0, +)
        var passed = 0.0
        var counted = 0
        return weights.enumerated().map { index, weight in
            passed += weight
            let until = Int((Double(visits) * passed / total).rounded())
            defer { counted = until }
            return HourRow(hour: index, visits: until - counted)
        }
    }

    // MARK: - Visitor map

    /// Countries with few visits each, after the five of the dashboard: a map of five countries says little.
    private static let mapTail: [(label: String, code: String, weight: Double)] = [
        ("Italy", "it", 0.012), ("Netherlands", "nl", 0.01), ("Spain", "es", 0.008), ("Canada", "ca", 0.007),
        ("Sweden", "se", 0.006), ("Australia", "au", 0.005), ("Japan", "jp", 0.004), ("Brazil", "br", 0.003),
        ("India", "in", 0.002),
    ]

    /// The Countries report as the visitor map asks for it: the dashboard's countries with their visits, then nine
    /// more with a few visits each, the same for a range every time.
    public static func mapCountries(siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()) -> [RankedRow] {
        let dashboard = dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now)
        guard dashboard.summary.visits > 0 else {
            return []
        }
        let known = Set(dashboard.topCountries.compactMap(\.code))
        let tail = mapTail.filter { !known.contains($0.code) }.map { entry in
            RankedRow(
                id: "\(entry.code):\(entry.label)", label: entry.label,
                value: max(1, Int((Double(dashboard.summary.visits) * entry.weight).rounded())), code: entry.code
            )
        }
        let rows = dashboard.topCountries + tail
        // The order of the lists decides between countries with the same visits.
        return rows.enumerated().sorted { $0.element.value == $1.element.value ? $0.offset < $1.offset : $0.element.value > $1.element.value }
            .map(\.element)
    }

    /// Where the demo's live visitors are, after the site's first country: far apart, so that the dots of "Now" can
    /// be told apart on a phone. Each is large enough to have an outline.
    private static let liveSpread: [(code: String, weight: Double)] = [
        ("us", 0.14), ("jp", 0.1), ("br", 0.1), ("au", 0.08), ("in", 0.06), ("za", 0.06),
    ]

    /// "Now" on the visitor map: the visitors of the dashboard's pill (`liveVisitors`) by country, nearly half of
    /// them in the site's first country and the others spread over the world. No polling, no network.
    public static func liveCountries(siteID: Int, segment: String? = nil) -> [String: Int] {
        let total = Int((Double(liveVisitors(siteID: siteID)) * segmentShare(segment)).rounded())
        guard total > 0, let home = countryShares(siteID: siteID).first?.code else {
            return [:]
        }
        let countries = [(code: home, weight: 0.46)] + liveSpread.filter { $0.code != home }
        let weight = countries.reduce(0) { $0 + $1.weight }
        let shares = countries.map { Double(total) * $0.weight / weight }
        var counts = shares.map { Int($0.rounded(.down)) }
        // What rounding down left over goes to the largest remainders, the list's order deciding between equals.
        let byRemainder = shares.indices.sorted {
            let (left, right) = (shares[$0] - Double(counts[$0]), shares[$1] - Double(counts[$1]))
            return left == right ? $0 < $1 : left > right
        }
        for index in byRemainder.prefix(total - counts.reduce(0, +)) {
            counts[index] += 1
        }
        return Dictionary(uniqueKeysWithValues: zip(countries.map(\.code), counts).filter { $0.1 > 0 })
    }

    // MARK: - Monthly target

    /// The target Demo Mode starts with: the first site has one, the others have none.
    public static func target(siteID: Int) -> SiteTarget? {
        siteID == sites.first?.id ? SiteTarget(siteID: siteID, monthlyVisits: demoMonthlyTarget) : nil
    }

    static let demoMonthlyTarget = 35_000

    /// The visits of the last 31 days, today last, as `MatomoAPIClient.targetDays` answers. A day has the visits the
    /// demo's custom ranges give it.
    public static func targetDays(siteID: Int, now: Date = Date()) -> [SparklinePoint] {
        let today = DayStamp(date: now)
        let first = today.adding(days: -30)
        return dashboardSnapshot(siteID: siteID, range: .custom(start: first, end: today), now: now).sparkline
    }

    // MARK: - What changed

    /// Previous value relative to the site's overall trend, by row position; 0 makes the row "new".
    private static let moverFactors: [String: [Double]] = [
        "pages.urls": [1.02, 0.74, 1.24, 0.93, 1.31],
        "referrers.websites": [1.08, 1.05, 0.9, 1.24, 0],
        "audience.country": [1.04, 0.84, 1.12, 0.76, 1.1],
    ]

    /// The "What changed" card: the current values are the demo rows of the same range and segment, the ones
    /// before follow the site's own trend, a little more or less per row. `nil` for ranges without the card.
    public static func movers(
        siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> MoversSnapshot? {
        guard range.moversBaselineQuery != nil else {
            return nil
        }
        let dashboard = dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now)
        let trend = Double(dashboard.previousSummary?.visits ?? dashboard.summary.visits) / Double(max(1, dashboard.summary.visits))
        var sections: [String: MoversSnapshot.Section] = [:]
        for (id, factors) in moverFactors {
            let current = breakdownRows(descriptorID: id, siteID: siteID, range: range, segment: segment, now: now)
            let previous = zip(current, factors).map { row, factor in
                RankedRow(id: row.id, label: row.label, value: Int((Double(row.value) * trend * factor).rounded()), code: row.code)
            }
            let movers = MoversCalculator.movers(current: current, baseline: .window(previous))
            sections[id] = MoversSnapshot.Section(risers: movers.risers, fallers: movers.fallers)
        }
        return MoversSnapshot(
            profileID: demoProfileID, siteID: siteID, range: range, segment: segment, sections: sections, fetchedAt: now
        )
    }

    private struct DemoEntry {
        let label: String
        let weight: Double
        init(_ label: String, _ weight: Double) {
            self.label = label
            self.weight = weight
        }
    }

    private static let reportTables: [String: [DemoEntry]] = [
        "pages.entry": [.init("/", 0.18), .init("/wandern/saentis", 0.07), .init("/rezepte/roesti", 0.05),
                        .init("/blog/winter-2026", 0.04), .init("/kontakt", 0.01)],
        "pages.exit": [.init("/", 0.12), .init("/rezepte/roesti", 0.06), .init("/wandern/saentis", 0.05),
                       .init("/kontakt", 0.03), .init("/impressum", 0.01)],
        "pages.titles": [.init("Alpenblog – Startseite", 0.21), .init("Säntis in einem Tag", 0.09),
                         .init("Die perfekte Rösti", 0.07), .init("Winter 2026", 0.05), .init("Kontakt", 0.02)],
        "pages.outlinks": [.init("sbb.ch", 0.012), .init("meteoschweiz.admin.ch", 0.009),
                           .init("saentisbahn.ch", 0.006), .init("instagram.com", 0.003)],
        "pages.downloads": [.init("/files/wanderkarte.pdf", 0.008), .init("/files/rezept-roesti.pdf", 0.004),
                            .init("/files/packliste.pdf", 0.002)],
        "search.keywords": [.init("wanderkarte", 0.031), .init("rösti", 0.022), .init("säntis bahn", 0.014),
                            .init("öffnungszeiten", 0.009), .init("schneeschuh", 0.006)],
        "search.noresults": [.init("e-bike", 0.005), .init("gutschein", 0.004), .init("jobs", 0.002)],
        "referrers.type": [.init("Search Engines", 0.46), .init("Direct Entry", 0.29), .init("Websites", 0.12),
                           .init("Social Networks", 0.09), .init("Campaigns", 0.04)],
        "referrers.search": [.init("Google", 0.38), .init("DuckDuckGo", 0.04), .init("Bing", 0.03),
                             .init("Ecosia", 0.01)],
        "referrers.social": [.init("Instagram", 0.04), .init("Mastodon", 0.02), .init("LinkedIn", 0.02),
                             .init("Facebook", 0.01)],
        "referrers.campaigns": [.init("newsletter-dezember", 0.025), .init("winter-promo", 0.012),
                                .init("partner-saentis", 0.004)],
        "referrers.ai": [.init("ChatGPT", 0.031), .init("Perplexity", 0.012), .init("Copilot", 0.007),
                         .init("Claude", 0.006), .init("Gemini", 0.005)],
        "dyn.BotTracking.getAIChatbotRequests": [.init("ChatGPT", 0.11), .init("Claude", 0.06), .init("Perplexity", 0.045),
                                                 .init("Gemini", 0.03), .init("Mistral", 0.01)],
        "dyn.BotTracking.getAIChatbotContentPages": [.init("/", 0.07), .init("/wandern/saentis", 0.05),
                                                     .init("/rezepte/roesti", 0.04), .init("/blog/winter-2026", 0.02),
                                                     .init("/impressum", 0.01)],
        "dyn.BotTracking.getAIChatbotBrokenContent": [.init("/blog/sommer-2024", 0.006), .init("/wandern/alte-karte", 0.004),
                                                      .init("/feed.xml", 0.002)],
        "dyn.CustomDimensions.getCustomDimension.1": [.init("Guest", 0.71), .init("Newsletter", 0.18), .init("Member", 0.09)],
        "dyn.CustomDimensions.getCustomDimension.2": [.init("Hike", 0.42), .init("Recipe", 0.31), .init("Story", 0.17),
                                                      .init("Map", 0.08)],
        // The names and their visits are those of "referrers.campaigns".
        "dyn.MarketingCampaignsReporting.getName": [.init("newsletter-dezember", 0.025), .init("winter-promo", 0.012),
                                                    .init("partner-saentis", 0.004)],
        "dyn.MarketingCampaignsReporting.getSource": [.init("newsletter", 0.025), .init("instagram", 0.008),
                                                      .init("saentisbahn", 0.004), .init("google", 0.004)],
        "dyn.MarketingCampaignsReporting.getMedium": [.init("email", 0.025), .init("social", 0.008), .init("referral", 0.004),
                                                      .init("cpc", 0.004)],
        "audience.region": [.init("Zurich", 0.22), .init("Bern", 0.14), .init("Bavaria", 0.08),
                            .init("St. Gallen", 0.07), .init("Vienna", 0.05)],
        "audience.city": [.init("Zurich", 0.17), .init("Bern", 0.09), .init("Munich", 0.06),
                          .init("St. Gallen", 0.05), .init("Basel", 0.05), .init("Vienna", 0.04)],
        "devices.type": [.init("Smartphone", 0.58), .init("Desktop", 0.34), .init("Tablet", 0.07),
                         .init("Phablet", 0.01)],
        "devices.browser": [.init("Safari", 0.41), .init("Chrome", 0.37), .init("Firefox", 0.11),
                            .init("Edge", 0.07), .init("Samsung Internet", 0.04)],
        "devices.os": [.init("iOS", 0.44), .init("Windows", 0.24), .init("Android", 0.17), .init("Mac", 0.12),
                       .init("GNU/Linux", 0.03)],
        "events.category": [.init("Video", 0.9), .init("Newsletter", 0.4), .init("Download", 0.3)],
        "events.action": [.init("Play", 0.7), .init("Subscribe", 0.4), .init("Pause", 0.2), .init("Click", 0.3)],
        "events.name": [.init("Säntis Timelapse", 0.5), .init("Rösti in 60 s", 0.3), .init("Footer Form", 0.25)],
    ]

    // MARK: - AI agents and chatbots

    /// What a server with Matomo's AIAgents and BotTracking plugins would describe and answer.
    public struct AIReports: Sendable {
        /// The totals reports, in the order of `totals`.
        public let reports: [ReportMetadata]
        public let totals: [ReportTotals]
        /// Ranked lists; their rows come from `breakdownRows(descriptorID:…)`.
        public let descriptors: [BreakdownDescriptor]
    }

    /// With a `segment` only the AI agents are left: like the real plugin, chatbot numbers can't be filtered.
    public static func aiReports(
        siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> AIReports {
        let requests = String(localized: "Requests", bundle: .module)
        let page = String(localized: "Page", bundle: .module)
        let reports = [
            ReportMetadata(module: "AIAgents", action: "get", name: String(localized: "AI Agents", bundle: .module), metrics: [
                "nb_visits_ai_agent": String(localized: "AI Agent Visits", bundle: .module),
                "nb_actions_ai_agent": String(localized: "AI Agent Actions", bundle: .module),
            ]),
            ReportMetadata(module: "BotTracking", action: "get", name: String(localized: "AI Chatbots", bundle: .module), metrics: [
                "BotTracking_AIChatbotsRequests": requests,
                "BotTracking_AIChatbotsAcquiredVisits": String(localized: "Acquired Visits", bundle: .module),
            ]),
            ReportMetadata(
                module: "BotTracking", action: "getAIChatbotRequests", name: String(localized: "AI Chatbots", bundle: .module),
                dimension: String(localized: "Assistant", bundle: .module), metrics: ["requests": requests]
            ),
            ReportMetadata(
                module: "BotTracking", action: "getAIChatbotContentPages",
                name: String(localized: "Pages Requested by AI Chatbots", bundle: .module),
                dimension: page, metrics: ["requests": requests]
            ),
            ReportMetadata(
                module: "BotTracking", action: "getAIChatbotBrokenContent",
                name: String(localized: "Broken Pages Requested by AI Chatbots", bundle: .module),
                dimension: page, metrics: ["total_broken_requests": requests]
            ),
        ]
        let modules = ServerReportCatalog.aiModules(segment: segment)
        let visits = Double(dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now).summary.visits)
        let agentVisits = (visits * 0.037).rounded()
        // The sum of the chatbot list, so that the tile and the list agree.
        let chatbotRequests = Double(breakdownRows(
            descriptorID: "dyn.BotTracking.getAIChatbotRequests", siteID: siteID, range: range, now: now
        ).reduce(0) { $0 + $1.value })
        let columns = [
            "nb_visits_ai_agent": agentVisits,
            "nb_actions_ai_agent": (agentVisits * 2.4).rounded(),
            "BotTracking_AIChatbotsRequests": chatbotRequests,
            "BotTracking_AIChatbotsAcquiredVisits": (chatbotRequests * 0.12).rounded(),
        ]
        let totalsReports = ServerReportCatalog.totals(from: reports, modules: modules)
        return AIReports(
            reports: totalsReports,
            totals: totalsReports.map { ReportTotals(columns: columns, metrics: $0.metrics) },
            descriptors: ServerReportCatalog.descriptors(from: reports, modules: modules, group: .ai)
        )
    }

    // MARK: - Custom dimensions

    /// Alpenblog has one custom dimension per scope, as a server would describe them; the other sites have none.
    /// The names are data, like those of the goals, so they are not translated. The rows come from
    /// `breakdownRows(descriptorID:…)`.
    public static func customDimensions(siteID: Int) -> [BreakdownDescriptor] {
        guard siteID == 1 else {
            return []
        }
        func report(_ id: Int, _ name: String, visits: String) -> ReportMetadata {
            ReportMetadata(
                module: "CustomDimensions", action: "getCustomDimension", name: name, dimension: name,
                metrics: ["nb_visits": visits], parameters: ["idDimension": String(id)]
            )
        }
        let reports = [
            report(1, "Membership", visits: String(localized: "Visits", bundle: .module)),
            report(2, "Content Type", visits: String(localized: "Unique Actions", bundle: .module)),
        ]
        return ServerReportCatalog.descriptors(from: reports, modules: ServerReportCatalog.customDimensionModules, group: .custom)
    }

    // MARK: - Campaigns

    /// Alpenblog's server has the campaign plugin, as a server would describe its reports; the other sites show
    /// a server without it. The rows come from `breakdownRows(descriptorID:…)`.
    public static func campaignReports(siteID: Int) -> [BreakdownDescriptor] {
        guard siteID == 1 else {
            return []
        }
        func report(_ action: String, _ name: String, _ dimension: String) -> ReportMetadata {
            ReportMetadata(
                module: "MarketingCampaignsReporting", action: action, name: name, dimension: dimension,
                metrics: ["nb_visits": String(localized: "Visits", bundle: .module)]
            )
        }
        let reports = [
            report("getName", String(localized: "Campaign Names", bundle: .module), String(localized: "Campaign Name", bundle: .module)),
            report("getSource", String(localized: "Campaign Sources", bundle: .module), String(localized: "Campaign Source", bundle: .module)),
            report("getMedium", String(localized: "Campaign Mediums", bundle: .module), String(localized: "Campaign Medium", bundle: .module)),
        ]
        return ServerReportCatalog.descriptors(from: reports, modules: ServerReportCatalog.campaignModules, group: .campaigns)
    }

    /// The tracking links Demo Mode lists as made before, newest first: the same every time, for the site's address.
    /// Demo Mode never reads or writes the user's own list.
    public static func campaignLinks(page: String) -> [CampaignLink] {
        [
            CampaignLink(
                id: UUID(uuidString: "DE300000-0000-4000-8000-000000000001") ?? UUID(),
                page: page, name: "newsletter-dezember", source: "newsletter", medium: "email",
                createdAt: Date(timeIntervalSince1970: 1_796_947_200)
            ),
            CampaignLink(
                id: UUID(uuidString: "DE300000-0000-4000-8000-000000000002") ?? UUID(),
                page: page + "/wandern/saentis", name: "partner-saentis", source: "saentisbahn", medium: "referral", style: .google,
                createdAt: Date(timeIntervalSince1970: 1_796_342_400)
            ),
        ]
    }

    // MARK: - Goals

    /// Alpenblog and Kestrel Docs have goals; Atelier Nord has none, so its dashboard hides the card.
    private static let demoGoals: [Int: [(goal: MatomoGoal, share: Double, revenuePerConversion: Double?)]] = [
        1: [
            (MatomoGoal(id: 1, name: "Newsletter signup"), 0.021, nil),
            (MatomoGoal(id: 2, name: "Hiking map order", defaultRevenue: 12), 0.006, 12),
            (MatomoGoal(id: 3, name: "Contact form"), 0.003, nil),
        ],
        2: [
            (MatomoGoal(id: 1, name: "Docs feedback"), 0.012, nil),
            (MatomoGoal(id: 2, name: "SDK download"), 0.034, nil),
        ],
    ]

    public static func goalsSnapshot(siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()) -> GoalsSnapshot {
        let goals = demoGoals[siteID]?.map(\.goal) ?? []
        let overall: GoalSummary? = goals.isEmpty ? nil : {
            let visits = dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now).summary.visits
            let parts = goals.map { goalSummary(siteID: siteID, goalID: $0.id, range: range, segment: segment, now: now) }
            let conversions = parts.map(\.conversions).reduce(0, +)
            let revenues = parts.compactMap(\.revenue)
            return GoalSummary(
                conversions: conversions,
                visitsConverted: parts.compactMap(\.visitsConverted).reduce(0, +),
                conversionRate: FlexiblePercent(visits > 0 ? (Double(conversions) / Double(visits) * 1000).rounded() / 10 : 0),
                revenue: revenues.isEmpty ? nil : revenues.reduce(0, +)
            )
        }()
        return GoalsSnapshot(
            profileID: demoProfileID, siteID: siteID, range: range, goals: goals, overall: overall, fetchedAt: now, segment: segment
        )
    }

    /// What all goals of a site earn with so many visits; `nil` when none of them earns anything.
    static func totalRevenue(siteID: Int, visits: Int) -> Double? {
        let revenues = (demoGoals[siteID] ?? []).compactMap { goal in
            goal.revenuePerConversion.map { Double(demoConversions(visits: visits, share: goal.share)) * $0 }
        }
        return revenues.isEmpty ? nil : revenues.reduce(0, +)
    }

    private static func demoConversions(visits: Int, share: Double) -> Int {
        max(1, Int((Double(visits) * share).rounded()))
    }

    public static func goalSummary(
        siteID: Int, goalID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> GoalSummary {
        guard let entry = demoGoals[siteID]?.first(where: { $0.goal.id == goalID }) else {
            return GoalSummary(conversions: 0, visitsConverted: nil, conversionRate: nil, revenue: nil)
        }
        let visits = dashboardSnapshot(siteID: siteID, range: range, segment: segment, now: now).summary.visits
        guard visits > 0 else {
            return GoalSummary(conversions: 0, visitsConverted: 0, conversionRate: FlexiblePercent(0), revenue: nil)
        }
        let conversions = demoConversions(visits: visits, share: entry.share)
        return GoalSummary(
            conversions: conversions,
            visitsConverted: max(1, Int((Double(conversions) * 0.95).rounded())),
            conversionRate: FlexiblePercent(visits > 0 ? (Double(conversions) / Double(visits) * 1000).rounded() / 10 : 0),
            revenue: entry.revenuePerConversion.map { Double(conversions) * $0 }
        )
    }

    // MARK: - Ecommerce

    /// What Alpenblog sells. Every map costs what the "Hiking map order" goal earns, one map per order, so the
    /// shop's numbers agree with that goal.
    private static let demoMaps: [(name: String, sku: String, category: String, weight: Double)] = [
        ("Hiking Map Jungfrau Region", "MAP-101", "Summer Maps", 0.34),
        ("Hiking Map Engadin", "MAP-102", "Summer Maps", 0.25),
        ("Snowshoe Map Valais", "MAP-201", "Winter Maps", 0.19),
        ("Hiking Map Alpstein", "MAP-103", "Summer Maps", 0.13),
        ("Ski Touring Map Uri", "MAP-202", "Winter Maps", 0.09),
    ]

    /// The shop's numbers without product lists; `nil` for the demo sites that aren't shops.
    public static func ecommerceSnapshot(
        siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> EcommerceSnapshot? {
        guard sites.first(where: { $0.id == siteID })?.isEcommerce == true else {
            return nil
        }
        let goal = goalSummary(siteID: siteID, goalID: 2, range: range, segment: segment, now: now)
        let revenue = goal.revenue ?? 0
        let carts = Int((Double(goal.conversions) * 0.6).rounded())
        let price = goal.conversions > 0 ? revenue / Double(goal.conversions) : 0
        return EcommerceSnapshot(
            profileID: demoProfileID, siteID: siteID, range: range, segment: segment,
            summary: EcommerceSummary(
                orders: goal.conversions, revenue: revenue, averageOrderValue: price, items: goal.conversions,
                conversionRate: goal.conversionRate, abandonedCarts: carts, abandonedRevenue: Double(carts) * price
            ),
            fetchedAt: now
        )
    }

    public static func products(
        _ dimension: ProductDimension, siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> [ProductRow] {
        guard let summary = ecommerceSnapshot(siteID: siteID, range: range, segment: segment, now: now)?.summary,
              summary.orders > 0
        else {
            return []
        }
        // Whole orders per map; the best seller takes what rounding leaves over.
        var counts = demoMaps.map { Int(Double(summary.orders) * $0.weight) }
        counts[0] += summary.orders - counts.reduce(0, +)
        var totals: [String: Int] = [:]
        for (map, count) in zip(demoMaps, counts) where count > 0 {
            let label = switch dimension {
            case .name: map.name
            case .sku: map.sku
            case .category: map.category
            }
            totals[label, default: 0] += count
        }
        let price = summary.revenue / Double(summary.orders)
        return totals
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { ProductRow(id: $0.key, label: $0.key, revenue: Double($0.value) * price, quantity: $0.value, orders: $0.value) }
    }

    // MARK: - Visitor log

    private struct DemoVisitor {
        let userID: String?
        let ipAddress: String
        let countryCode: String
        let country: String
        let city: String?
        let deviceType: String
        let browser: String
        let os: String
        var isReturning = false
    }

    private static func demoVisitor(
        _ ipAddress: String, _ place: String, _ device: String, user: String? = nil, returning: Bool = false
    ) -> DemoVisitor {
        let countries = ["ch": "Switzerland", "de": "Germany", "at": "Austria", "fr": "France", "us": "United States"]
        let code = String(place.prefix(2))
        let city = String(place.dropFirst(3))
        let (type, browser, os): (String, String, String) = switch device {
        case "iphone": ("Smartphone", "Mobile Safari", "iOS")
        case "android": ("Smartphone", "Chrome Mobile", "Android")
        case "ipad": ("Tablet", "Mobile Safari", "iPadOS")
        case "mac": ("Desktop", "Safari", "Mac")
        default: ("Desktop", "Firefox", "Windows")
        }
        return DemoVisitor(
            userID: user, ipAddress: ipAddress, countryCode: code, country: countries[code] ?? code,
            city: city.isEmpty ? nil : city, deviceType: type, browser: browser, os: os, isReturning: returning
        )
    }

    /// Invented visitors with addresses from the documentation ranges (RFC 5737). Their shares of
    /// `demoVisitOrder` match the demo segments: 11 returning, 17 smartphone and 18 Swiss visits of 30.
    private static let demoVisitors: [DemoVisitor] = [
        demoVisitor("192.0.2.17", "ch Zürich", "iphone", user: "anna", returning: true),
        demoVisitor("192.0.2.44", "ch Bern", "mac", user: "m.keller", returning: true),
        demoVisitor("198.51.100.23", "de München", "android", returning: true),
        demoVisitor("192.0.2.81", "ch Basel", "iphone", user: "lena", returning: true),
        demoVisitor("203.0.113.7", "at Innsbruck", "ipad", returning: true),
        demoVisitor("198.51.100.140", "de Hamburg", "windows", returning: true),
        demoVisitor("192.0.2.102", "ch Luzern", "iphone"),
        demoVisitor("192.0.2.115", "ch Chur", "android"),
        demoVisitor("192.0.2.0", "ch St. Gallen", "iphone"),
        demoVisitor("192.0.2.133", "ch Genève", "iphone"),
        demoVisitor("192.0.2.140", "ch Thun", "android"),
        demoVisitor("192.0.2.158", "ch Zürich", "iphone", user: "reto"),
        demoVisitor("192.0.2.171", "ch Winterthur", "android"),
        demoVisitor("192.0.2.186", "ch Zürich", "windows"),
        demoVisitor("192.0.2.199", "ch Lausanne", "mac"),
        demoVisitor("192.0.2.204", "ch Bern", "windows"),
        demoVisitor("192.0.2.231", "ch Zug", "ipad"),
        demoVisitor("198.51.100.61", "de Berlin", "iphone"),
        demoVisitor("203.0.113.42", "at Wien", "android"),
        demoVisitor("203.0.113.90", "fr Lyon", "iphone"),
        demoVisitor("203.0.113.0", "us ", "mac"),
        demoVisitor("198.51.100.77", "de Köln", "windows"),
        demoVisitor("203.0.113.118", "at Graz", "windows"),
        demoVisitor("203.0.113.151", "fr Paris", "mac"),
        demoVisitor("203.0.113.180", "us ", "ipad"),
    ]

    /// Who made each of the 30 visits, newest first.
    private static let demoVisitOrder = [
        0, 6, 7, 1, 13, 2, 8, 3, 16, 9, 0, 17, 4, 14, 10, 20, 1, 18, 11, 5, 15, 3, 21, 12, 2, 19, 22, 0, 23, 24,
    ]

    /// 30 visits, newest first, ending just before `now` (or on the range's last day). A demo segment keeps
    /// the visits it describes; an unknown one keeps its share.
    public static func visitLog(
        siteID: Int, range: DashboardRange, segment: String? = nil, now: Date = Date()
    ) -> [VisitLogEntry] {
        let dashboard = dashboardSnapshot(siteID: siteID, range: range, now: now)
        let site = sites.first { $0.id == siteID } ?? sites[0]
        let goals = demoGoals[siteID]?.map(\.goal.name) ?? []
        let daysAgo: Int = switch range {
        case .preset(.yesterday): 1
        case let .custom(_, end): max(0, end.days(to: DayStamp(date: now)))
        default: 0
        }
        let anchor = now.addingTimeInterval(-86_400 * Double(daysAgo))

        let visits = demoVisitOrder.enumerated().map { index, visitorIndex -> VisitLogEntry in
            let visitor = demoVisitors[visitorIndex]
            let lastActionAt = anchor.addingTimeInterval(-60 * Double(2 + index * 7 + (index * 5) % 6))
            let pageCount = 1 + (index * 3) % 5
            let secondsPerPage = 35 + (index * 17) % 50
            let hasGoal = !goals.isEmpty && index % 6 == 2
            var steps = (0..<pageCount).map { step -> VisitLogStep in
                let path = dashboard.topPages[(index + step) % dashboard.topPages.count].label
                let name = path.split(separator: "/").last.map { $0.replacingOccurrences(of: "-", with: " ").capitalized }
                return VisitLogStep(
                    kind: .page, title: name ?? site.name, url: site.mainURL + path,
                    at: lastActionAt.addingTimeInterval(-Double((pageCount - 1 - step) * secondsPerPage))
                )
            }
            if hasGoal {
                steps.append(VisitLogStep(kind: .goal, title: goals[index / 6 % goals.count], url: nil, at: lastActionAt))
            }
            let referrer = dashboard.topReferrers[(index * 2) % dashboard.topReferrers.count].label
            let isDirect = referrer == "Direct Entry"
            return VisitLogEntry(
                id: String(siteID * 10_000 + 500 - index),
                lastActionAt: lastActionAt,
                durationSeconds: (pageCount - 1) * secondsPerPage,
                actionCount: pageCount,
                countryCode: visitor.countryCode,
                country: visitor.country,
                city: visitor.city,
                referrerTypeName: isDirect ? referrer : nil,
                referrerName: isDirect ? nil : referrer,
                deviceType: visitor.deviceType,
                browserName: visitor.browser,
                osName: visitor.os,
                isReturning: visitor.isReturning,
                goalConversions: hasGoal ? 1 : 0,
                ipAddress: visitor.ipAddress,
                visitorID: demoVisitorID(siteID: siteID, visitorIndex: visitorIndex),
                userID: visitor.userID,
                steps: steps
            )
        }
        switch segment {
        case nil, ""?: return visits
        case "visitorType==returning"?: return visits.filter(\.isReturning)
        case "deviceType==smartphone"?: return visits.filter { $0.deviceType == "Smartphone" }
        case "countryCode==ch"?: return visits.filter { $0.countryCode == "ch" }
        default: return Array(visits.prefix(Int((Double(visits.count) * segmentShare(segment)).rounded())))
        }
    }

    /// 16 hex digits, like Matomo's, stable per site and visitor.
    private static func demoVisitorID(siteID: Int, visitorIndex: Int) -> String {
        var value = UInt64(siteID * 1_000 + visitorIndex + 1) &* 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value ^= value >> 27
        let hex = String(value, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    // MARK: - Row evolution

    /// 30 days for one row, ending on `now`'s day: stable per label, shaped like a real week cycle.
    public static func rowEvolution(
        descriptorID: String,
        label: String,
        siteID: Int,
        segment: String? = nil,
        now: Date = Date()
    ) -> RowEvolution {
        let today = DayStamp(date: now)
        let seed = label.unicodeScalars.reduce(siteID) { ($0 &* 31 &+ Int($1.value)) % 9_973 }
        let base = (12.0 + Double(seed % 40)) * segmentShare(segment)
        let phase = Double(seed % 7)
        let points = (0..<30).map { index -> SparklinePoint in
            let day = today.adding(days: index - 29)
            let weekly = 1 + 0.22 * sin((Double(index) + phase) * 2 * .pi / 7)
            let drift = 1 + Double(index) * 0.008
            return SparklinePoint(dateKey: day.matomoString, visits: max(1, Int((base * weekly * drift).rounded())))
        }
        return RowEvolution(points: points)
    }
}
