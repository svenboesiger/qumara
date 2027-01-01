import Foundation

/// One visit as the map's "Now" mode knows it: where it came from and when it last did something. It decodes these
/// two keys and no other, whatever the server sends, so there is no address, no identifier and no page to hold,
/// show or write anywhere.
public struct LiveCountryVisit: Decodable, Sendable, Equatable {
    /// As sent ("ch", "xx"); `nil` when the server sends none.
    public let countryCode: String?
    public let lastActionAt: Date

    public init(countryCode: String?, lastActionAt: Date) {
        self.countryCode = countryCode
        self.lastActionAt = lastActionAt
    }

    private enum CodingKeys: String, CodingKey {
        case countryCode
        case lastActionTimestamp
    }

    /// The time is required, as Unix seconds in a number or a string; the country may be missing or malformed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let seconds = (try? container.decodeIfPresent(FlexibleInt.self, forKey: .lastActionTimestamp))??.value, seconds > 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No time"))
        }
        let code = (try? container.decodeIfPresent(String.self, forKey: .countryCode))??
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(countryCode: (code?.isEmpty ?? true) ? nil : code, lastActionAt: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

/// The answer of the live request: the visits that can be read. A list without one readable visit is an error and
/// not an empty map; an empty list is no visits.
struct LiveCountryVisitList: Decodable {
    let visits: [LiveCountryVisit]
    /// The visits the server sent, readable or not: fewer than asked for means there are no more.
    let serverCount: Int

    private struct Lenient: Decodable {
        let visit: LiveCountryVisit?
        init(from decoder: Decoder) throws {
            visit = try? LiveCountryVisit(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        let items = try decoder.singleValueContainer().decode([Lenient].self)
        visits = items.compactMap(\.visit)
        serverCount = items.count
        guard !visits.isEmpty || items.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No readable visit"))
        }
    }
}

/// "Now" on the visitor map: how many visits of the last 30 minutes came from each country.
public enum LiveCountries {
    public static let windowSeconds: TimeInterval = 30 * 60
    /// Visits asked for at once, and how often at most: 2,000 visits in half an hour before the map falls short.
    static let pageSize = 500
    static let maximumPages = 4

    /// The visits whose last action was at most `windowSeconds` before `now`, by lower-case country code. Visits
    /// without a country, and "xx", are left out. A time after `now` counts: the server's clock may be ahead.
    public static func counts(_ visits: [LiveCountryVisit], now: Date) -> [String: Int] {
        var counts: [String: Int] = [:]
        for visit in visits where now.timeIntervalSince(visit.lastActionAt) <= windowSeconds {
            if let code = CountryCounts.mapCode(visit.countryCode) {
                counts[code, default: 0] += 1
            }
        }
        return counts
    }
}

extension MatomoAPIClient {
    /// `Live.getLastVisitsDetails`, `period=day`, `date=today`, `doNotFetchActions=1`,
    /// `showColumns=countryCode,lastActionTimestamp`, newest first, `filter_limit` visits a page: the country and
    /// the time of the last action of today's visits back to `LiveCountries.windowSeconds` before `now`. A busy
    /// site has more of them than one page holds, so the next page is asked for until one reaches past the
    /// window, is not full, or `LiveCountries.maximumPages` are read. A server that ignores `showColumns` sends
    /// whole visits; `LiveCountryVisit` reads the same two keys of them. Errors carry no server text, which could
    /// echo a visit. Throws when the Live plugin is off or the token may not read visits; the map hides "Now" then.
    public func liveCountries(
        profile: ServerProfile, token: String, siteID: Int, segment: String? = nil, now: Date = Date()
    ) async throws -> [LiveCountryVisit] {
        var params = [
            "idSite": String(siteID),
            "period": "day",
            "date": "today",
            "doNotFetchActions": "1",
            "showColumns": "countryCode,lastActionTimestamp",
            "filter_limit": String(LiveCountries.pageSize),
        ]
        if let segment, !segment.isEmpty {
            params["segment"] = segment
        }
        var visits: [LiveCountryVisit] = []
        for page in 0 ..< LiveCountries.maximumPages {
            if page > 0 {
                params["filter_offset"] = String(page * LiveCountries.pageSize)
            }
            let list: LiveCountryVisitList
            do {
                list = try await perform(profile: profile, token: token, method: "Live.getLastVisitsDetails", params: params)
            } catch let error as MatomoError {
                // The first page says whether there is live data at all; a later one only leaves the busiest
                // half hour short.
                guard page == 0 else { break }
                throw VisitLogPrivacy.sanitized(error)
            }
            visits += list.visits
            let reachesPastWindow = list.visits.contains { now.timeIntervalSince($0.lastActionAt) > LiveCountries.windowSeconds }
            if list.serverCount < LiveCountries.pageSize || reachesPastWindow {
                break
            }
        }
        return visits
    }
}
