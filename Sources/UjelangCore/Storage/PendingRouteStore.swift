import Foundation

/// `pending-route.json` in the shared container: the link the Control Center button wants the app to open. The
/// button's intent may run in the app or in the widget extension, so it is handed over as a file.
public struct PendingRouteStore: Sendable {
    public static let fileName = "pending-route.json"
    /// An older link is left over from a tap that never opened the app.
    public static let lifetime: TimeInterval = 60

    /// Posted in the process that saved a link.
    public static let didSave = Notification.Name("PendingRouteStore.didSave")

    public struct PendingRoute: Sendable, Equatable {
        public let route: DeepLinkRoute
        public let savedAt: Date
    }

    private struct Entry: Codable {
        let url: String
        let savedAt: Date
    }

    public let fileURL: URL

    public init(containerURL: URL) {
        self.fileURL = containerURL.appendingPathComponent(Self.fileName)
    }

    /// Replaces a link that is still waiting.
    public func save(url: URL, now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Entry(url: url.absoluteString, savedAt: now)).write(to: fileURL, options: .atomic)
    }

    /// Returns the waiting link once. Whatever is in the file is gone afterwards: a link the app doesn't know, one
    /// that is too old or from the future, or something unreadable counts as none.
    public func take(now: Date = Date()) -> PendingRoute? {
        // Moving the file succeeds for one caller only.
        let taken = fileURL.deletingLastPathComponent().appendingPathComponent("\(Self.fileName).\(UUID().uuidString)")
        guard (try? FileManager.default.moveItem(at: fileURL, to: taken)) != nil else {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: taken) }
        guard let data = try? Data(contentsOf: taken),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              (0 ..< Self.lifetime).contains(now.timeIntervalSince(entry.savedAt)),
              let route = URL(string: entry.url).flatMap(DeepLinkRoute.init(url:))
        else {
            return nil
        }
        return PendingRoute(route: route, savedAt: entry.savedAt)
    }

    public func discard() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

extension ProfileRegistryState {
    /// The overview the app shows now; `nil` before a server is set up, when it shows the welcome screen.
    public var overviewRoute: DeepLinkRoute? {
        if isDemoMode {
            return .overview(profileID: DemoDataProvider.demoProfileID)
        }
        let shown = profiles.first { $0.id == activeProfileID } ?? profiles.first
        return shown.map { .overview(profileID: $0.id) }
    }
}
