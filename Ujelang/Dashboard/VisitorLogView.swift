import SwiftUI
import UIKit
import UjelangCore
import UjelangDesign
import UniformTypeIdentifiers

/// The visits log: one row per visit, expanding to its identifiers and ordered steps, or with those in
/// `VisitDetailView` next to it.
///
/// The screen shows personal data. It has no share or export button, its text cannot be selected, copying
/// stays on this device (`VisitorLogClipboard`), and it is covered whenever the app is not active, because
/// iOS then stores a picture of the screen for the app switcher. On the Mac that includes a window behind another.
struct VisitorLogView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.paneLinks) private var paneLinks
    @Environment(\.layoutGeneration) private var layoutGeneration
    let viewModel: VisitorLogViewModel

    private struct LoadKey: Hashable {
        let filter: VisitLogFilter?
        let refreshNonce: UInt
    }

    private var loadKey: LoadKey {
        LoadKey(filter: viewModel.filter, refreshNonce: viewModel.appState.foregroundRefreshNonce)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SwissKicker(viewModel.range.kickerLabel())
                if let filter = viewModel.filter {
                    filterChip(filter)
                }
                content
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .privacyCovered()
        .navigationTitle(Text("Visitor Log"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .task(id: loadKey) {
            // The screen may already be gone when this gets its turn.
            guard !Task.isCancelled else {
                return
            }
            viewModel.open()
            await viewModel.screenLoad.run(loadKey, in: layoutGeneration) { await viewModel.load() }
        }
        .refreshable {
            // In a task of its own: SwiftUI cancels the refresh action when the view it belongs to changes,
            // for example from "No Data" to the progress view. Closing the screen still ends it.
            await Task { await viewModel.load() }.value
        }
    }

    private func filterChip(_ filter: VisitLogFilter) -> some View {
        Button {
            viewModel.show(only: nil)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.fill")
                    .accessibilityHidden(true)
                Text("Visitor \(filter.visitorID)")
                    .multilineTextAlignment(.leading)
                Image(systemName: "xmark.circle.fill")
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(SwissTheme.cobalt)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(SwissTheme.cobaltTint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Shows all visitors again."))
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.entries.isEmpty {
            emptyContent
                .frame(maxWidth: .infinity)
                .padding(.top, 36)
        } else {
            if case let .failed(message) = viewModel.status {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
            LazyVStack(spacing: 0) {
                ForEach(viewModel.entries) { entry in
                    if entry.id != viewModel.entries.first?.id {
                        Rectangle().fill(SwissTheme.divider).frame(height: 1)
                    }
                    VisitRow(
                        entry: entry,
                        now: viewModel.now,
                        style: paneLinks == nil
                            ? .expandable(isExpanded: viewModel.expandedVisits.contains(entry.id))
                            : .selectable(isSelected: viewModel.selectedVisit?.id == entry.id),
                        activeFilter: viewModel.filter,
                        onTap: { paneLinks == nil ? viewModel.toggle(entry.id) : viewModel.select(entry.id) },
                        onFilter: { viewModel.show(only: $0) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .swissCard(cornerRadius: 16)
            footer
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        switch viewModel.status {
        case .idle, .loading:
            ProgressView("Loading…")
        case .loaded:
            ContentUnavailableView(
                "No Data",
                systemImage: "list.bullet",
                description: Text("No visits were recorded for this period.")
            )
        case .unavailable:
            ContentUnavailableView(
                "Not Available on This Server",
                systemImage: "puzzlepiece.extension",
                description: Text("This Matomo server doesn't offer this report, or your token can't read it.")
            )
        case let .failed(message):
            ContentUnavailableView(
                "Couldn't Load",
                systemImage: "exclamationmark.triangle",
                description: Text(verbatim: message)
            )
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let error = viewModel.loadMoreError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
        }
        if viewModel.canLoadMore {
            Button {
                Task { await viewModel.loadMore() }
            } label: {
                Group {
                    if viewModel.isLoadingMore {
                        ProgressView()
                            .accessibilityLabel(Text("Loading…"))
                    } else {
                        Text("Load More")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SwissTheme.cobalt)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isLoadingMore)
        }
    }
}

/// An identifying value of a visit, present only when the server sent it.
struct VisitIdentifier: Identifiable {
    let title: String
    let value: String
    /// Set for a visitor ID that can be used to filter the log.
    var filter: VisitLogFilter?

    var id: String { title }

    static func all(in entry: VisitLogEntry) -> [VisitIdentifier] {
        [
            entry.ipAddress.map { VisitIdentifier(title: String(localized: "IP"), value: $0) },
            entry.visitorID.map {
                VisitIdentifier(title: String(localized: "Visitor ID"), value: $0, filter: VisitLogFilter(visitorID: $0))
            },
            entry.userID.map { VisitIdentifier(title: String(localized: "User ID"), value: $0) },
        ].compactMap { $0 }
    }
}

/// Copies a visitor's data on this device only: no Universal Clipboard, gone after two minutes.
@MainActor
enum VisitorLogClipboard {
    typealias Write = ([[String: Any]], [UIPasteboard.OptionsKey: Any]) -> Void

    static let lifetime: TimeInterval = 120

    static func copy(
        _ value: String,
        now: Date = Date(),
        write: Write = { UIPasteboard.general.setItems($0, options: $1) }
    ) {
        write(
            [[UTType.utf8PlainText.identifier: value]],
            [.localOnly: true, .expirationDate: now.addingTimeInterval(lifetime)]
        )
    }
}

extension VisitLogEntry {
    /// Flag and city, or country; no flag for Matomo's "xx" (unknown place).
    var placeLabel: String {
        let flag = countryCode.flatMap { MetricFormatter.flagEmoji(countryCode: $0) }
        return [flag, city ?? country ?? String(localized: "(Unknown)")].compactMap { $0 }.joined(separator: " ")
    }
}

struct VisitRow: View {
    enum Style: Equatable {
        /// Opens its details below itself.
        case expandable(isExpanded: Bool)
        /// Opens them in the other half.
        case selectable(isSelected: Bool)
        /// The details themselves.
        case detail
    }

    @Environment(\.locale) private var locale
    let entry: VisitLogEntry
    let now: Date
    let style: Style
    let activeFilter: VisitLogFilter?
    var onTap: () -> Void = {}
    let onFilter: (VisitLogFilter) -> Void

    @State private var copiedIdentifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch style {
            case let .expandable(isExpanded):
                button
                    .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
                if isExpanded {
                    details
                }
            case let .selectable(isSelected):
                button
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            case .detail:
                summary
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: accessibilitySummary))
                details
            }
        }
        .padding(.vertical, 12)
        .openRowMark(style == .selectable(isSelected: true))
    }

    private var button: some View {
        Button(action: onTap) {
            summary
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilitySummary))
        .accessibilityAddTraits(.isButton)
    }

    private var symbol: String? {
        switch style {
        case let .expandable(isExpanded): isExpanded ? "chevron.up" : "chevron.down"
        case .selectable: "chevron.right"
        case .detail: nil
        }
    }

    // MARK: - Summary

    private var place: String {
        entry.city ?? entry.country ?? String(localized: "(Unknown)")
    }

    private var referrer: String? {
        entry.referrerName ?? entry.referrerTypeName
    }

    private var relativeTime: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .named
        // The server's clock can be slightly ahead.
        return formatter.localizedString(for: min(entry.lastActionAt, now), relativeTo: now)
    }

    /// `deviceType` is the server's word, in its language; these stems cover English and German.
    private var deviceSymbol: String {
        let type = entry.deviceType?.lowercased() ?? ""
        if type.contains("tablet") { return "ipad" }
        if type.contains("phone") || type.contains("phablet") { return "iphone" }
        if type.contains("tv") { return "tv" }
        if type.contains("desktop") { return "desktopcomputer" }
        return "laptopcomputer.and.iphone"
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: deviceSymbol)
                .font(.subheadline)
                .foregroundStyle(SwissTheme.cobalt)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                SwissAdaptiveStack(alignment: .firstTextBaseline, spacing: 8, columnSpacing: 2) {
                    Text(verbatim: entry.placeLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .swissLineLimit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: relativeTime)
                        .font(.caption)
                        .foregroundStyle(SwissTheme.inkSecondary)
                }
                SwissAdaptiveStack(alignment: .firstTextBaseline, spacing: 8, columnSpacing: 2) {
                    Text(verbatim: referrer ?? "–")
                        .swissLineLimit()
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        if entry.goalConversions > 0 {
                            Image(systemName: "flag.checkered")
                                .foregroundStyle(SwissTheme.positive)
                        }
                        Text("\(entry.actionCount) actions")
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(SwissTheme.inkSecondary)
            }
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .padding(.top, 3)
            }
        }
    }

    private var accessibilitySummary: String {
        [
            place,
            entry.city == nil ? nil : entry.country,
            relativeTime,
            referrer,
            entry.deviceType,
            String(localized: "\(entry.actionCount) actions"),
            entry.goalConversions > 0 ? String(localized: "Goal reached") : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: - Details

    private var facts: String {
        [
            entry.isReturning ? String(localized: "Returning visitor") : nil,
            entry.durationSeconds.map { MetricFormatter.duration(seconds: $0, locale: locale) },
            entry.browserName,
            entry.osName,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.lastActionAt, format: .dateTime.day().month().year().hour().minute())
                if !facts.isEmpty {
                    Text(verbatim: facts)
                }
            }
            .font(.caption)
            .foregroundStyle(SwissTheme.inkSecondary)

            let identifiers = VisitIdentifier.all(in: entry)
            if !identifiers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(identifiers) { identifierRow($0) }
                }
            }
            if !entry.steps.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(entry.steps.enumerated()), id: \.offset) { _, step in
                        VisitStepRow(step: step)
                    }
                }
            }
        }
        .padding(.leading, 34)
    }

    private func identifierRow(_ identifier: VisitIdentifier) -> some View {
        SwissAdaptiveStack(alignment: .center, spacing: 8, columnSpacing: 2) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: identifier.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(SwissTheme.inkMuted)
                if let filter = identifier.filter, filter != activeFilter {
                    Button {
                        onFilter(filter)
                    } label: {
                        value(identifier.value, color: SwissTheme.cobalt)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Shows only this visitor's visits."))
                } else {
                    value(identifier.value, color: SwissTheme.inkPrimary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                copy(identifier)
            } label: {
                Image(systemName: copiedIdentifier == identifier.id ? "checkmark" : "doc.on.doc")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.cobalt)
                    .frame(minWidth: 44, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Copy \(identifier.title)"))
        }
    }

    private func value(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.footnote.monospaced())
            .foregroundStyle(color)
            .multilineTextAlignment(.leading)
    }

    private func copy(_ identifier: VisitIdentifier) {
        VisitorLogClipboard.copy(identifier.value)
        copiedIdentifier = identifier.id
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedIdentifier == identifier.id {
                copiedIdentifier = nil
            }
        }
    }
}

/// One action of the visit: kind, title, address and time. The address is text only, never a link.
private struct VisitStepRow: View {
    let step: VisitLogStep

    private var kind: (name: String, symbol: String, tint: Color) {
        switch step.kind {
        case .page: (String(localized: "Page"), "doc.text.fill", SwissTheme.cobalt)
        case .outlink: (String(localized: "Outlink"), "arrow.up.forward.app.fill", SwissTheme.cobalt)
        case .download: (String(localized: "Download"), "arrow.down.circle.fill", SwissTheme.cobalt)
        case .event: (String(localized: "Event"), "hand.tap.fill", SwissTheme.indigo)
        case .search: (String(localized: "Site Search"), "magnifyingglass", SwissTheme.indigo)
        case .goal: (String(localized: "Goal"), "flag.checkered", SwissTheme.positive)
        case .ecommerceOrder: (String(localized: "Order"), "cart.fill", SwissTheme.positive)
        case .other: (String(localized: "Action"), "circle.fill", SwissTheme.neutral)
        }
    }

    /// Path and query; the host is the site's own for pages, so it is left out there.
    private var address: String? {
        guard let url = step.url, step.kind == .page,
              let components = URLComponents(string: url), components.host != nil
        else {
            return step.url
        }
        let path = components.path.isEmpty ? "/" : components.path
        return path + (components.query.map { "?\($0)" } ?? "")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kind.symbol)
                .font(.caption)
                .foregroundStyle(kind.tint)
                .frame(width: 18)
                .padding(.top, 2)
                .accessibilityLabel(Text(verbatim: kind.name))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: step.title ?? address ?? kind.name)
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(3)
                if step.title != nil, let address {
                    Text(verbatim: address)
                        .font(.caption2)
                        .foregroundStyle(SwissTheme.inkMuted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let at = step.at {
                Text(at, format: .dateTime.hour().minute())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
