import SwiftUI
import UjelangCore
import UjelangDesign

/// One site: today's visits with the change and the last 7 days, page views, and visitors in the last 30 minutes. Counts
/// only, nothing about a visitor.
struct WatchSiteView: View {
    /// `nil` until there is something from the cache or an answer.
    let content: WatchSiteContent?
    let now: Date

    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        ScrollView {
            if let content {
                VStack(alignment: .leading, spacing: 10) {
                    if let problem = content.problem {
                        WatchProblemLabel(problem: problem)
                    }
                    if content.hasNumbers {
                        numbers(content)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(Text(verbatim: content?.site.siteName ?? ""))
    }

    private func time(of date: Date) -> WidgetNumberTime {
        WidgetNumberTime(fetchedAt: date, now: now, locale: locale, timeZone: timeZone)
    }

    @ViewBuilder
    private func numbers(_ content: WatchSiteContent) -> some View {
        let site = content.site
        let isToday = site.isDemo || time(of: site.fetchedAt).isToday

        VStack(alignment: .leading, spacing: 0) {
            caption(isToday ? Text("Visits today") : Text("Visits"))
            WatchVisits(visits: site.visitsToday, delta: site.delta, size: 34, deltaSize: 15)
        }
        .accessibilityElement(children: .combine)

        if site.sparkline.count > 1 {
            WidgetSparklineView(points: site.sparkline)
                .frame(height: 36)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Text("Visits in the last 7 days: \(site.sparkline.map { MetricFormatter.integer($0.visits) }.joined(separator: ", "))")
                )
        }

        if let pageviews = site.pageviewsToday {
            row(isToday ? Text("Pageviews today") : Text("Pageviews"), pageviews)
        }

        // Before the live counter, which has a time of its own.
        if content.showsTime(now: now) {
            footer(WatchNumbersFooter(time: time(of: site.fetchedAt), isDemo: false))
        }

        if let live = content.live {
            let isOld = content.showsLiveTime(now: now)
            VStack(alignment: .leading, spacing: 0) {
                row(isOld ? Text("Visitors in 30 min") : Text("Visitors in the last 30 min"), live.visitors)
                if isOld {
                    footer(WatchNumbersFooter(time: time(of: live.fetchedAt), isDemo: false))
                }
            }
            .accessibilityElement(children: .combine)
        }

        if site.isDemo {
            footer(WatchNumbersFooter(time: nil, isDemo: true))
        }
    }

    private func footer(_ content: WatchNumbersFooter) -> some View {
        content
            .swissFont(size: 12)
            .foregroundStyle(SwissTheme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func caption(_ text: Text) -> some View {
        text
            .swissFont(size: 13)
            .foregroundStyle(SwissTheme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: Text, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            caption(title)
            Text(MetricFormatter.integer(value))
                .swissFont(size: 20, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
        }
        .accessibilityElement(children: .combine)
    }
}
