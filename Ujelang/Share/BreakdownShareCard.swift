import CoreTransferable
import SwiftUI
import UjelangCore
import UjelangDesign
import UniformTypeIdentifiers

/// What the image of a report list shows; plain values, so it can travel into the transfer representation.
///
/// The rows are the ones of the list on screen: a report of one site and one period. Nothing of single visitors
/// is part of it.
struct BreakdownShareContent: Sendable {
    /// Most rows of the image.
    static let rowLimit = 10
    /// The image is rendered at a fixed width so it looks the same from every device, as `DashboardShareContent`.
    static let width: CGFloat = DashboardShareContent.width

    let siteName: String
    let host: String
    let siteID: Int
    /// As the dashboard shows it ("Last 7 days", "Dec 1 – 14, 2026").
    let rangeTitle: String
    /// The report's name ("Top Pages").
    let title: String
    let itemHeader: String
    let valueHeader: String
    /// The list as it is on screen; the image shows `shownRows` of it.
    let rows: [RankedRow]
    /// Name of the segment the numbers are filtered by; `nil` for all visits.
    var segmentName: String? = nil
    /// The period total the share percentages are relative to (`nil`: the sum of the rows).
    var total: Int? = nil
    var showsCountryFlags = false

    /// The first ten rows, without the row the server folds the rest into.
    var shownRows: [RankedRow] {
        Array(rows.lazy.filter { !$0.isSummaryRow }.prefix(Self.rowLimit))
    }

    /// What the shares refer to, as in the list: the rows are only its top, but never less than their sum.
    var shareTotal: Int {
        max(total ?? 0, rows.reduce(0) { $0 + $1.value })
    }

    @MainActor
    func renderPNG() -> Data? {
        let renderer = ImageRenderer(
            content: BreakdownShareCard(content: self)
                .environment(\.colorScheme, .light)
                .dynamicTypeSize(.large)
        )
        renderer.scale = 3
        return renderer.uiImage?.pngData()
    }
}

/// Fixed-width card for sharing a report list: site, report and period, the first ten rows with their bars.
struct BreakdownShareCard: View {
    let content: BreakdownShareContent

    var body: some View {
        let rows = content.shownRows
        let maxValue = max(rows.map(\.value).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                SwissSiteBadge(name: content.siteName, siteID: content.siteID, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(content.siteName)
                        .swissFont(size: 17, weight: .semibold)
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .lineLimit(1)
                    if !content.host.isEmpty {
                        Text(content.host)
                            .font(.caption)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(verbatim: "Qumara")
                    .swissFont(size: 13, weight: .bold)
                    .foregroundStyle(SwissTheme.cobalt)
            }

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(content.title)
                        .swissFont(size: 17, weight: .semibold)
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .lineLimit(2)
                    Text(content.rangeTitle)
                        .font(.caption)
                        .foregroundStyle(SwissTheme.inkMuted)
                        .lineLimit(1)
                    if let segmentName = content.segmentName {
                        Label(String(localized: "Segment: \(segmentName)"), systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SwissTheme.indigo)
                            .lineLimit(1)
                    }
                }

                HStack {
                    SwissKicker(content.itemHeader)
                    Spacer()
                    SwissKicker(content.valueHeader)
                }

                VStack(spacing: 12) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(SwissTheme.divider)
                                .frame(height: 1)
                        }
                        RankedRowBarView(
                            row: row, maxValue: maxValue, showsCountryFlag: content.showsCountryFlags, rank: index + 1,
                            totalValue: content.shareTotal
                        )
                    }
                }
            }
            .padding(16)
            .swissCard(cornerRadius: 16)

            Text("Shared from Qumara – Stats for Matomo")
                .font(.caption2)
                .foregroundStyle(SwissTheme.inkMuted)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(20)
        .frame(width: BreakdownShareContent.width)
        .background(SwissTheme.canvas)
    }
}

/// The image of a report list, rendered only when the share sheet asks for it.
struct BreakdownShareImage: Transferable {
    let content: BreakdownShareContent
    /// `Qumara-<site>-<range>-<report>.png`, as the CSV of the same list.
    let fileName: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let data = await item.content.renderPNG() else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
        .suggestedFileName { $0.fileName }
    }
}
