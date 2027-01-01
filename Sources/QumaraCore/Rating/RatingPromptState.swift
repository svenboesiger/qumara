import Foundation

/// When the app may ask for an App Store rating: after it has been useful on several days, and rarely. The system
/// has limits of its own (three times in 365 days, and an off switch in Settings) and decides whether anything is shown.
public struct RatingPromptState: Codable, Sendable, Equatable {
    /// Days with numbers from one's own server before the first question, and again before the next one.
    public static let requiredDays = 5
    /// Days between the first of them and the question, so that a busy first week alone is not enough.
    public static let requiredSpan = 7
    /// Days between two questions, which also need a new version of the app.
    public static let pause = 120

    public private(set) var firstDay: DayStamp?
    public private(set) var lastDay: DayStamp?
    /// How many different days since `firstDay`, or since the last question.
    public private(set) var dayCount = 0
    public private(set) var askedDay: DayStamp?
    public private(set) var askedVersion: String?

    public init() {}

    /// Whether that changed anything: a day counts once.
    @discardableResult
    public mutating func noteUse(on day: DayStamp) -> Bool {
        if let lastDay, day <= lastDay {
            return false
        }
        firstDay = firstDay ?? day
        lastDay = day
        dayCount += 1
        return true
    }

    public func shouldAsk(on day: DayStamp, version: String) -> Bool {
        guard dayCount >= Self.requiredDays, let firstDay, firstDay.days(to: day) >= Self.requiredSpan else {
            return false
        }
        guard let askedDay else {
            return true
        }
        return askedVersion != version && askedDay.days(to: day) >= Self.pause
    }

    public mutating func noteQuestion(on day: DayStamp, version: String) {
        askedDay = day
        askedVersion = version
        firstDay = nil
        lastDay = nil
        dayCount = 0
    }
}
