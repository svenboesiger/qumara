import Foundation

/// A place on the globe, in degrees.
public struct MapPoint: Codable, Sendable, Equatable {
    public let lon: Double
    public let lat: Double

    public init(lon: Double, lat: Double) {
        self.lon = lon
        self.lat = lat
    }
}

/// The outlines of the world's countries, for the visitor map. The app draws them itself from a file in its own
/// bundle (Natural Earth 1:110m, public domain; made by `scripts/make-world-map.py`): no map service, no tiles, no
/// request. Countries too small for that scale (Singapore, Malta, Liechtenstein…) have no outline.
public struct WorldMap: Sendable {
    public struct Country: Sendable, Equatable {
        /// Lower-case ISO 3166-1 alpha-2, as Matomo names countries; empty for the two territories without a code
        /// (Northern Cyprus, Somaliland), which are land and nothing else.
        public let code: String
        /// Outer rings and holes alike, each closing at its first point: fill them by the even-odd rule.
        public let rings: [[MapPoint]]

        public init(code: String, rings: [[MapPoint]]) {
            self.code = code
            self.rings = rings
        }
    }

    public let countries: [Country]

    public init(countries: [Country]) {
        self.countries = countries
    }

    /// Decoded once from `world-110m.json` in Core's bundle. A file that can't be read is a broken build; the tests
    /// read it.
    public static let bundled: WorldMap = {
        guard let url = bundledFile, let data = try? Data(contentsOf: url), let map = try? decode(data)
        else {
            assertionFailure("world-110m.json is missing or unreadable")
            return WorldMap(countries: [])
        }
        return map
    }()

    static var bundledFile: URL? {
        Bundle.module.url(forResource: "world-110m", withExtension: "json")
    }

    private struct Entry: Decodable {
        let c: String
        let r: [[[Double]]]
    }

    /// `[{"c":"ch","r":[[[lon,lat],…],…]},…]`. A ring of fewer than three points is left out, and a country without
    /// a ring; a point that is not a pair of numbers is an error.
    public static func decode(_ data: Data) throws -> WorldMap {
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        return WorldMap(countries: try entries.compactMap { entry in
            let rings = try entry.r.map { ring in
                try ring.map { pair in
                    guard pair.count == 2, pair.allSatisfy(\.isFinite) else {
                        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "A point is a longitude and a latitude"))
                    }
                    return MapPoint(lon: pair[0], lat: pair[1])
                }
            }.filter { $0.count >= 3 }
            return rings.isEmpty ? nil : Country(code: entry.c.lowercased(), rings: rings)
        })
    }

    /// The country with this code, in any case; `nil` for an empty code.
    public func country(code: String) -> Country? {
        let code = code.lowercased()
        return code.isEmpty ? nil : countries.first { $0.code == code }
    }

    /// The area centroid of the country's largest ring: for France a place in Europe, not between it and Guiana.
    /// Longitude and latitude are taken as plane coordinates, which is good enough to place a dot.
    public func centroid(of code: String) -> MapPoint? {
        guard let largest = largestPart(of: code) else {
            return nil
        }
        var lon = 0.0
        var lat = 0.0
        for (index, point) in largest.ring.enumerated() {
            let next = largest.ring[(index + 1) % largest.ring.count]
            let cross = point.lon * next.lat - next.lon * point.lat
            lon += (point.lon + next.lon) * cross
            lat += (point.lat + next.lat) * cross
        }
        return MapPoint(lon: lon / (6 * largest.area), lat: lat / (6 * largest.area))
    }

    /// The ring of the country with the largest area, the one `centroid(of:)` is the centre of: the country's main
    /// land, in one piece on one side of the map. `nil` for a country the map doesn't have, or one without an area.
    public func largestRing(of code: String) -> [MapPoint]? {
        largestPart(of: code)?.ring
    }

    private func largestPart(of code: String) -> (ring: [MapPoint], area: Double)? {
        let largest = country(code: code)?.rings.map { (ring: $0, area: Self.signedArea($0)) }
            .max { abs($0.area) < abs($1.area) }
        guard let largest, largest.area != 0 else {
            return nil
        }
        return largest
    }

    private static func signedArea(_ ring: [MapPoint]) -> Double {
        var doubled = 0.0
        for (index, point) in ring.enumerated() {
            let next = ring[(index + 1) % ring.count]
            doubled += point.lon * next.lat - next.lon * point.lat
        }
        return doubled / 2
    }
}

/// The Equal Earth projection (Šavrič, Patterson, Jenny 2018): countries keep their share of the map's area, so a
/// shade says as much for Brazil as for Greenland. `x` grows to the east, `y` to the north.
public enum EqualEarth {
    /// The map reaches from `-xLimit` to `xLimit` and from `-yLimit` to `yLimit`.
    public static let xLimit = 2.7066
    public static let yLimit = 1.3174

    private static let a1 = 1.340264
    private static let a2 = -0.081106
    private static let a3 = 0.000893
    private static let a4 = 0.003796
    private static let m = 3.0.squareRoot() / 2

    public static func project(_ point: MapPoint) -> (x: Double, y: Double) {
        let phi = min(90, max(-90, point.lat)) * .pi / 180
        let lambda = point.lon * .pi / 180
        let theta = asin(m * sin(phi))
        let theta2 = theta * theta
        let theta6 = theta2 * theta2 * theta2
        let x = lambda * cos(theta) / (m * (a1 + 3 * a2 * theta2 + theta6 * (7 * a3 + 9 * a4 * theta2)))
        let y = theta * (a1 + a2 * theta2 + theta6 * (a3 + a4 * theta2))
        return (x, y)
    }
}

/// Visits by country, as the map shades them. Counts only: nothing of a visit or a visitor.
public enum CountryCounts {
    /// Matomo's code for a visit whose country it doesn't know.
    static let unknownCode = "xx"

    /// The code as the map has it, or `nil` for none and for "xx".
    static func mapCode(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !code.isEmpty, code != unknownCode else {
            return nil
        }
        return code
    }

    /// The visits of each country of the Countries report by lower-case code. Rows without a code, "xx", summary
    /// rows ("Others") and rows without visits are dropped; rows of the same country add up.
    public static func make(rows: [RankedRow]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for row in rows where !row.isSummaryRow && row.value > 0 {
            if let code = mapCode(row.code) {
                counts[code, default: 0] += row.value
            }
        }
        return counts
    }

    /// 0 for no visits, else 1…`steps` on a logarithmic scale, `steps` for the maximum: with a linear one a site
    /// with one strong country would show every other country in the lightest shade.
    public static func shade(value: Int, maximum: Int, steps: Int = 5) -> Int {
        guard value > 0, steps > 0 else {
            return 0
        }
        guard value < maximum else {
            return steps
        }
        let share = log(Double(value) + 1) / log(Double(maximum) + 1)
        return min(steps, max(1, Int((share * Double(steps)).rounded(.up))))
    }
}
