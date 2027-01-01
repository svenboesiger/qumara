import Foundation
import Observation
import UjelangCore

/// "Year in Review" of one site: one of two years, always with all visits. A year read today is reused for a day;
/// a year the server can't give now is shown as it was read last.
@MainActor
@Observable
final class YearInReviewViewModel: Identifiable {
    typealias Status = BreakdownViewModel.Status

    let appState: AppState
    let profileID: UUID
    let site: MatomoSite
    /// The day the sheet was opened, in the site's time zone.
    let today: DayStamp

    private(set) var year: Int
    /// The figures of `year`; `nil` until loaded.
    private(set) var review: YearInReview?
    /// `.unavailable` when the server doesn't give the visits, `.failed` also with older figures on screen.
    private(set) var status: Status = .idle
    /// Changes when something is to be loaded: another year, or the same once more.
    private(set) var loadRequest: UInt = 0
    /// The years known to have visits.
    private var yearsWithVisits: Set<Int> = []
    var format: YearInReviewContent.Format = .story
    var showsSiteName = true

    @ObservationIgnored
    private var hasChosenYear = false
    @ObservationIgnored
    private var asksAgain = false
    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    /// The newest load; an older one still running changes nothing.
    @ObservationIgnored
    private var generation: UInt = 0

    init(
        appState: AppState, profileID: UUID, site: MatomoSite, nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.profileID = profileID
        self.site = site
        self.nowProvider = nowProvider
        today = DayStamp(date: nowProvider(), calendar: site.calendar)
        year = YearInReview.defaultYear(today: today)
    }

    /// The years to switch between; fewer than two when only one has visits.
    var selectableYears: [Int] {
        YearInReview.offeredYears(today: today).filter(yearsWithVisits.contains)
    }

    var hasNoVisits: Bool {
        review?.visits == 0
    }

    /// The picture as it is chosen; `nil` without figures.
    func content(isDark: Bool) -> YearInReviewContent? {
        guard let review, review.visits > 0 else {
            return nil
        }
        return YearInReviewContent(
            review: review, siteName: showsSiteName ? site.name : nil, currencyCode: site.currency, format: format, isDark: isDark
        )
    }

    func select(_ newYear: Int) {
        guard newYear != year else {
            return
        }
        hasChosenYear = true
        year = newYear
        review = nil
        status = .idle
        loadRequest &+= 1
    }

    func retry() {
        asksAgain = true
        loadRequest &+= 1
    }

    /// Loads `year`. When the year the sheet opens with has no visits but the other one has, that one is shown.
    func load() async {
        generation &+= 1
        let generation = generation
        await loadYear(generation)
        if generation == self.generation, !hasChosenYear, hasNoVisits, let other = selectableYears.last, other != year {
            year = other
            review = nil
            await loadYear(generation)
        }
    }

    private func loadYear(_ generation: UInt) async {
        let year = year
        if profileID == DemoDataProvider.demoProfileID || appState.isDemoMode {
            return show(DemoDataProvider.yearInReview(siteID: site.id, year: year, now: nowProvider()))
        }
        let cache = appState.snapshotCache
        let skipsCache = asksAgain
        asksAgain = false
        if !skipsCache,
           let cached = cache.loadYearInReview(profileID: profileID, siteID: site.id, year: year, today: today, now: nowProvider())
        {
            return show(cached)
        }
        guard let profile = appState.profiles.first(where: { $0.id == profileID }) else {
            return fail(String(localized: "Server profile not found."))
        }
        let token = (try? appState.tokenStore.loadToken(for: profile))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            return fail(appState.missingTokenMessage(for: profile))
        }

        let before = status
        status = .loading
        let site = site
        let today = today
        let now = nowProvider()
        do {
            let loaded = try await appState.ask(profile, token: token) {
                try await $0.yearInReview(profile: profile, token: token, site: site, year: year, today: today, now: now)
            }
            guard generation == self.generation else {
                return
            }
            try Task.checkCancellation()
            // One with a gap is asked for again the next time; one without visits may have some by then.
            if !loaded.hasGaps, loaded.visits > 0 {
                try? cache.saveYearInReview(loaded, profileID: profileID)
            }
            show(loaded)
        } catch {
            guard generation == self.generation else {
                return
            }
            if error is CancellationError || Task.isCancelled {
                // The sheet closed, or the server was edited: what was on screen stays as it was.
                status = before
            } else if BreakdownCatalog.isUnavailable(error) {
                review = nil
                status = .unavailable
            } else {
                fail(appState.recordRedactedFailure(error, profile: profile, token: token))
            }
        }
    }

    private func show(_ loaded: YearInReview) {
        review = loaded
        yearsWithVisits.formUnion(loaded.yearsWithVisits)
        status = .loaded
    }

    /// The figures read last stay, or come, on screen; the sheet says from when they are.
    private func fail(_ message: String) {
        if review == nil, let stale = appState.snapshotCache.loadStaleYearInReview(profileID: profileID, siteID: site.id, year: year) {
            review = stale
            yearsWithVisits.formUnion(stale.yearsWithVisits)
        }
        status = .failed(message)
    }
}
