import Foundation

/// A site's dashboard as plain sentences: what the summary card shows, what the on-device assistant is given,
/// what Siri reads out and what the PDF report opens with. Every figure in it is one the reports hold.
public struct SiteBriefing: Sendable, Equatable {
    public enum Topic: String, Sendable, CaseIterable {
        case traffic, engagement, pages, referrers, countries, movers, goals, notes
    }

    public struct Fact: Sendable, Equatable, Identifiable {
        /// "traffic.visits", "pages.1", "movers.pages.urls.riser"
        public let id: String
        public let topic: Topic
        /// One localized sentence, on one line.
        public let text: String

        public init(id: String, topic: Topic, text: String) {
            self.id = id
            self.topic = topic
            self.text = text
        }
    }

    /// Most facts one topic contributes.
    public static let factsPerTopic = 3
    /// Longest note of an annotation, in characters.
    public static let noteLength = 120

    public let siteName: String
    /// As the dashboard shows it, passed in by the caller.
    public let rangeTitle: String
    public let segmentName: String?
    /// Topics in case order, at most 3 facts per topic.
    public let facts: [Fact]
    /// Whether the visits sentence names a change against the period before ("8% more", "3% fewer"). Not for
    /// "about as many", without a period to compare with, and without visits.
    public let hasVisitsChange: Bool

    private let siteLine: String
    private let periodLine: String
    private let segmentLine: String?

    /// The sentences are in the app's language (Core's string catalog); `locale` formats the numbers, percentages,
    /// durations and dates in them.
    ///
    /// `movers` and `goals` must be the ones loaded for `snapshot`: those of another server, site, range or
    /// segment are ignored, because their figures are not this dashboard's.
    public static func make(
        siteName: String, rangeTitle: String, segmentName: String?, snapshot: SiteDashboardSnapshot,
        movers: MoversSnapshot?, goals: GoalsSnapshot?, locale: Locale
    ) -> SiteBriefing {
        make(
            siteName: siteName, rangeTitle: rangeTitle, segmentName: segmentName, snapshot: snapshot, movers: movers,
            goals: goals, locale: locale, bundle: .module
        )
    }

    /// `bundle` picks the language (tests); `locale` formats the numbers and dates.
    static func make(
        siteName: String, rangeTitle: String, segmentName: String?, snapshot: SiteDashboardSnapshot,
        movers: MoversSnapshot?, goals: GoalsSnapshot?, locale: Locale, bundle: Bundle
    ) -> SiteBriefing {
        let writer = Writer(locale: locale, bundle: bundle)
        let segmentName = segmentName.map(oneLine).flatMap { $0.isEmpty ? nil : $0 }
        // Movers and goals loaded for another site, period or segment are not this dashboard's figures.
        func isOfThisDashboard(profileID: UUID, siteID: Int, range: DashboardRange, segment: String?) -> Bool {
            profileID == snapshot.profileID && siteID == snapshot.siteID && range == snapshot.range && segment == snapshot.segment
        }
        let movers = movers.flatMap {
            isOfThisDashboard(profileID: $0.profileID, siteID: $0.siteID, range: $0.range, segment: $0.segment) ? $0 : nil
        }
        let goals = goals.flatMap {
            isOfThisDashboard(profileID: $0.profileID, siteID: $0.siteID, range: $0.range, segment: $0.segment) ? $0 : nil
        }

        let facts: [Fact]
        let hasVisitsChange = snapshot.summary.visits > 0 && (writer.visitsChange(snapshot) ?? 0) != 0
        if snapshot.summary.visits <= 0 {
            facts = [Fact(id: "traffic.visits", topic: .traffic, text: writer.noVisits)]
        } else {
            let byTopic: [[Fact]] = [
                writer.traffic(snapshot),
                writer.engagement(snapshot.summary),
                writer.ranked(snapshot.isIncomplete(.pages) ? [] : snapshot.topPages, topic: .pages),
                writer.ranked(snapshot.isIncomplete(.referrers) ? [] : snapshot.topReferrers, topic: .referrers),
                writer.ranked(snapshot.isIncomplete(.countries) ? [] : snapshot.topCountries, topic: .countries),
                writer.movers(movers),
                writer.goals(goals?.overall),
                writer.notes(snapshot.annotations ?? []),
            ]
            facts = byTopic.flatMap { $0.prefix(factsPerTopic) }
        }

        let siteName = oneLine(siteName)
        let rangeTitle = oneLine(rangeTitle)
        return SiteBriefing(
            siteName: siteName,
            rangeTitle: rangeTitle,
            segmentName: segmentName,
            facts: facts,
            hasVisitsChange: hasVisitsChange,
            siteLine: String(localized: "Site: \(siteName)", bundle: bundle, locale: locale),
            periodLine: String(localized: "Period: \(rangeTitle)", bundle: bundle, locale: locale),
            segmentLine: segmentName.map { String(localized: "Segment: \($0)", bundle: bundle, locale: locale) }
        )
    }

    /// Up to three facts: visits with their change, the biggest riser (else the top page), the top referrer.
    public var headline: [Fact] {
        let visits = facts.first { $0.id == "traffic.visits" }
        let riser = facts.first { $0.topic == .movers && $0.id.hasSuffix(".riser") } ?? facts.first { $0.id == "pages.1" }
        let referrer = facts.first { $0.id == "referrers.1" }
        return [visits, riser, referrer].compactMap { $0 }
    }

    /// "Site: …", "Period: …", "Segment: …" when set, then "- <fact>" lines; whole facts only, never cut inside one.
    /// The facts are taken from the first one on until the next would pass `maximumCharacters`.
    /// The header lines (site, period, segment) are always there, also when they alone pass the limit.
    public func text(maximumCharacters: Int = 1800) -> String {
        var text = [siteLine, periodLine, segmentLine].compactMap { $0 }.joined(separator: "\n")
        for fact in facts {
            let line = "\n- " + fact.text
            guard text.count + line.count <= maximumCharacters else {
                break
            }
            text += line
        }
        return text
    }

    /// Labels and notes come from the server: a line break in one must not start a line of its own.
    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Sentences

    /// Every sentence is one whole format of the string catalog, never joined from parts.
    private struct Writer {
        let locale: Locale
        let bundle: Bundle

        var noVisits: String {
            String(localized: "No visits in this period", bundle: bundle, locale: locale)
        }

        /// The change of the visits against the period before in whole percent; `nil` without visits to compare with.
        /// Rounded first, like the weekly summary: a tiny change is "about as many", not "0% more".
        func visitsChange(_ snapshot: SiteDashboardSnapshot) -> Int? {
            guard let previous = snapshot.previousSummary?.visits, previous > 0 else {
                return nil
            }
            return Int((Double(snapshot.summary.visits - previous) * 100 / Double(previous)).rounded())
        }

        func traffic(_ snapshot: SiteDashboardSnapshot) -> [Fact] {
            let visits = snapshot.summary.visits
            let text: String
            if let rounded = visitsChange(snapshot) {
                let percent = (Double(abs(rounded)) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
                if rounded > 0 {
                    text = String(localized: "\(visits) visits, \(percent) more than the period before", bundle: bundle, locale: locale)
                } else if rounded < 0 {
                    text = String(localized: "\(visits) visits, \(percent) fewer than the period before", bundle: bundle, locale: locale)
                } else {
                    text = String(localized: "\(visits) visits, about as many as the period before", bundle: bundle, locale: locale)
                }
            } else {
                text = String(localized: "\(visits) visits", bundle: bundle, locale: locale)
            }
            var facts = [Fact(id: "traffic.visits", topic: .traffic, text: text)]
            if let unique = snapshot.summary.uniqueVisitors {
                facts.append(Fact(
                    id: "traffic.uniqueVisitors", topic: .traffic,
                    text: String(localized: "\(unique) unique visitors", bundle: bundle, locale: locale)
                ))
            }
            return facts
        }

        func engagement(_ summary: VisitsSummary) -> [Fact] {
            var facts: [Fact] = []
            if let rate = summary.bounceRate?.numericValue, rate.isFinite {
                let percent = MetricFormatter.percent(rate, locale: locale)
                facts.append(Fact(
                    id: "engagement.bounceRate", topic: .engagement,
                    text: String(localized: "Bounce rate: \(percent)", bundle: bundle, locale: locale)
                ))
            }
            if let actions = summary.actionsPerVisit, actions.isFinite {
                let number = actions.formatted(.number.precision(.fractionLength(1)).locale(locale))
                facts.append(Fact(
                    id: "engagement.actionsPerVisit", topic: .engagement,
                    text: String(localized: "\(number) actions per visit", bundle: bundle, locale: locale)
                ))
            }
            if let seconds = summary.avgTimeOnSiteSeconds {
                let time = MetricFormatter.duration(seconds: seconds, locale: locale)
                facts.append(Fact(
                    id: "engagement.averageTime", topic: .engagement,
                    text: String(localized: "Average time on site: \(time)", bundle: bundle, locale: locale)
                ))
            }
            return facts
        }

        /// The top rows of a dashboard list, without the rows Matomo folds the rest into.
        func ranked(_ rows: [RankedRow], topic: Topic) -> [Fact] {
            rows.lazy.filter { !$0.isSummaryRow }.prefix(factsPerTopic).enumerated().compactMap { index, row in
                let rank = MetricFormatter.integer(index + 1, locale: locale)
                let label = oneLine(row.label)
                let value = row.value
                let text: String
                switch topic {
                case .pages:
                    text = String(localized: "Page \(rank): \(label) with \(value) pageviews", bundle: bundle, locale: locale)
                case .referrers:
                    text = String(localized: "Referrer \(rank): \(label) with \(value) visits", bundle: bundle, locale: locale)
                case .countries:
                    text = String(localized: "Country \(rank): \(label) with \(value) visits", bundle: bundle, locale: locale)
                case .traffic, .engagement, .movers, .goals, .notes:
                    return nil
                }
                return Fact(id: "\(topic.rawValue).\(index + 1)", topic: topic, text: text)
            }
        }

        /// Per report, in the card's order, the first riser and the first faller.
        func movers(_ snapshot: MoversSnapshot?) -> [Fact] {
            guard let snapshot else {
                return []
            }
            return MoversSnapshot.reportIDs.flatMap { reportID -> [Fact] in
                guard let section = snapshot.sections[reportID] else {
                    return []
                }
                return [(section.risers.first, true), (section.fallers.first, false)].compactMap { mover, rises in
                    guard let mover, let text = sentence(for: mover, reportID: reportID, rises: rises) else {
                        return nil
                    }
                    return Fact(id: "movers.\(reportID).\(rises ? "riser" : "faller")", topic: .movers, text: text)
                }
            }
        }

        private func sentence(for mover: Mover, reportID: String, rises: Bool) -> String? {
            let label = oneLine(mover.label)
            let before = MetricFormatter.integer(mover.previous, locale: locale)
            let now = MetricFormatter.integer(mover.current, locale: locale)
            let change = mover.percent == nil
                ? String(localized: "new", bundle: bundle, locale: locale)
                : MetricFormatter.moverChange(mover, locale: locale)
            switch (reportID, rises) {
            case ("pages.urls", true):
                return String(localized: "Biggest rise among pages: \(label), from \(before) to \(now) (\(change))", bundle: bundle, locale: locale)
            case ("pages.urls", false):
                return String(localized: "Biggest fall among pages: \(label), from \(before) to \(now) (\(change))", bundle: bundle, locale: locale)
            case ("referrers.websites", true):
                return String(localized: "Biggest rise among referrers: \(label), from \(before) to \(now) (\(change))", bundle: bundle, locale: locale)
            case ("referrers.websites", false):
                return String(localized: "Biggest fall among referrers: \(label), from \(before) to \(now) (\(change))", bundle: bundle, locale: locale)
            case ("audience.country", true):
                return String(localized: "Biggest rise among countries: \(label), from \(before) to \(now) (\(change))", bundle: bundle, locale: locale)
            case ("audience.country", false):
                return String(localized: "Biggest fall among countries: \(label), from \(before) to \(now) (\(change))", bundle: bundle, locale: locale)
            default:
                return nil
            }
        }

        func goals(_ overall: GoalSummary?) -> [Fact] {
            guard let overall else {
                return []
            }
            let conversions = overall.conversions
            var facts = [Fact(
                id: "goals.conversions", topic: .goals,
                text: String(localized: "\(conversions) conversions", bundle: bundle, locale: locale)
            )]
            if let rate = overall.conversionRate?.numericValue, rate.isFinite {
                let percent = MetricFormatter.percent(rate, locale: locale)
                facts.append(Fact(
                    id: "goals.rate", topic: .goals,
                    text: String(localized: "Conversion rate: \(percent)", bundle: bundle, locale: locale)
                ))
            }
            return facts
        }

        /// Starred notes first, then the newest.
        func notes(_ annotations: [ChartAnnotation]) -> [Fact] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            return annotations
                .sorted { ($0.starred ? 0 : 1, $1.dateKey, $0.note) < ($1.starred ? 0 : 1, $0.dateKey, $1.note) }
                .prefix(factsPerTopic)
                .enumerated()
                .map { index, annotation in
                    var note = oneLine(annotation.note)
                    if note.count > noteLength {
                        note = note.prefix(noteLength - 1) + "…"
                    }
                    // The day is the server's; it is only written out here.
                    let day = DayStamp(matomoString: annotation.dateKey).map { $0.date(in: calendar).formatted(style) }
                        ?? annotation.dateKey
                    return Fact(
                        id: "notes.\(index + 1)", topic: .notes,
                        text: String(localized: "Note on \(day): \(note)", bundle: bundle, locale: locale)
                    )
                }
        }
    }
}
