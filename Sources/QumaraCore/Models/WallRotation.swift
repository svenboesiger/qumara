import Foundation

/// Which sites the wall display shows, per server. Kept on this device.
public struct WallSettings: Codable, Sendable, Equatable {
    /// Stored by raw value.
    public enum Scope: String, Codable, Sendable, CaseIterable {
        /// The sites with the most visits today.
        case top
        case favourites
        /// `chosenSiteIDs`, in that order.
        case chosen
    }

    public var scope: Scope = .top
    /// Kept while another scope is selected, so that the choice is still there afterwards.
    public var chosenSiteIDs: [Int] = []

    public init(scope: Scope = .top, chosenSiteIDs: [Int] = []) {
        self.scope = scope
        self.chosenSiteIDs = chosenSiteIDs
    }

    private enum CodingKeys: String, CodingKey {
        case scope, chosenSiteIDs
    }

    /// Whatever can't be read is the default: a scope a later version wrote must not cost the chosen sites.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scope = (try? container.decodeIfPresent(Scope.self, forKey: .scope)) ?? .top
        chosenSiteIDs = (try? container.decodeIfPresent([Int].self, forKey: .chosenSiteIDs)) ?? []
    }
}

/// Whether the wall display is in front of someone: what its screen knows of itself, the window and the app. The
/// wall asks the server and keeps the screen on only while `runs` says so.
public struct WallPresence: Equatable, Sendable {
    /// The wall's screen is shown: not yet closed, not gone with its window.
    public var isOnScreen: Bool
    /// The scene says it is in the background.
    public var isSceneInBackground: Bool
    /// The app says it is in the background.
    public var isAppInBackground: Bool
    /// The app is active: nothing of the system lies over it (Control Center, the app switcher, a call), and on a Mac
    /// it is the app in front.
    public var isAppActive: Bool

    public init(
        isOnScreen: Bool = true, isSceneInBackground: Bool = false, isAppInBackground: Bool = false, isAppActive: Bool = true
    ) {
        self.isOnScreen = isOnScreen
        self.isSceneInBackground = isSceneInBackground
        self.isAppInBackground = isAppInBackground
        self.isAppActive = isAppActive
    }

    /// On iPhone and iPad the wall runs while the app is active. On a Mac it goes on while another app is in front,
    /// as on a second screen, and stops only in the background.
    public func runs(onMac: Bool) -> Bool {
        guard isOnScreen, !isSceneInBackground, !isAppInBackground else {
            return false
        }
        return onMac || isAppActive
    }
}

/// What the wall display shows when: its sites, the site of the moment, and where the content stands on the screen.
/// Nothing in here reads a clock or asks a server.
public enum WallRotation {
    /// How long one site shows.
    public static let pageSeconds = 20
    public static let maximumSites = 12
    /// How often the visitors of the last 30 minutes of the showing site are asked for.
    public static let liveRefreshSeconds = 30
    /// How often today's visits of all sites, and the hours and pages of a site, are asked for.
    public static let summaryRefreshSeconds = 300
    /// A number whose answer is older than this, beyond the time between two answers, is shown with its time.
    public static let staleSeconds = 120
    /// How long a site's "no" for one report is kept before the server is asked for it again.
    public static let unavailableRetrySeconds = 1800
    /// How far the content moves from its place, in points, in each direction.
    public static let maximumShift = 8

    /// The sites to show, `maximumSites` at most.
    /// - `top`: busiest first; equal sites keep the order of `all`.
    /// - `favourites`: the favourites among `all`, busiest first.
    /// - `chosen`: the chosen sites among `all`, in the chosen order, each once.
    ///
    /// Sites that `all` does not have are dropped: the server does not list them (any more). When nothing is left,
    /// the wall shows the busiest sites instead of nothing.
    public static func sites(all: [SiteOverviewItem], favourites: [Int], settings: WallSettings) -> [SiteOverviewItem] {
        let top = all.enumerated()
            .sorted { ($1.element.visits, $0.offset) < ($0.element.visits, $1.offset) }
            .map(\.element)
        let picked: [SiteOverviewItem]
        switch settings.scope {
        case .top:
            picked = top
        case .favourites:
            let chosen = Set(favourites)
            picked = top.filter { chosen.contains($0.id) }
        case .chosen:
            var seen: Set<Int> = []
            picked = settings.chosenSiteIDs.compactMap { id in
                seen.insert(id).inserted ? all.first { $0.id == id } : nil
            }
        }
        return Array((picked.isEmpty ? top : picked).prefix(maximumSites))
    }

    /// The place in the list of the site that shows at `now`, when the first one showed at `startedAt`: the next one
    /// every `pageSeconds`, and the first again after the last. 0 for one site or none, and for a clock that was set back.
    public static func index(startedAt: Date, now: Date, count: Int) -> Int {
        let elapsed = now.timeIntervalSince(startedAt)
        guard count > 1, elapsed > 0, elapsed.isFinite else {
            return 0
        }
        let pages = (elapsed / Double(pageSeconds)).rounded(.down)
        return Int(pages.truncatingRemainder(dividingBy: Double(count)))
    }

    /// How far the content stands from its place at `now`, so that nothing burns into the screen: both within
    /// `maximumShift`, and another pair in every minute. `dx` goes back and forth once in 32 minutes and `dy` once in
    /// 28, so the content is in the same place again after 224 minutes.
    public static func shift(now: Date) -> (dx: Int, dy: Int) {
        let seconds = now.timeIntervalSince1970
        guard seconds.isFinite, abs(seconds) < 1e15 else {
            return (0, 0)
        }
        let minute = Int((seconds / 60).rounded(.down))
        return (wave(minute, reach: maximumShift), wave(minute, reach: maximumShift - 1))
    }

    /// −reach … reach … −reach in steps of 1.
    private static func wave(_ step: Int, reach: Int) -> Int {
        let period = 4 * reach
        let place = ((step % period) + period) % period
        return place <= 2 * reach ? place - reach : 3 * reach - place
    }
}

/// `wall-<profileUUID>.json` in the shared container, one file per server (Demo Mode has its own ID). Only the app
/// reads and writes it; it is not synced and goes with its server.
public struct WallSettingsStore: Sendable {
    private let containerURL: URL

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    private func fileURL(_ profileID: UUID) -> URL {
        containerURL.appendingPathComponent("wall-\(profileID.uuidString).json")
    }

    /// The default when there is no file, or it can't be read.
    public func load(profileID: UUID) -> WallSettings {
        guard let data = try? Data(contentsOf: fileURL(profileID)) else {
            return WallSettings()
        }
        return (try? JSONDecoder().decode(WallSettings.self, from: data)) ?? WallSettings()
    }

    public func save(_ settings: WallSettings, profileID: UUID) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(settings).write(to: fileURL(profileID), options: .atomic)
    }

    /// Removes the server's file; nothing happens when there is none.
    public func removeAll(for profileID: UUID) throws {
        do {
            try FileManager.default.removeItem(at: fileURL(profileID))
        } catch CocoaError.fileNoSuchFile {
            // Removed already.
        }
    }
}
