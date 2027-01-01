import SwiftUI
import UjelangCore
import UjelangDesign

/// The first screen: today's visits of the favourites, then of the busiest other sites of the active server.
struct WatchSitesView: View {
    /// `nil` until there is something from the cache or an answer.
    let content: WatchSitesContent?
    /// Whether the iPhone handed over a server, or Demo Mode is on.
    let isConnected: Bool
    let now: Date
    let startDemoMode: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    private var numberTime: WidgetNumberTime? {
        content.map { WidgetNumberTime(fetchedAt: $0.fetchedAt, now: now, locale: locale, timeZone: timeZone) }
    }

    private var title: Text {
        guard isConnected, let content, content.hasSites else { return Text(verbatim: "Qumara") }
        return content.isDemo || numberTime?.isToday == true ? Text("Visits today") : Text("Visits")
    }

    var body: some View {
        List {
            if !isConnected {
                WatchConnectHint(startDemoMode: startDemoMode)
                    .listRowBackground(Color.clear)
            } else if let content {
                if let problem = content.problem {
                    WatchProblemLabel(problem: problem)
                        .listRowBackground(Color.clear)
                }
                // Before the numbers, which nobody should take for new ones.
                if content.showsTime(now: now) {
                    WatchNumbersFooter(time: numberTime, isDemo: false)
                        .swissFont(size: 12)
                        .foregroundStyle(SwissTheme.inkSecondary)
                        .listRowBackground(Color.clear)
                }
                if !content.favourites.isEmpty {
                    Section {
                        rows(content.favourites, of: content)
                    } header: {
                        Text("Favourites")
                    } footer: {
                        if content.others.isEmpty { footer(content) }
                    }
                }
                if !content.others.isEmpty {
                    Section {
                        rows(content.others, of: content)
                    } header: {
                        // Alone, the title says it all.
                        if !content.favourites.isEmpty { Text("Top Sites") }
                    } footer: {
                        footer(content)
                    }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle(title)
    }

    private func rows(_ sites: [SiteOverviewItem], of content: WatchSitesContent) -> some View {
        ForEach(sites) { site in
            NavigationLink(value: WatchSiteRoute(profileID: content.profileID, siteID: site.id)) {
                WatchSiteRow(site: site)
            }
        }
    }

    private func footer(_ content: WatchSitesContent) -> some View {
        WatchNumbersFooter(time: nil, isDemo: content.isDemo)
    }
}

/// One site of the list.
struct WatchSiteRow: View {
    let site: SiteOverviewItem

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                // Large text needs the whole width.
                if !dynamicTypeSize.isAccessibilitySize {
                    Circle()
                        .fill(SwissSiteAccent.color(for: site.id))
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Text(site.label)
                    .swissFont(size: 15, weight: .medium)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .minimumScaleFactor(0.6)
            }
            WatchVisits(
                visits: site.visits, delta: MetricFormatter.trend(current: site.visits, previous: site.comparableVisits), size: 17,
                deltaSize: 13
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Before the iPhone handed over a server.
struct WatchConnectHint: View {
    let startDemoMode: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Open Qumara on your iPhone to connect.")
                .swissFont(size: 15)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: startDemoMode) {
                Text("Try Demo Mode")
                    .swissFont(size: 15, weight: .medium)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
    }
}
