import Foundation

/// Builds CSV files for sharing (RFC 4180: comma-separated, CRLF line ends, fields with a comma,
/// quote or line break in double quotes). Cells that a spreadsheet would run as a formula
/// (starting with `=`, `+`, `-`, `@`, tab or carriage return) get a leading `'`, because Matomo
/// labels such as page titles and referrer names come from the tracked public.
public enum CSVExporter {
    public static func csv(header: [String], rows: [[String]]) -> String {
        ([header] + rows)
            .map { $0.map(cell).joined(separator: ",") + "\r\n" }
            .joined()
    }

    /// One field, neutralized against formula injection, then quoted when needed.
    public static func cell(_ value: String) -> String {
        var text = value
        if let first = text.unicodeScalars.first, formulaTriggers.contains(first) {
            text = "'" + text
        }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return text
        }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// A breakdown list as CSV: rank, label, country code (only when rows carry one), value and share of
    /// `total` in percent. Numbers are written without grouping and with a `.` decimal separator.
    public static func breakdownCSV(
        rows: [RankedRow],
        itemHeader: String,
        valueHeader: String,
        shareHeader: String,
        codeHeader: String,
        rankHeader: String = "Rank",
        total: Int?
    ) -> String {
        let hasCodes = rows.contains { $0.code != nil }
        let denominator = max(total ?? 0, rows.reduce(0) { $0 + $1.value }, 1)
        let header = [rankHeader, itemHeader] + (hasCodes ? [codeHeader] : []) + [valueHeader, shareHeader]
        let body = rows.enumerated().map { index, row in
            let share = Double(row.value) / Double(denominator) * 100
            return [String(index + 1), row.label]
                + (hasCodes ? [row.code ?? ""] : [])
                + [String(row.value), String(format: "%.1f", locale: posixLocale, share)]
        }
        return csv(header: header, rows: body)
    }

    /// A product list as CSV: rank, label, revenue, orders, quantity. Numbers are written like in `breakdownCSV`.
    public static func productsCSV(rows: [ProductRow], header: [String]) -> String {
        csv(header: header, rows: rows.enumerated().map { index, row in
            [
                String(index + 1), row.label, String(format: "%.2f", locale: posixLocale, row.revenue),
                String(row.orders), String(row.quantity),
            ]
        })
    }

    /// `Qumara-<site>-<range>-<report>.<extension>`, keeping letters (accents included) and digits only.
    /// The extension is "csv" unless another is given ("pdf", "png"); only its letters and digits are kept.
    public static func fileName(site: String, range: DashboardRange, report: String, fileExtension: String = "csv") -> String {
        let rangePart: String
        switch range {
        case let .preset(preset):
            rangePart = preset.rawValue
        case let .custom(start, end):
            rangePart = "\(start.matomoString)_\(end.matomoString)"
        }
        let ending = String(fileExtension.unicodeScalars.filter(CharacterSet.alphanumerics.contains).prefix(maximumExtensionLength))
        return "Qumara-\(slug(site, fallback: "site"))-\(rangePart)-\(slug(report, fallback: "report")).\(ending.isEmpty ? "csv" : ending)"
    }

    /// `Qumara-<site>-<year>.png`, the site as in the other names.
    public static func pictureName(site: String, year: Int) -> String {
        "Qumara-\(slug(site, fallback: "site"))-\(year).png"
    }

    private static let maximumExtensionLength = 8

    /// A file name takes 255 bytes; site and report share them with the range.
    private static let maximumSlugBytes = 100

    private static func slug(_ text: String, fallback: String) -> String {
        let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        var slug = words.joined(separator: "-")
        while slug.utf8.count > maximumSlugBytes {
            slug.removeLast()
        }
        return slug.isEmpty ? fallback : slug
    }

    private static let formulaTriggers: Set<Unicode.Scalar> = ["=", "+", "-", "@", "\t", "\r"]
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
}
