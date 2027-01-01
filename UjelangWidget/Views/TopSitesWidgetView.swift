import SwiftUI
import UjelangCore
import UjelangDesign
import WidgetKit

/// Pure SwiftUI widget view for `TopSitesWidget`: the visits of the top sites next to those of the period before.
/// `.systemMedium` has the total and a bar per site, `.systemSmall` the total alone.
struct TopSitesWidgetView: View {
    let entry: TopSitesWidgetEntryData
    private let familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily

    init(entry: TopSitesWidgetEntryData, familyOverride: WidgetFamily? = nil) {
        self.entry = entry
        self.familyOverride = familyOverride
    }

    private var family: WidgetFamily {
        familyOverride ?? environmentFamily
    }

    /// Both sizes add up the same sites.
    private var sites: [SiteOverviewItem] {
        Array(entry.sites.prefix(4))
    }

    /// Something to show: neither a hint nor an empty list.
    private var hasNumbers: Bool {
        entry.status.noDataReason == nil && !entry.lacksFavourites && !sites.isEmpty
    }

    private var headerTitle: String {
        entry.isDemo
            ? String(localized: "OVERVIEW · \(entry.period.mediumHeaderLabel)")
            : "\(entry.profileName.uppercased()) · \(entry.period.mediumHeaderLabel)"
    }

    var body: some View {
        switch (family, hasNumbers) {
        case (.systemSmall, true):
            TopSitesTotalView(entry: entry, sites: sites)
        case (.systemSmall, false):
            smallHintView
        case (_, true):
            TopSitesComparisonView(entry: entry, sites: sites)
        case (_, false):
            mediumHintView
        }
    }

    private var smallHintView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                SwissKicker(entry.scope == .favourites ? String(localized: "FAVOURITES") : String(localized: "TOP SITES"), size: 9.5, tracking: 0.5)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                Text(entry.period.shortBadge)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(SwissTheme.cobalt)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(SwissTheme.cobaltTint, in: Capsule())
                    .fixedSize()
            }

            if let reason = entry.status.noDataReason {
                Spacer(minLength: 2)
                WidgetNoDataView(reason: reason, compact: true)
                Spacer(minLength: 0)
            } else if entry.lacksFavourites {
                Spacer(minLength: 2)
                WidgetNoFavouritesView(compact: true)
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                Text("No sites available.")
                    .font(.caption)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)

            if entry.status.noDataReason == nil {
                // The header has no room for a tag in the compact size, so DEMO sits by the timestamp.
                HStack(spacing: 5) {
                    WidgetTimestampFooter(fetchedAt: entry.fetchedAt, isStale: entry.isStale)
                    Spacer(minLength: 2)
                    WidgetStatusTag(isDemo: entry.isDemo, isStale: false)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(smallHintAccessibilityLabel)
    }

    private var smallHintAccessibilityLabel: String {
        if let reason = entry.status.noDataReason {
            return String(localized: "Top Sites, \(entry.profileName): \(WidgetNoDataView.message(for: reason))")
        }
        if entry.lacksFavourites {
            return String(localized: "Top Sites, \(entry.profileName): \(WidgetNoFavouritesView.message)")
        }
        return String(localized: "Top Sites, \(entry.period.displayTitle): No sites available.")
    }

    private var mediumHintView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if entry.scope == .favourites {
                    // A long server name gives way to the period.
                    ViewThatFits(in: .horizontal) {
                        if !entry.isDemo {
                            favouritesHeader("\(entry.profileName.uppercased()) · \(entry.period.mediumHeaderLabel)")
                        }
                        favouritesHeader(entry.period.mediumHeaderLabel)
                    }
                } else {
                    SwissKicker(headerTitle, size: 10, tracking: 0.7)
                }

                Spacer(minLength: 6)

                WidgetStatusTag(isDemo: entry.isDemo, isStale: entry.isStale)

                if entry.status.noDataReason == nil {
                    Text(entry.fetchedAt, format: .dateTime.hour().minute())
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(SwissTheme.inkMuted)
                        .monospacedDigit()
                }
            }

            if let reason = entry.status.noDataReason {
                Spacer(minLength: 0)
                WidgetNoDataView(reason: reason)
                Spacer(minLength: 0)
            } else if entry.lacksFavourites {
                Spacer(minLength: 0)
                WidgetNoFavouritesView()
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                Text("No sites available.")
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func favouritesHeader(_ rest: String) -> some View {
        SwissKicker(String(localized: "FAVOURITES · \(rest)"), size: 10, tracking: 0.7)
    }
}
