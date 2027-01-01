import SwiftUI
import UjelangCore
import UjelangDesign

/// Row that opens a report: icon, the report's name, chevron.
struct ReportRowLabel: View {
    let title: String
    let systemImage: String

    init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    init(descriptor: BreakdownDescriptor) {
        self.init(title: descriptor.title, systemImage: descriptor.systemImage)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.subheadline)
                .foregroundStyle(SwissTheme.cobalt)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(.subheadline)
                .foregroundStyle(SwissTheme.inkPrimary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SwissTheme.inkSecondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

/// "More reports": the visitor log, then the catalog reports the dashboard doesn't show, grouped, with "Page Speed"
/// at the top of the pages' and "Map" and "Best Times" at the top of the audience's, then the reports only this server has;
/// each opens lazily.
struct ReportsCatalogCard: View {
    typealias ReportGroup = (group: BreakdownDescriptor.Group, descriptors: [BreakdownDescriptor])

    let destination: SiteDestination
    /// Server-described reports, shown after the built-in groups; one without reports is left out.
    var extraGroups: [ReportGroup] = []

    var groups: [ReportGroup] {
        (BreakdownCatalog.grouped + extraGroups).compactMap { entry in
            let members = entry.descriptors.filter { !BreakdownCatalog.dashboardIDs.contains($0.id) }
            return members.isEmpty ? nil : (entry.group, members)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "square.grid.2x2.fill",
                    tint: SwissTheme.cobalt,
                    background: SwissTheme.cobaltTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "More Reports"))
            }

            RouteLink(route: .visitorLog(destination)) {
                ReportRowLabel(title: String(localized: "Visitor Log"), systemImage: "person.text.rectangle.fill")
            }
            .buttonStyle(.plain)

            ForEach(groups, id: \.group) { entry in
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.group.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SwissTheme.inkSecondary)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    if entry.group == .pages {
                        // No ranked list either: load times.
                        RouteLink(route: .pageSpeed(destination)) {
                            ReportRowLabel(title: String(localized: "Page Speed"), systemImage: "speedometer")
                        }
                        .buttonStyle(.plain)
                    }
                    if entry.group == .audience {
                        // No ranked lists, so not in the catalog: the countries on a map, and the hours of the week.
                        RouteLink(route: .visitorMap(destination)) {
                            ReportRowLabel(title: String(localized: "Map"), systemImage: "globe.europe.africa.fill")
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(SwissTheme.divider).frame(height: 1)
                        RouteLink(route: .bestTimes(destination)) {
                            ReportRowLabel(title: String(localized: "Best Times"), systemImage: "clock.fill")
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(Array(entry.descriptors.enumerated()), id: \.element.id) { index, descriptor in
                        if index > 0 || entry.group == .audience || entry.group == .pages {
                            Rectangle().fill(SwissTheme.divider).frame(height: 1)
                        }
                        RouteLink(route: .report(destination, descriptorID: descriptor.id)) {
                            ReportRowLabel(descriptor: descriptor)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }
}
