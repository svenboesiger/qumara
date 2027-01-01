import Foundation

private let redactedPlaceholder = "<redacted>"

/// One visit of Matomo's visits log (`Live.getLastVisitsDetails`).
///
/// Personal data: it is held in memory while the visitor log is open and goes nowhere else. The type is
/// `Decodable` only, so it cannot be written to a cache or payload by accident, and its descriptions and
/// mirror leave the address, the identifiers and the steps' contents out.
public struct VisitLogEntry: Decodable, Sendable, Identifiable, Equatable {
    /// `idVisit`
    public let id: String
    public let lastActionAt: Date
    public let durationSeconds: Int?
    public let actionCount: Int
    public let countryCode: String?
    public let country: String?
    public let city: String?
    public let referrerTypeName: String?
    public let referrerName: String?
    /// The server's own name for the device type, in the server's language.
    public let deviceType: String?
    public let browserName: String?
    public let osName: String?
    /// `visitorType` is "returning" or "returningCustomer".
    public let isReturning: Bool
    public let goalConversions: Int
    /// As sent, so it may be anonymised ("203.0.0.0"); `nil` when the server sends nothing.
    public let ipAddress: String?
    public let visitorID: String?
    public let userID: String?
    public let steps: [VisitLogStep]

    init(
        id: String, lastActionAt: Date, durationSeconds: Int?, actionCount: Int, countryCode: String?, country: String?,
        city: String?, referrerTypeName: String?, referrerName: String?, deviceType: String?, browserName: String?,
        osName: String?, isReturning: Bool, goalConversions: Int, ipAddress: String?, visitorID: String?,
        userID: String?, steps: [VisitLogStep]
    ) {
        self.id = id
        self.lastActionAt = lastActionAt
        self.durationSeconds = durationSeconds
        self.actionCount = actionCount
        self.countryCode = countryCode
        self.country = country
        self.city = city
        self.referrerTypeName = referrerTypeName
        self.referrerName = referrerName
        self.deviceType = deviceType
        self.browserName = browserName
        self.osName = osName
        self.isReturning = isReturning
        self.goalConversions = goalConversions
        self.ipAddress = ipAddress
        self.visitorID = visitorID
        self.userID = userID
        self.steps = steps
    }

    private enum CodingKeys: String, CodingKey {
        case idVisit, firstActionTimestamp, lastActionTimestamp, visitDuration, actions, countryCode, country, city
        case referrerTypeName, referrerName, deviceType, browserName, operatingSystemName
        case visitorType, goalConversions, visitIp, visitorId, userId, actionDetails
    }

    /// Only the id and the time are required; everything else may be missing or malformed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = container.lenientText(.idVisit), let lastActionAt = container.lenientTimestamp(.lastActionTimestamp) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Visit without id or time")
            )
        }
        let steps = Self.inRealTime(
            (try? container.decodeIfPresent(LossyList<VisitLogStep>.self, forKey: .actionDetails))??.elements ?? [],
            firstActionAt: container.lenientTimestamp(.firstActionTimestamp), lastActionAt: lastActionAt
        )
        self.init(
            id: id,
            lastActionAt: lastActionAt,
            durationSeconds: container.lenientInt(.visitDuration).map { max(0, $0) },
            actionCount: max(0, container.lenientInt(.actions) ?? steps.count),
            countryCode: container.lenientText(.countryCode),
            country: container.lenientText(.country),
            city: container.lenientText(.city),
            referrerTypeName: container.lenientText(.referrerTypeName),
            referrerName: container.lenientText(.referrerName),
            deviceType: container.lenientText(.deviceType),
            browserName: container.lenientText(.browserName),
            osName: container.lenientText(.operatingSystemName),
            isReturning: container.lenientText(.visitorType)?.hasPrefix("returning") ?? false,
            goalConversions: max(0, container.lenientInt(.goalConversions) ?? 0),
            ipAddress: container.lenientText(.visitIp),
            visitorID: container.lenientText(.visitorId),
            userID: container.lenientText(.userId),
            steps: steps
        )
    }
}

extension VisitLogEntry {
    /// Matomo sends an action's `timestamp` as the website's wall-clock time read as UTC, so it is off by the
    /// website's UTC offset (seen in 5.14 and 6.0), while the visit's own first and last times are right. The
    /// offset is the same for every action of a visit: it is what the first action is ahead of the visit's start,
    /// or the last one of its end, in quarter hours. The start comes first: Matomo cuts a long list at its end.
    /// With the offset taken off, every action must lie within the visit; where neither end gives such an offset
    /// (a server that does it another way), the actions are shown without times instead of with wrong ones.
    static func inRealTime(_ steps: [VisitLogStep], firstActionAt: Date?, lastActionAt: Date) -> [VisitLogStep] {
        let times = steps.compactMap(\.at)
        guard let earliest = times.min(), let latest = times.max() else {
            return steps
        }
        let quarterHour: TimeInterval = 900
        // A visit's clock and its actions' can differ by a little, never by a quarter of an hour.
        let slack: TimeInterval = 120
        func offset(_ stepTime: Date, _ visitTime: Date?) -> TimeInterval? {
            visitTime.map { (stepTime.timeIntervalSince($0) / quarterHour).rounded() * quarterHour }
        }
        let offset = [offset(earliest, firstActionAt), offset(latest, lastActionAt)].compactMap { $0 }.first { offset in
            abs(offset) <= 14 * 3600
                && latest.addingTimeInterval(-offset) <= lastActionAt.addingTimeInterval(slack)
                && firstActionAt.map { earliest.addingTimeInterval(-offset) >= $0.addingTimeInterval(-slack) } ?? true
        }
        return steps.map { step in
            VisitLogStep(kind: step.kind, title: step.title, url: step.url, at: offset.flatMap { step.at?.addingTimeInterval(-$0) })
        }
    }
}

extension VisitLogEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "VisitLogEntry(id: \(id), actions: \(actionCount), steps: \(steps.count), ipAddress: \(redactedPlaceholder), "
            + "visitorID: \(redactedPlaceholder), userID: \(redactedPlaceholder))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "actionCount": actionCount, "steps": steps], displayStyle: .struct)
    }
}

/// One action of a visit. Titles and URLs can contain personal data, so they are redacted like the
/// identifiers of `VisitLogEntry`.
public struct VisitLogStep: Decodable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case page = "action"
        case outlink, download, event, search, goal, ecommerceOrder, other
    }

    public let kind: Kind
    public let title: String?
    public let url: String?
    public let at: Date?

    init(kind: Kind, title: String?, url: String?, at: Date?) {
        self.kind = kind
        self.title = title
        self.url = url
        self.at = at
    }

    private enum CodingKeys: String, CodingKey {
        case type, title, url, timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: container.lenientText(.type).flatMap(Kind.init(rawValue:)) ?? .other,
            title: container.lenientText(.title),
            url: container.lenientText(.url),
            at: container.lenientTimestamp(.timestamp)
        )
    }
}

extension VisitLogStep: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "VisitLogStep(kind: \(kind.rawValue), title: \(redactedPlaceholder), url: \(redactedPlaceholder))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["kind": kind.rawValue], displayStyle: .struct)
    }
}

/// One answer of `Live.getLastVisitsDetails`. Unreadable visits are left out of `entries` but counted in
/// `serverCount`, which paging needs: a page is the last one when the server sent fewer than asked for.
public struct VisitLogPage: Decodable, Sendable {
    public let entries: [VisitLogEntry]
    public let serverCount: Int

    public init(from decoder: Decoder) throws {
        let list = try LossyList<VisitLogEntry>(from: decoder)
        guard !list.elements.isEmpty || list.count == 0 else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "No readable visit")
            )
        }
        entries = list.elements
        serverCount = list.count
    }
}

/// Limits the visitor log to one visitor. Exists only for ids as Matomo sends them (16 hex digits), so
/// nothing else can get into a segment; used by the visitor log's requests alone.
public struct VisitLogFilter: Sendable, Hashable {
    public let visitorID: String

    public init?(visitorID: String) {
        guard visitorID.utf8.count == 16, visitorID.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }) else {
            return nil
        }
        self.visitorID = visitorID
    }

    /// `visitorId==<id>`, after the dashboard's segment when there is one. In Matomo OR (`,`) binds tighter
    /// than AND (`;`), so appending with `;` narrows the whole segment.
    public func segment(combinedWith dashboardSegment: String?) -> String {
        let own = "visitorId==\(visitorID)"
        guard let dashboardSegment, !dashboardSegment.isEmpty else {
            return own
        }
        return "\(dashboardSegment);\(own)"
    }
}

extension VisitLogFilter: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VisitLogFilter(visitorID: \(redactedPlaceholder))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
}

// MARK: - Errors

/// Takes visitor data out of the errors of visitor log requests. The request can name a visitor and the
/// answer describes people, so any text from outside the app can echo either: all of it is dropped, and
/// only the kind of failure and the HTTP status remain.
public enum VisitLogPrivacy {
    /// For the diagnostics. The word "authentication" keeps `refusesTokenForEveryReport` true.
    static let refusedToken = "Authentication refused"

    /// Applying it twice changes nothing more.
    public static func sanitized(_ error: MatomoError) -> MatomoError {
        let isRefusedToken = error.refusesTokenForEveryReport
        let unknown = String(localized: "Unknown Matomo API error.", bundle: .module)
        switch error {
        case .decodingError:
            return .decodingError(detail: "Live.getLastVisitsDetails: unexpected format")
        case .apiError:
            return .apiError(message: isRefusedToken ? refusedToken : unknown)
        case let .httpError(statusCode, _):
            // A 401 without a message would be a refused token.
            return .httpError(statusCode: statusCode, message: isRefusedToken ? refusedToken : statusCode == 401 ? unknown : nil)
        case .networkError:
            return .networkError(detail: String(localized: "The request failed.", bundle: .module))
        case .insecureTransportBlocked, .missingCredentials, .noAccessibleSites:
            return error
        }
    }
}

// MARK: - Tolerant decoding

/// A list (or PHP's keyed object) whose unreadable elements are skipped but counted.
private struct LossyList<Element: Decodable>: Decodable {
    let elements: [Element]
    let count: Int

    private struct Lenient: Decodable {
        let element: Element?
        init(from decoder: Decoder) throws {
            element = try? Element(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let items: [Lenient]
        if let list = try? container.decode([Lenient].self) {
            items = list
        } else if let keyed = try? container.decode([String: Lenient].self) {
            items = keyed.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map(\.value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a list")
        }
        elements = items.compactMap(\.element)
        count = items.count
    }
}

private extension KeyedDecodingContainer {
    /// Trimmed text from a string or number; `nil` when missing, empty, malformed, or PHP's `false`.
    func lenientText(_ key: Key) -> String? {
        guard (try? decode(Bool.self, forKey: key)) == nil,
              let text = (try? decodeIfPresent(FlexibleString.self, forKey: key))??.value
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else {
            return nil
        }
        return text
    }

    func lenientInt(_ key: Key) -> Int? {
        (try? decodeIfPresent(FlexibleInt.self, forKey: key))??.value
    }

    /// Unix seconds.
    func lenientTimestamp(_ key: Key) -> Date? {
        lenientInt(key).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
    }
}
