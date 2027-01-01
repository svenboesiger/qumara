import Foundation

/// Checks the figures of a written answer against the sentences it was made from.
public enum FigureCheck {
    /// Figures in `answer` that occur in none of `sources`. A figure is a run of digits with optional grouping
    /// separators (, . ' space), a decimal part and a percent sign; figures are compared by their digits only.
    /// Ignored: figures below 10 and years from 1900 to 2100.
    ///
    /// "Below 10" goes by the number's value: "7.5" and "0.5%" are ignored like "7"; "7.500" and "7,500" are
    /// thousands. Dates ("3.12.2026", "03.12.26", "2026-12-03") and clock times ("14:30") are not figures, and
    /// neither is a day of the month that stands with an English or German month name ("20. Dezember",
    /// "20. Dez.", "December 20", "20 December", "Dec 20th"). The month name is read as written, with its capital.
    ///
    /// Each figure is returned once, as the answer wrote it, in the answer's order. A space only groups
    /// digits in threes ("12 340"), so "7 days, 10 visits" stays two figures.
    public static func unsupportedFigures(in answer: String, sources: [String]) -> [String] {
        let supported = Set(sources.flatMap { figures(in: $0) }.map(\.digits))
        var seen = Set<String>()
        return figures(in: answer)
            .filter { !$0.isIgnored && !supported.contains($0.digits) }
            .map(\.text)
            .filter { seen.insert($0).inserted }
    }

    private struct Figure {
        /// As written, with its percent sign.
        let text: String
        /// The digits alone, without leading zeros: "12'340" and "12,340" are both "12340".
        let digits: String

        var isIgnored: Bool {
            // A year is four digits and nothing else.
            isBelowTen || (text.count == 4 && text == digits && ("1900" ... "2100").contains(digits))
        }

        /// One digit before an optional decimal part. Three digits after the only separator are thousands
        /// ("7.500"), unless nothing but zeros stands before it ("0.125").
        private var isBelowTen: Bool {
            let number = text.filter { $0.isNumber || ".,'’".contains($0) }
            let parts = number.split(omittingEmptySubsequences: false) { !$0.isNumber }
            let whole = parts[0].drop { $0 == "0" }
            switch parts.count {
            case 1: return whole.count <= 1
            case 2: return number.contains { $0 == "." || $0 == "," } && (whole.isEmpty || (whole.count == 1 && parts[1].count != 3))
            default: return false
            }
        }
    }

    private static func figures(in text: String) -> [Figure] {
        text.matches(of: pattern).compactMap { match in
            let written = String(match.output)
            guard written.wholeMatch(of: dateOrTime) == nil, !isDayOfMonth(match.range, in: text) else {
                return nil
            }
            let digits = written.filter { $0.isASCII && $0.isNumber }.drop { $0 == "0" }
            return Figure(text: written, digits: String(digits))
        }
    }

    /// A date or clock time, else a figure: digits (or groups of three after a space, no-break space or narrow
    /// no-break space), then any number of ", . ' ’" followed by digits, then a percent sign with at most one
    /// space before it. A match never starts inside a run of digits, because the one before it takes the whole run.
    private static var pattern: Regex<Substring> {
        /[0-9]{1,2}\.[0-9]{1,2}\.(?:[0-9]{4}|[0-9]{2})(?![0-9]|[.,'’][0-9])|[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}(?![0-9])|[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?(?![0-9])|(?:[0-9]{1,3}(?:[ \u{A0}\u{202F}][0-9]{3})+(?![0-9])|[0-9]+)(?:[.,'’][0-9]+)*(?:[ \u{A0}\u{202F}]?%)?/
    }

    /// "3.12.2026", "03.12.26", "2026-12-03", "14:30", "14:30:59".
    private static var dateOrTime: Regex<Substring> {
        /[0-9]{1,2}\.[0-9]{1,2}\.(?:[0-9]{4}|[0-9]{2})|[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}|[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?/
    }

    /// A day of the month: one or two digits from 1 to 31 with a month name after them ("20. Dezember", "20th Dec",
    /// "20 December") or before them ("December 20", "Dez. 20"), or the other end of a range of such days
    /// ("20. bis 25. Dezember", "20–25 December", "December 20 to 25").
    private static func isDayOfMonth(_ range: Range<String.Index>, in text: String) -> Bool {
        guard isDay(text[range]) else {
            return false
        }
        if hasMonthName(after: range.upperBound, in: text) || hasMonthName(before: range.lowerBound, in: text) {
            return true
        }
        // The range's last day carries the month name behind it, its first day the one in front.
        if let match = text[range.upperBound...].prefixMatch(of: rangeToNextDay), isDay(match.output.1),
           hasMonthName(after: match.output.1.endIndex, in: text)
        {
            return true
        }
        if let match = text[..<range.lowerBound].firstMatch(of: rangeFromDayBefore), isDay(match.output.1),
           hasMonthName(before: match.output.1.startIndex, in: text)
        {
            return true
        }
        return false
    }

    private static func isDay(_ written: Substring) -> Bool {
        guard written.count <= 2, let day = Int(written) else {
            return false
        }
        return (1 ... 31).contains(day)
    }

    /// After a day: its full stop or ordinal ending, then a dash or "to"/"bis", then the next number.
    private static var rangeToNextDay: Regex<(Substring, Substring)> {
        /(?:\.|st|nd|rd|th)?(?:[ \u{A0}\u{202F}]*[-–—][ \u{A0}\u{202F}]*|[ \u{A0}\u{202F}]+(?:to|bis)[ \u{A0}\u{202F}]+)([0-9]{1,2})(?![0-9]|[.,'’][0-9])/
    }

    /// Before a day, to the end of the text: a number of its own, its full stop or ordinal ending, then a dash or "to"/"bis".
    private static var rangeFromDayBefore: Regex<(Substring, Substring)> {
        /(?:^|[^0-9.,'’])([0-9]{1,2})(?:\.|st|nd|rd|th)?(?:[ \u{A0}\u{202F}]*[-–—][ \u{A0}\u{202F}]*|[ \u{A0}\u{202F}]+(?:to|bis)[ \u{A0}\u{202F}]+)$/
    }

    /// A full stop or an ordinal ending, at least one space, then a month name.
    private static func hasMonthName(after index: String.Index, in text: String) -> Bool {
        var after = text[index...]
        if after.hasPrefix(".") {
            after = after.dropFirst()
        } else if let suffix = ["st", "nd", "rd", "th"].first(where: { after.hasPrefix($0) }) {
            after = after.dropFirst(suffix.count)
        }
        let word = after.drop(while: isSpace)
        return word.startIndex != after.startIndex && monthNames.contains(String(word.prefix(while: \.isLetter)))
    }

    /// A month name, its full stop if it is short, then at least one space.
    private static func hasMonthName(before index: String.Index, in text: String) -> Bool {
        let before = text[..<index]
        var word = before[..<(before.lastIndex { !isSpace($0) }.map(before.index(after:)) ?? before.startIndex)]
        guard word.endIndex != before.endIndex else {
            return false
        }
        if word.hasSuffix(".") {
            word = word.dropLast()
        }
        return monthNames.contains(String(word.reversed().prefix(while: \.isLetter).reversed()))
    }

    private static func isSpace(_ character: Character) -> Bool {
        character == " " || character == "\u{A0}" || character == "\u{202F}"
    }

    /// The full and short month names of English and German as the system writes them, without the full stop
    /// of an abbreviation ("December", "Dec", "Dezember", "Dez").
    private static let monthNames: Set<String> = {
        var names = Set<String>()
        for identifier in ["en", "de"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: identifier)
            let symbols = [
                formatter.monthSymbols, formatter.shortMonthSymbols,
                formatter.standaloneMonthSymbols, formatter.shortStandaloneMonthSymbols,
            ]
            for name in symbols.compactMap({ $0 }).joined() {
                names.insert(name.hasSuffix(".") ? String(name.dropLast()) : name)
            }
        }
        // Common short forms the system's symbols leave out.
        names.formUnion(["Sept", "Dez", "Jan", "Feb", "Mär", "Apr", "Jun", "Jul", "Aug", "Sep", "Okt", "Nov"])
        return names
    }()
}
