import Foundation

/// Answer to "how many people are on a site right now?" for Siri and Shortcuts (P1.4). The number is always one
/// the server sent for this question, never a cached one.
public struct LiveVisitorsAnswer: Sendable, Equatable {
    public let siteID: Int
    public let siteName: String
    /// Visitors in the last 30 minutes; `nil` when there is nothing to report.
    public let visitors: Int?
    public let status: SiteVisitsAnswer.Status

    public init(siteID: Int, siteName: String, visitors: Int?, status: SiteVisitsAnswer.Status) {
        self.siteID = siteID
        self.siteName = siteName
        self.visitors = visitors
        self.status = status
    }

    /// One sentence for Siri to speak and Shortcuts to show.
    public func dialog(locale: Locale = .autoupdatingCurrent) -> String {
        if let problem = SiteInsightDialog.problem(status, siteName: siteName) {
            return problem
        }
        guard let visitors else {
            return SiteVisitsAnswer.message(for: .unreachable)
        }
        let sentence = String(localized: "\(siteName): \(visitors) visitors in the last 30 minutes.", bundle: .module, locale: locale)
        return SiteInsightDialog.flagged(sentence, status: status)
    }
}

/// Answer to "what are the top pages of a site?" for Siri and Shortcuts (P1.4).
public struct TopPagesAnswer: Sendable, Equatable {
    /// Pages the dialog names.
    public static let spokenPages = 3

    public let siteID: Int
    public let siteName: String
    public let period: WidgetPeriod
    /// As the server sent them, busiest first.
    public let pages: [RankedRow]
    public let status: SiteVisitsAnswer.Status

    public init(siteID: Int, siteName: String, period: WidgetPeriod, pages: [RankedRow], status: SiteVisitsAnswer.Status) {
        self.siteID = siteID
        self.siteName = siteName
        self.period = period
        self.pages = pages
        self.status = status
    }

    /// The pages' labels, without the row Matomo folds the rest into: what the Shortcuts action returns.
    public var names: [String] {
        pages.filter { !$0.isSummaryRow }.map { SiteInsightDialog.oneLine($0.label) }
    }

    /// One sentence for Siri to speak and Shortcuts to show: the first three pages with their views.
    public func dialog(locale: Locale = .autoupdatingCurrent) -> String {
        if let problem = SiteInsightDialog.problem(status, siteName: siteName) {
            return problem
        }
        let spoken = pages.lazy.filter { !$0.isSummaryRow }.prefix(Self.spokenPages).map { row in
            let label = SiteInsightDialog.oneLine(row.label)
            let views = row.value
            return String(localized: "\(label) with \(views) views", bundle: .module, locale: locale)
        }
        guard !spoken.isEmpty else {
            return String(localized: "\(siteName) has no page views in this period.", bundle: .module, locale: locale)
        }
        let list = spoken.joined(separator: ", ")
        let sentence = switch period {
        case .day: String(localized: "Top pages of \(siteName) today: \(list).", bundle: .module, locale: locale)
        case .week: String(localized: "Top pages of \(siteName) this week: \(list).", bundle: .module, locale: locale)
        case .month: String(localized: "Top pages of \(siteName) this month: \(list).", bundle: .module, locale: locale)
        case .last7: String(localized: "Top pages of \(siteName) in the last 7 days: \(list).", bundle: .module, locale: locale)
        case .last30: String(localized: "Top pages of \(siteName) in the last 30 days: \(list).", bundle: .module, locale: locale)
        }
        return SiteInsightDialog.flagged(sentence, status: status)
    }
}

/// A site's last 7 days in up to three sentences, for Siri and Shortcuts (P1.4): `SiteBriefing.headline`.
public struct SiteSummaryAnswer: Sendable, Equatable {
    public let siteID: Int
    public let siteName: String
    /// Each without a full stop, in the app's language.
    public let sentences: [String]
    public let status: SiteVisitsAnswer.Status

    public init(siteID: Int, siteName: String, sentences: [String], status: SiteVisitsAnswer.Status) {
        self.siteID = siteID
        self.siteName = siteName
        self.sentences = sentences
        self.status = status
    }

    /// What Siri speaks and Shortcuts shows and returns.
    public func dialog() -> String {
        if let problem = SiteInsightDialog.problem(status, siteName: siteName) {
            return problem
        }
        guard !sentences.isEmpty else {
            return SiteVisitsAnswer.message(for: .unreachable)
        }
        let text = sentences.joined(separator: ". ")
        let sentence = String(localized: "\(siteName) in the last 7 days: \(text).", bundle: .module)
        return SiteInsightDialog.flagged(sentence, status: status)
    }
}

/// The figures for the "Make Report" action (P3.2): a site's dashboard for one period, without a segment.
public struct SiteReportAnswer: Sendable, Equatable {
    public let profileID: UUID
    /// Name, address and currency as the app knows them; only a name when it knows nothing else.
    public let site: MatomoSite
    /// `nil` when there is nothing to make a report from; `status` says why.
    public let snapshot: SiteDashboardSnapshot?
    /// `.stale`: the server couldn't be reached and the figures are the app's copy of earlier that day.
    public let status: SiteVisitsAnswer.Status

    public init(profileID: UUID, site: MatomoSite, snapshot: SiteDashboardSnapshot?, status: SiteVisitsAnswer.Status) {
        self.profileID = profileID
        self.site = site
        self.snapshot = snapshot
        self.status = status
    }

    /// Why there is no report, in the words the widgets and the other actions use; `nil` when there are figures.
    public var problem: String? {
        if let problem = SiteInsightDialog.problem(status, siteName: site.name) {
            return problem
        }
        return snapshot == nil ? SiteVisitsAnswer.message(for: .unreachable) : nil
    }
}

/// What the answers say alike.
enum SiteInsightDialog {
    /// The sentence for an answer without figures; `nil` when there are some.
    static func problem(_ status: SiteVisitsAnswer.Status, siteName: String) -> String? {
        switch status {
        case .needsData(.unavailable):
            String(localized: "Live data is not available on this server.", bundle: .module)
        case let .needsData(reason):
            SiteVisitsAnswer.message(for: reason)
        case .siteNotFound:
            String(localized: "\(siteName) is no longer available on this server.", bundle: .module)
        case .live, .stale, .demo:
            nil
        }
    }

    static func flagged(_ sentence: String, status: SiteVisitsAnswer.Status) -> String {
        status == .demo ? String(localized: "Demo data.", bundle: .module) + " " + sentence : sentence
    }

    /// Labels come from the server: a line break in one must not break the sentence.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
