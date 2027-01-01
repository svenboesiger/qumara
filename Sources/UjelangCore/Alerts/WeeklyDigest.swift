import Foundation

/// Settings and state of the weekly summary (N1.4), for all saved servers together. Stored on the device
/// only (`digest.json` in the App Group container); change it with `AlertStore.updateDigest`.
public struct DigestSettings: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    /// `Calendar` weekday, 1 = Sunday, 2 = Monday.
    public var weekday: Int
    public var hour: Int
    /// The week (`WeeklyDigest.weekKey`) that is done for every server. Set when the summary is turned on
    /// after that week's time; what was sent is remembered per server in `sentWeeks`.
    public var lastSentWeek: String?
    /// The week each server's summary was last sent in, by profile ID.
    var sentWeeks: [String: String]?
    /// Servers (profile IDs) that got no answer in time in the last run, most urgent first.
    var skipped: [String]?

    public init(isEnabled: Bool = false, weekday: Int = 2, hour: Int = 8, lastSentWeek: String? = nil) {
        self.isEnabled = isEnabled
        self.weekday = weekday
        self.hour = hour
        self.lastSentWeek = lastSentWeek
    }

    /// A missing or impossible value falls back to its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? { try? container.decodeIfPresent(T.self, forKey: key) }
        self.init(
            isEnabled: value(.isEnabled) ?? false,
            weekday: value(.weekday).flatMap { (1 ... 7).contains($0) ? $0 : nil } ?? 2,
            hour: value(.hour).flatMap { (0 ... 23).contains($0) ? $0 : nil } ?? 8,
            lastSentWeek: value(.lastSentWeek)
        )
        sentWeeks = value(.sentWeeks)
        skipped = value(.skipped)
    }

    /// The settings with the last week that is done for this server.
    func settings(for profileID: UUID) -> DigestSettings {
        var result = self
        // Week keys sort by time.
        result.lastSentWeek = [lastSentWeek, sentWeeks?[profileID.uuidString]].compactMap { $0 }.max()
        return result
    }

    mutating func markSent(week: String, profileID: UUID) {
        sentWeeks = (sentWeeks ?? [:]).merging([profileID.uuidString: week]) { max($0, $1) }
    }

    mutating func remove(profileID: UUID) {
        sentWeeks?[profileID.uuidString] = nil
        skipped?.removeAll { $0 == profileID.uuidString }
    }

    /// Turns the summary on. When this week's time has passed, the first one comes next week.
    public mutating func enable(now: Date, calendar: Calendar) {
        isEnabled = true
        if WeeklyDigest.timeHasPassed(settings: self, now: now, calendar: calendar) {
            markDone(week: WeeklyDigest.weekKey(now, calendar: calendar))
        }
    }

    /// For every server. A later week stays: the clock may have been wrong, or the device flew west.
    private mutating func markDone(week: String) {
        lastSentWeek = max(lastSentWeek ?? week, week)
    }

    /// Moves the summary to another day or hour. That never sends one at once: a time that is already over
    /// counts from next week, unless this week's summary was still to come. A week that was only skipped
    /// because its time was over is open again when the new time is still ahead; a server whose summary was
    /// sent this week gets no second one.
    public mutating func reschedule(weekday: Int, hour: Int, now: Date, calendar: Calendar) {
        let week = WeeklyDigest.weekKey(now, calendar: calendar)
        let wasDue = WeeklyDigest.isDue(settings: self, now: now, calendar: calendar)
        self.weekday = weekday
        self.hour = hour
        let isOver = WeeklyDigest.timeHasPassed(settings: self, now: now, calendar: calendar)
        if isOver, !wasDue {
            markDone(week: week)
        } else if !isOver, lastSentWeek == week {
            lastSentWeek = nil
        }
    }
}

/// The weekly summary notification (N1.4): last week's visits of a server, its top site and the biggest
/// rise and fall. Weeks are ISO weeks (Monday to Sunday), like Matomo's.
public enum WeeklyDigest {
    /// iOS runs background checks when it likes; a digest later than this is not sent any more.
    public static let maximumDelayDays = 3
    /// Sites below this in both weeks are too small to be the biggest rise or fall.
    public static let minimumVisits = 50

    /// The ISO week of `date` in the calendar's time zone, e.g. "2026-W52".
    public static func weekKey(_ date: Date, calendar: Calendar) -> String {
        let parts = isoCalendar(calendar.timeZone).dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", parts.yearForWeekOfYear ?? 0, parts.weekOfYear ?? 0)
    }

    /// Whether the digest is to be sent now: at most `maximumDelayDays` after its time, and in the same week,
    /// because from the next Monday on "last week" is another one. A server added (`serverAdded`) after this
    /// week's time starts next week, like a summary that is turned on late.
    public static func isDue(settings: DigestSettings, now: Date, calendar: Calendar, serverAdded: Date? = nil) -> Bool {
        let week = weekKey(now, calendar: calendar)
        // Week keys sort by time.
        guard settings.isEnabled, settings.lastSentWeek.map({ $0 < week }) ?? true,
              let time = time(settings: settings, now: now, calendar: calendar),
              let end = calendar.date(byAdding: .day, value: maximumDelayDays, to: time)
        else {
            return false
        }
        return time <= now && now <= end && serverAdded.map { $0 <= time } ?? true
    }

    static func timeHasPassed(settings: DigestSettings, now: Date, calendar: Calendar) -> Bool {
        time(settings: settings, now: now, calendar: calendar).map { $0 <= now } ?? false
    }

    /// The digest's time in the week of `now`.
    private static func time(settings: DigestSettings, now: Date, calendar: Calendar) -> Date? {
        let iso = isoCalendar(calendar.timeZone)
        let daysAfterMonday = (settings.weekday + 5) % 7
        guard let monday = iso.dateInterval(of: .weekOfYear, for: now)?.start,
              let day = iso.date(byAdding: .day, value: daysAfterMonday, to: monday)
        else {
            return nil
        }
        return iso.date(bySettingHour: settings.hour, minute: 0, second: 0, of: day)
    }

    /// The Monday of the ISO week before the one of `now`, in the calendar's time zone: the week a digest is
    /// about. Asked for by date, because Matomo resolves `lastWeek` in its own zone and sends no previous
    /// values for it. That it sends them for a Monday's date is read in Matomo's source, not checked on a
    /// server.
    static func lastWeekMonday(now: Date, calendar: Calendar) -> DayStamp {
        let iso = isoCalendar(calendar.timeZone)
        let monday = iso.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return DayStamp(date: monday, calendar: iso).adding(days: -7)
    }

    private static func isoCalendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        return calendar
    }

    // MARK: - Text

    /// `sites` must be all sites of the server: the title adds them up. nil when there are none.
    /// `namesServer` starts the body with the server's name, for when several servers are saved.
    public static func notification(
        sites: [SiteOverviewItem], profile: ServerProfile, locale: Locale, namesServer: Bool = false
    ) -> AlertNotification? {
        guard let text = text(sites: sites, locale: locale, serverName: namesServer ? profile.name : nil) else { return nil }
        return AlertNotification(
            identifier: "digest-\(profile.id.uuidString)",
            title: text.title,
            body: text.body,
            deepLinkURL: DeepLinkRoute.overview(profileID: profile.id).url
        )
    }

    /// `bundle` picks the language (tests); `locale` formats the numbers.
    static func text(
        sites: [SiteOverviewItem], locale: Locale, serverName: String? = nil, bundle: Bundle = .module
    ) -> (title: String, body: String)? {
        guard !sites.isEmpty else { return nil }

        func body(_ text: String) -> String {
            guard let serverName, !serverName.isEmpty else { return text }
            return text.isEmpty ? serverName : "\(serverName): \(text)"
        }
        func percent(_ current: Int, _ previous: Int) -> String? {
            guard previous > 0 else { return nil }
            // Rounded first: a tiny loss is "0%", not "-0%".
            let rounded = Int((Double(current - previous) * 100 / Double(previous)).rounded())
            return (Double(rounded) / 100).formatted(
                .percent.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)).locale(locale)
            )
        }
        func change(_ site: SiteOverviewItem) -> String {
            [MetricFormatter.signedInteger(site.visits - site.previousVisits, locale: locale), percent(site.visits, site.previousVisits)]
                .compactMap { $0 }.joined(separator: ", ")
        }

        // A number the server didn't send is unknown, not 0: then there is no total, or no percentage.
        let title: String
        if sites.allSatisfy(\.reportsVisits) {
            let total = sites.reduce(0) { $0 + $1.visits }
            let before = sites.allSatisfy(\.reportsPreviousVisits) ? sites.reduce(0) { $0 + $1.previousVisits } : 0
            title = if let percent = percent(total, before) {
                String(localized: "Last week: \(total) visits (\(percent))", bundle: bundle, locale: locale)
            } else {
                String(localized: "Last week: \(total) visits", bundle: bundle, locale: locale)
            }
        } else {
            title = String(localized: "Weekly summary", bundle: bundle, locale: locale)
        }

        // The only site's visits are the title's.
        if sites.count == 1, let site = sites.first, site.reportsVisits {
            let text = site.reportsPreviousVisits
                ? String(localized: "\(site.label): \(site.previousVisits) visits the week before.", bundle: bundle, locale: locale)
                : site.label
            return (title, body(text))
        }

        var parts: [String] = []
        if let top = sites.filter({ $0.reportsVisits && $0.visits > 0 }).min(by: { ($1.visits, $0.id) < ($0.visits, $1.id) }) {
            let visits = MetricFormatter.integer(top.visits, locale: locale)
            parts.append(String(localized: "Most visits: \(top.label) (\(visits)).", bundle: bundle, locale: locale))
        }
        // By visits gained or lost, like the dashboard's "What changed" card.
        let changed = sites
            .filter { $0.reportsVisits && $0.reportsPreviousVisits && max($0.visits, $0.previousVisits) >= minimumVisits }
            .map { (site: $0, change: $0.visits - $0.previousVisits) }
            .sorted { ($0.change, $0.site.id) < ($1.change, $1.site.id) }
        if let rise = changed.last, rise.change > 0 {
            parts.append(String(localized: "Biggest rise: \(rise.site.label) (\(change(rise.site))).", bundle: bundle, locale: locale))
        }
        if let fall = changed.first, fall.change < 0 {
            parts.append(String(localized: "Biggest fall: \(fall.site.label) (\(change(fall.site))).", bundle: bundle, locale: locale))
        }
        return (title, body(parts.joined(separator: " ")))
    }
}
