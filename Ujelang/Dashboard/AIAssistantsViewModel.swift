import Foundation
import Observation
import UjelangCore

/// The dashboard's AI traffic card: AI agents and AI chatbots that read the site, for one site, range and
/// segment. Which reports exist is asked from the server (`API.getReportMetadata`); a server without them,
/// or one that doesn't answer, leaves the model empty and the card hidden. Failures are silent.
@MainActor
@Observable
final class AIAssistantsViewModel {
    /// Totals reports loaded with the card; the ranked lists load only when opened.
    static let maxTotalsReports = 2
    static let maxTiles = 4

    /// One number of the card. The title is the server's own metric name.
    struct Tile: Identifiable, Equatable {
        let id: String
        let title: String
        let value: Double
        let isPercent: Bool
    }

    let appState: AppState
    let profileID: UUID
    let site: MatomoSite
    let range: DashboardRange
    /// Segment definition the numbers are filtered by; `nil` for all visits.
    let segment: String?

    private struct LoadedTotals {
        let report: ReportMetadata
        let totals: ReportTotals
    }

    private struct Answer {
        let generation: UInt
        /// `nil`: the server has no numbers for this report, or refused it.
        let totals: ReportTotals?
    }

    /// Totals reports of the current report list, at most two, and the newest usable answer to each.
    private var totalsReports: [ReportMetadata] = []
    private var answers: [String: Answer] = [:]
    private(set) var descriptors: [BreakdownDescriptor] = []

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private var loadGeneration: UInt = 0
    /// The load whose report list is on screen; 0 for none or a fallback, which any server answer replaces.
    @ObservationIgnored
    private var reportListGeneration: UInt = 0

    init(
        appState: AppState,
        profileID: UUID,
        site: MatomoSite,
        range: DashboardRange,
        segment: String? = nil,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.range = range
        self.segment = (segment?.isEmpty ?? true) ? nil : segment
        self.nowProvider = nowProvider
    }

    private var loaded: [LoadedTotals] {
        totalsReports.compactMap { report in
            answers[Self.key(of: report)]?.totals.map { LoadedTotals(report: report, totals: $0) }
        }
    }

    private static func key(of report: ReportMetadata) -> String {
        report.method + report.parameters.sorted { $0.key < $1.key }.map { "&\($0.key)=\($0.value)" }.joined()
    }

    /// Totals reports that returned at least one number, at most two.
    var totals: [ReportTotals] { loaded.map(\.totals) }

    var hasContent: Bool { !tiles.isEmpty || !descriptors.isEmpty }

    /// Up to four numbers: each report's main count (AI agent visits, chatbot requests), then acquired visits,
    /// other counts and percentages, taken in turn from the reports. Left out: people's numbers next to the AI
    /// ones, and numbers whose unit the server doesn't tell (durations, sizes, scores).
    var tiles: [Tile] {
        struct Candidate {
            let report: ReportMetadata
            let value: ReportTotals.Value
            let rank: Int
        }
        var queues = loaded.map { entry in
            entry.totals.values
                .compactMap { value in
                    Self.tileRank(of: value, in: entry.report).map { Candidate(report: entry.report, value: value, rank: $0) }
                }
                .enumerated()
                .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .map(\.element)
        }
        var chosen: [Candidate] = []
        var taken = queues.map { _ in 0 }
        while chosen.count < Self.maxTiles, let next = queues.indices
            .filter({ !queues[$0].isEmpty })
            .min(by: { (queues[$0][0].rank, taken[$0]) < (queues[$1][0].rank, taken[$1]) })
        {
            chosen.append(queues[next].removeFirst())
            taken[next] += 1
        }
        let nameCounts = Dictionary(chosen.map { ($0.value.name, 1) }, uniquingKeysWith: +)
        return chosen.map { entry in
            // Two reports may both call a number "Visits": the report's name tells them apart.
            let isAmbiguous = (nameCounts[entry.value.name] ?? 0) > 1
            let percentage = entry.value.percentage
            return Tile(
                id: "\(entry.report.method).\(entry.value.key)",
                title: Self.title(isAmbiguous ? "\(entry.report.name) · \(entry.value.name)" : entry.value.name, of: entry.report),
                value: percentage ?? entry.value.value,
                isPercent: percentage != nil
            )
        }
    }

    /// The chatbot plugin calls its numbers just "Requests" or "Acquired visits"; next to the site's own
    /// numbers a tile has to say whose they are.
    private static func title(_ name: String, of report: ReportMetadata) -> String {
        guard report.module == "BotTracking", !name.localizedCaseInsensitiveContains("chatbot") else {
            return name
        }
        return String(localized: "AI chatbots · \(name)")
    }

    private static func tileRank(of value: ReportTotals.Value, in report: ReportMetadata) -> Int? {
        if ReportMetadata.isHumanColumn(value.key) { return nil }
        if value.percentage != nil { return 3 }
        guard ReportMetadata.isCountColumn(value.key) else { return nil }
        if value.key == report.valueColumn { return 0 }
        return value.key.lowercased().contains("acquired") ? 1 : 2
    }

    /// The first totals report of each plugin, then more in server order, at most two.
    static func eagerTotalsReports(from reports: [ReportMetadata], modules: Set<String>) -> [ReportMetadata] {
        let all = ServerReportCatalog.totals(from: reports, modules: modules)
        var seen = Set<String>()
        var first: [ReportMetadata] = []
        var others: [ReportMetadata] = []
        for report in all {
            if seen.insert(report.module).inserted {
                first.append(report)
            } else {
                others.append(report)
            }
        }
        return Array((first + others).prefix(maxTotalsReports))
    }

    /// - Parameter forceRefresh: asks the server for its report list even when the cached one is recent.
    func load(forceRefresh: Bool = false) async {
        guard !Task.isCancelled else {
            return
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            let demo = DemoDataProvider.aiReports(siteID: site.id, range: range, segment: segment, now: nowProvider())
            totalsReports = demo.reports
            answers = Dictionary(uniqueKeysWithValues: zip(demo.reports, demo.totals).map {
                (Self.key(of: $0), Answer(generation: generation, totals: $1))
            })
            descriptors = demo.descriptors
            return
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return
        }
        // The lists don't wait for the numbers.
        switch await appState.reportList(
            profile: profile, token: token, siteID: site.id, forceRefresh: forceRefresh, now: nowProvider
        ) {
        case let .current(reports)? where generation > reportListGeneration:
            reportListGeneration = generation
            show(reports)
        case let .fallback(reports)? where reportListGeneration == 0:
            show(reports)
        default:
            break
        }

        let wanted = totalsReports
        let results = await fetchTotals(wanted, profile: profile, token: token)
        // The newest usable answer wins, whatever order they arrive in. A dropped connection or a cancelled
        // load is no answer: it leaves the numbers alone. A refusal removes them.
        for (report, result) in zip(wanted, results) where generation > answers[Self.key(of: report)]?.generation ?? 0 {
            switch result {
            case let .success(totals):
                answers[Self.key(of: report)] = Answer(generation: generation, totals: totals.values.isEmpty ? nil : totals)
            case let .failure(error) where BreakdownCatalog.isUnavailable(error):
                answers[Self.key(of: report)] = Answer(generation: generation, totals: nil)
            case .failure:
                break
            }
        }
    }

    /// Shows the lists of the cached report list, whatever its age, without a request. What is loaded stays.
    func showCachedReports() {
        guard reportListGeneration == 0,
              let cached = appState.snapshotCache.loadStaleReportMetadata(profileID: profileID, siteID: site.id)
        else {
            return
        }
        show(cached.reports)
    }

    private func show(_ reports: [ReportMetadata]) {
        let modules = ServerReportCatalog.aiModules(segment: segment)
        descriptors = ServerReportCatalog.descriptors(from: reports, modules: modules, group: .ai)
        totalsReports = Self.eagerTotalsReports(from: reports, modules: modules)
    }

    /// One answer per report, in order; a failing report never affects the other.
    private func fetchTotals(
        _ reports: [ReportMetadata], profile: ServerProfile, token: String
    ) async -> [Result<ReportTotals, Error>] {
        let appState = appState
        let siteID = site.id
        let query = range.summaryQuery
        let segment = segment
        return await withTaskGroup(of: (Int, Result<ReportTotals, Error>).self) { group in
            for (index, report) in reports.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await appState.ask(profile, token: token) {
                            try await $0.reportTotals(
                                report, profile: profile, token: token, siteID: siteID,
                                period: query.period, date: query.date, segment: segment
                            )
                        }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var answers: [Int: Result<ReportTotals, Error>] = [:]
            for await (index, answer) in group {
                answers[index] = answer
            }
            return reports.indices.map { answers[$0] ?? .failure(CancellationError()) }
        }
    }
}
