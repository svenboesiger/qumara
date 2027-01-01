import Foundation
import UjelangCore

/// Alert checks while the app is open, for the Mac: it has no background refresh. Checks when the app becomes
/// active and every half hour after the last check, whichever comes first; more often only when alerts are turned on,
/// because Matomo locks out an address that keeps asking with a refused token.
@MainActor
final class OpenAppAlertChecks {
    /// Between a check and one because alerts were turned on.
    static let minimumPause: TimeInterval = 60

    private let isNeeded: () -> Bool
    private let check: () async -> Void
    private let store: LastAlertCheck?
    private let keepRunning: (Bool) -> Void
    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private var lastCheck: Date?
    /// The Mac may sleep in the middle of a check.
    private var isChecking = false
    private var isKeptRunning: Bool?

    /// `lastCheck` remembers the time beyond quitting. `keepRunning` is told whether there is anything to check, when
    /// that changes.
    init(
        isNeeded: @escaping () -> Bool,
        check: @escaping () async -> Void,
        lastCheck store: LastAlertCheck? = nil,
        keepRunning: @escaping (Bool) -> Void = { _ in },
        now: @escaping () -> Date = { Date() },
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.isNeeded = isNeeded
        self.check = check
        self.store = store
        self.keepRunning = keepRunning
        self.now = now
        self.sleep = sleep
        lastCheck = store?.load()
    }

    /// Checks unless the last check is less than half an hour old, one is still running, or there is nothing to check.
    func checkIfDue() async {
        await check(ifOlderThan: BackgroundRefresher.minimumInterval)
    }

    /// The first alert or the weekly summary was turned on: checks now, or a minute after the last check.
    func turnedOn() async {
        needsChanged()
        let wait = time(until: Self.minimumPause)
        if wait > 0 {
            do { try await sleep(wait) } catch { return }
        }
        await check(ifOlderThan: Self.minimumPause)
    }

    /// Alerts or the server may have changed.
    func needsChanged() {
        let isNeeded = isNeeded()
        if isNeeded != isKeptRunning {
            isKeptRunning = isNeeded
            keepRunning(isNeeded)
        }
    }

    /// Goes on until its task is cancelled.
    func run() async {
        while !Task.isCancelled {
            await checkIfDue()
            // With nothing to check it looks again in half an hour.
            let wait = time(until: BackgroundRefresher.minimumInterval)
            do { try await sleep(wait > 0 ? wait : BackgroundRefresher.minimumInterval) } catch { return }
        }
    }

    private func check(ifOlderThan age: TimeInterval) async {
        needsChanged()
        guard !isChecking, time(until: age) <= 0, isNeeded() else { return }
        isChecking = true
        defer { isChecking = false }
        let start = now()
        lastCheck = start
        store?.save(start)
        await check()
    }

    /// Until the last check is that old.
    private func time(until age: TimeInterval) -> TimeInterval {
        guard let lastCheck else { return 0 }
        let current = now().timeIntervalSince(lastCheck)
        // Negative after the clock was set back.
        return current < 0 ? 0 : age - current
    }
}

/// The time of the last check, in a file of its own beside the app's other data.
struct LastAlertCheck {
    let containerURL: URL

    private var fileURL: URL { containerURL.appendingPathComponent("last-alert-check.json") }

    func load() -> Date? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode([Date].self, from: data).first
    }

    /// Without the file the next start checks again, no more.
    func save(_ date: Date) {
        try? FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try? JSONEncoder().encode([date]).write(to: fileURL, options: .atomic)
    }
}
