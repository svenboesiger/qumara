import Foundation

/// The Apple Account whose iCloud this device uses, or a stand-in for tests.
public protocol CloudAccount: Sendable {
    /// Tells accounts apart and says nothing about them. `nil` when unknown: signed out, or iCloud Drive is off.
    var identity: Data? { get }
    /// Whether the account is still the one that had `identity`.
    func matches(_ identity: Data?) -> Bool
}

extension CloudAccount {
    public func matches(_ identity: Data?) -> Bool { identity == self.identity }
}

/// Thread-safe `CloudAccount` for tests.
public final class InMemoryCloudAccount: CloudAccount, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    public init(_ identity: Data? = nil) { value = identity }

    public var identity: Data? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
