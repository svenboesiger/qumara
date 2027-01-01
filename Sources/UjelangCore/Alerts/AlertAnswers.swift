import Foundation

/// Strict readings of Matomo's answers for alerts, where an unknown number must not look like 0.
/// The dashboard keeps its tolerant decoding.
struct AlertVisitsSeries: Decodable {
    let points: [SparklinePoint]

    private struct Bucket: Decodable {
        let visits: Int?

        private enum CodingKeys: String, CodingKey {
            case visits = "nb_visits"
        }

        init(from decoder: Decoder) throws {
            if decoder.isEmptyUnkeyedArray {
                visits = 0
                return
            }
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            visits = (try? container?.decode(FlexibleInt.self, forKey: .visits))?.value
        }
    }

    init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            points = []
            return
        }
        points = try decoder.singleValueContainer().decode([String: Bucket].self)
            .compactMap { day, bucket in bucket.visits.map { SparklinePoint(dateKey: day, visits: $0) } }
            .sorted { $0.dateKey < $1.dateKey }
    }
}

/// Daily revenue, rounded to whole currency units.
struct AlertRevenueSeries: Decodable {
    let points: [SparklinePoint]

    private struct Bucket: Decodable {
        let revenue: Int?

        private enum CodingKeys: String, CodingKey {
            case revenue
        }

        init(from decoder: Decoder) throws {
            if decoder.isEmptyUnkeyedArray {
                revenue = 0
                return
            }
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            revenue = AlertRevenueSeries.wholeUnits((try? container?.decode(FlexibleDouble.self, forKey: .revenue))?.value)
        }
    }

    init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            points = []
            return
        }
        points = try decoder.singleValueContainer().decode([String: Bucket].self)
            .compactMap { day, bucket in bucket.revenue.map { SparklinePoint(dateKey: day, visits: $0) } }
            .sorted { $0.dateKey < $1.dateKey }
    }

    static func wholeUnits(_ revenue: Double?) -> Int? {
        revenue.flatMap { Int(exactly: $0.rounded()) }
    }
}

struct AlertConversions: Decodable {
    let count: Int

    private enum CodingKeys: String, CodingKey {
        case count = "nb_conversions"
    }

    init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            count = 0
            return
        }
        count = try decoder.container(keyedBy: CodingKeys.self).decode(FlexibleInt.self, forKey: .count).value
    }
}

/// Daily views of the not-found page in Page Titles (`Actions.getPageTitles`, filtered): Matomo's guide has sites title
/// it "404/URL = …". Each address is a row of its own, unless the server is set to group titles at the slash; then there
/// is one folder "404". A day without such rows is 0; a day whose answer is no list of rows, or with such a row
/// without readable views, is left out, and so is a key that is no day.
struct AlertNotFoundSeries: Decodable {
    static let label = "404"

    let points: [SparklinePoint]

    private struct Row: Decodable {
        let label: String?
        let hits: Int?

        private enum CodingKeys: String, CodingKey {
            case label
            case hits = "nb_hits"
        }

        init(from decoder: Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            label = (try? container?.decode(FlexibleString.self, forKey: .label))?.value
            hits = (try? container?.decode(FlexibleInt.self, forKey: .hits))?.value
        }
    }

    private struct Day: Decodable {
        let hits: Int?

        init(from decoder: Decoder) throws {
            guard let rows = try? decoder.singleValueContainer().decode([Row].self) else {
                hits = nil
                return
            }
            let notFound = rows.filter { row in
                let label = row.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return label == AlertNotFoundSeries.label || label.hasPrefix(AlertNotFoundSeries.label + "/")
            }
            hits = notFound.contains { $0.hits == nil } ? nil : notFound.reduce(0) { $0 + max(0, $1.hits ?? 0) }
        }
    }

    init(from decoder: Decoder) throws {
        if decoder.isEmptyUnkeyedArray {
            points = []
            return
        }
        points = try decoder.singleValueContainer().decode([String: Day].self)
            .compactMap { day, answer -> SparklinePoint? in
                guard DayStamp(matomoString: day) != nil, let hits = answer.hits else { return nil }
                return SparklinePoint(dateKey: day, visits: hits)
            }
            .sorted { $0.dateKey < $1.dateKey }
    }
}
