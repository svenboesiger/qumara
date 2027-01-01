import Foundation

/// One widget refresh that ended without fresh data.
public struct WidgetDiagnosticEntry: Codable, Sendable, Equatable {
    /// `"site"`, `"topSites"`, `"siri"`, `"goals"` or `"live"`.
    public let kind: String
    public let profileHost: String
    /// Error text with every known token and token-like value removed.
    public let redactedError: String
    public let at: Date

    public init(kind: String, profileHost: String, redactedError: String, at: Date) {
        self.kind = kind
        self.profileHost = profileHost
        self.redactedError = redactedError
        self.at = at
    }
}

/// `widget-diagnostics.json` in the shared container: the newest widget failures (at most `limit`),
/// written by the widget, read by the app's redacted diagnostics.
public struct WidgetDiagnosticsLog: Sendable {
    public static let fileName = "widget-diagnostics.json"
    public static let limit = 5

    public let fileURL: URL

    public init(containerURL: URL) {
        self.fileURL = containerURL.appendingPathComponent(Self.fileName)
    }

    /// Newest first; empty when the file is missing or unreadable.
    public func load() -> [WidgetDiagnosticEntry] {
        guard let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([WidgetDiagnosticEntry].self, from: data)) ?? []
    }

    /// Adds `entry` (its error text is redacted again here, with `knownTokens`) and keeps the newest `limit`.
    public func record(_ entry: WidgetDiagnosticEntry, knownTokens: [String] = []) {
        let redacted = WidgetDiagnosticEntry(
            kind: entry.kind,
            profileHost: entry.profileHost,
            redactedError: TokenRedactor.redact(entry.redactedError, knownTokens: knownTokens),
            at: entry.at
        )
        write(Array(([redacted] + load()).sorted { $0.at > $1.at }.prefix(Self.limit)))
    }

    /// For a deleted server: nothing of it stays, not even its address.
    public func removeEntries(host: String) {
        let entries = load()
        let kept = entries.filter { $0.profileHost != host }
        if kept.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
        } else if kept.count < entries.count {
            write(kept)
        }
    }

    private func write(_ entries: [WidgetDiagnosticEntry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries) else {
            return
        }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }
}
