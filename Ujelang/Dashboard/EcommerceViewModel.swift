import Foundation
import Observation
import UjelangCore

/// The ecommerce screen: the shop's numbers for one site, range and segment, and three product lists, each
/// loaded when it is selected for the first time. A failing list never affects the numbers or the others.
@MainActor
@Observable
final class EcommerceViewModel {
    struct ProductList {
        var rows: [ProductRow] = []
        /// `.idle` until selected; also after a refresh, for the lists that were not on screen.
        var status: BreakdownViewModel.Status = .idle
    }

    let appState: AppState
    let site: MatomoSite
    private(set) var snapshot: EcommerceSnapshot
    /// Why the last refresh of the numbers failed; the ones on screen are older then.
    private(set) var summaryMessage: String?
    var dimension: ProductDimension = .name
    private var lists: [ProductDimension: ProductList] = [:]

    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    /// The newest load of each list; an older one still running changes nothing.
    @ObservationIgnored
    private var generations: [ProductDimension: UInt] = [:]
    /// `AppState.foregroundRefreshNonce` as of the numbers on screen.
    @ObservationIgnored
    private var loadedNonce: UInt

    init(
        appState: AppState, site: MatomoSite, snapshot: EcommerceSnapshot,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.appState = appState
        self.site = site
        self.snapshot = snapshot
        self.nowProvider = nowProvider
        loadedNonce = appState.foregroundRefreshNonce
    }

    func list(_ dimension: ProductDimension) -> ProductList {
        lists[dimension] ?? ProductList()
    }

    private var isDemoProfile: Bool {
        snapshot.profileID == DemoDataProvider.demoProfileID || appState.isDemoMode
    }

    private var credentials: (profile: ServerProfile, token: String)? {
        guard let profile = appState.profiles.first(where: { $0.id == snapshot.profileID }),
              let token = (try? appState.tokenStore.loadToken(for: profile))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return nil
        }
        return (profile, token)
    }

    /// Call when the screen appears, when another list is selected and when the app comes back
    /// (`foregroundRefreshNonce`): only then the numbers are asked for again, too.
    func load() async {
        let nonce = appState.foregroundRefreshNonce
        guard nonce != loadedNonce else {
            return await loadProducts(dimension)
        }
        await refresh()
        if !Task.isCancelled {
            loadedNonce = nonce
        }
    }

    private var missingTokenMessage: String {
        appState.profiles.first { $0.id == snapshot.profileID }.map(appState.missingTokenMessage)
            ?? String(localized: "Server profile not found.")
    }

    /// Loads a list on its first selection, the cached rows first; does nothing once it is loaded.
    func loadProducts(_ dimension: ProductDimension) async {
        guard !Task.isCancelled else {
            return
        }
        switch list(dimension).status {
        case .loaded, .unavailable: return
        case .idle, .loading, .failed: break
        }
        if isFromAnEarlierDay {
            lists[dimension, default: ProductList()].status = .loading
            guard await refreshSummary(), !isFromAnEarlierDay else {
                keepOlderRows(dimension)
                return
            }
        }
        await fetchProducts(dimension)
    }

    /// The numbers were loaded before the site's midnight. Products asked for now would be those of another day.
    private var isFromAnEarlierDay: Bool {
        !site.calendar.isDate(snapshot.fetchedAt, inSameDayAs: nowProvider())
    }

    /// The numbers on screen couldn't be refreshed, so the list stays with their day, too.
    private func keepOlderRows(_ dimension: ProductDimension) {
        var current = list(dimension)
        if current.rows.isEmpty {
            current.rows = cachedRows(dimension)
        }
        // Without a message it was cancelled: the list loads when it is selected again.
        current.status = Task.isCancelled ? .idle : summaryMessage.map { .failed($0) } ?? .idle
        lists[dimension] = current
    }

    private func cachedRows(_ dimension: ProductDimension) -> [ProductRow] {
        appState.snapshotCache.loadEcommerce(
            profileID: snapshot.profileID, siteID: site.id, range: snapshot.range, segment: snapshot.segment
        )?.products[dimension] ?? []
    }

    /// Pull to refresh: the numbers and the list on screen. The other lists load again when selected.
    func refresh() async {
        guard await refreshSummary() else {
            return
        }
        let selected = dimension
        for other in ProductDimension.allCases where other != selected {
            lists[other]?.status = .idle
        }
        if isFromAnEarlierDay {
            keepOlderRows(selected)
        } else {
            await fetchProducts(selected)
        }
    }

    /// Returns `false` when asking for more is pointless: cancelled, no token or a refused one, no server, or
    /// no ecommerce reports there.
    private func refreshSummary() async -> Bool {
        if isDemoProfile {
            show(DemoDataProvider.ecommerceSnapshot(
                siteID: site.id, range: snapshot.range, segment: snapshot.segment, now: nowProvider()
            ) ?? snapshot)
            return true
        }
        guard let (profile, token) = credentials else {
            summaryMessage = missingTokenMessage
            return false
        }
        let query = snapshot.range.summaryQuery
        do {
            let summary = try await appState.ask(profile, token: token) { [site, segment = snapshot.segment] in
                try await $0.ecommerceSummary(
                    profile: profile, token: token, siteID: site.id, period: query.period, date: query.date, segment: segment
                )
            }
            try Task.checkCancellation()
            show(EcommerceSnapshot(
                profileID: snapshot.profileID, siteID: site.id, range: snapshot.range, segment: snapshot.segment,
                summary: summary, fetchedAt: nowProvider()
            ))
            summaryMessage = nil
            save(products: [:])
            return true
        } catch {
            if error is CancellationError || Task.isCancelled {
                return false
            }
            summaryMessage = appState.recordRedactedFailure(error, profile: profile, token: token)
            return !BreakdownCatalog.isUnavailable(error) && (error as? MatomoError)?.stopsFurtherRequests != true
        }
    }

    private func show(_ newer: EcommerceSnapshot) {
        if !site.calendar.isDate(snapshot.fetchedAt, inSameDayAs: newer.fetchedAt) {
            // Products of another day don't belong under today's totals.
            lists = [:]
        }
        snapshot = newer
    }

    private func fetchProducts(_ dimension: ProductDimension) async {
        let generation = (generations[dimension] ?? 0) &+ 1
        generations[dimension] = generation
        let range = snapshot.range
        let segment = snapshot.segment
        if isDemoProfile {
            lists[dimension] = ProductList(
                rows: DemoDataProvider.products(dimension, siteID: site.id, range: range, segment: segment, now: nowProvider()),
                status: .loaded
            )
            return
        }
        var current = list(dimension)
        if current.rows.isEmpty {
            current.rows = cachedRows(dimension)
        }
        guard let (profile, token) = credentials else {
            current.status = .failed(missingTokenMessage)
            lists[dimension] = current
            return
        }
        current.status = .loading
        lists[dimension] = current
        let query = range.summaryQuery
        do {
            let rows = try await appState.ask(profile, token: token) { [site] in
                try await $0.products(
                    dimension, profile: profile, token: token, siteID: site.id,
                    period: query.period, date: query.date, segment: segment
                )
            }
            try Task.checkCancellation()
            guard generation == generations[dimension] else {
                return
            }
            lists[dimension] = ProductList(rows: rows, status: .loaded)
            save(products: [dimension: rows])
        } catch {
            guard generation == generations[dimension] else {
                return
            }
            if error is CancellationError || Task.isCancelled {
                // Another list was selected: this one loads when it is selected again.
                lists[dimension]?.status = .idle
            } else if BreakdownCatalog.isUnavailable(error) {
                lists[dimension] = ProductList(status: .unavailable)
            } else {
                lists[dimension]?.status = .failed(appState.recordRedactedFailure(error, profile: profile, token: token))
            }
        }
    }

    /// Adds `products` to the cached file, next to the newest numbers: the dashboard may have saved some since.
    private func save(products: [ProductDimension: [ProductRow]]) {
        let cache = appState.snapshotCache
        let cached = cache.loadEcommerce(
            profileID: snapshot.profileID, siteID: site.id, range: snapshot.range, segment: snapshot.segment
        )
        let newest = cached.flatMap { $0.fetchedAt > snapshot.fetchedAt ? $0 : nil } ?? snapshot
        try? cache.saveEcommerce(EcommerceSnapshot(
            profileID: snapshot.profileID, siteID: site.id, range: snapshot.range, segment: snapshot.segment,
            summary: newest.summary, products: products, fetchedAt: newest.fetchedAt
        ), calendar: site.calendar)
    }
}
