import CoreTransferable
import SwiftUI
import UjelangCore
import UjelangDesign
import UniformTypeIdentifiers

/// What the share image shows; plain values, so it can travel into the transfer representation.
struct DashboardShareContent: Sendable {
    let siteName: String
    let siteID: Int
    let host: String
    let snapshot: SiteDashboardSnapshot
    /// Name of the segment the numbers are filtered by; `nil` for all visits.
    var segmentName: String? = nil

    /// The image is rendered at a fixed width so it looks the same from every device.
    static let width: CGFloat = 390

    @MainActor
    func renderPNG() -> Data? {
        let renderer = ImageRenderer(
            content: DashboardShareCard(content: self)
                .environment(\.colorScheme, .light)
                .dynamicTypeSize(.large)
        )
        renderer.scale = 3
        return renderer.uiImage?.pngData()
    }
}

/// Fixed-width summary card for sharing: site, range, hero visits with delta, trend and metric table.
struct DashboardShareCard: View {
    let content: DashboardShareContent

    private var snapshot: SiteDashboardSnapshot { content.snapshot }

    private var delta: TrendDelta? {
        snapshot.previousSummary.map { MetricFormatter.trend(current: snapshot.summary.visits, previous: $0.visits) }
    }

    var body: some View {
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

            VStack(alignment: .leading, spacing: 6) {
                SwissKicker(String(localized: "\(ChartMetric.visits.kickerTitle) · \(snapshot.range.kickerLabel())"))
                HStack(alignment: .center, spacing: 10) {
                    Text(MetricFormatter.integer(snapshot.summary.visits))
                        .swissFont(size: 34, weight: .bold)
                        .tracking(-0.7)
                        .monospacedDigit()
                        .foregroundStyle(SwissTheme.inkPrimary)
                    if let delta {
                        DeltaBadge(delta: delta)
                    }
                }
                if let segmentName = content.segmentName {
                    Label(String(localized: "Segment: \(segmentName)"), systemImage: "line.3.horizontal.decrease.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SwissTheme.indigo)
                }
                if delta != nil, let caption = snapshot.range.comparisonCaption {
                    Text(caption)
                        .font(.caption2)
                        .foregroundStyle(SwissTheme.inkMuted)
                }
                if snapshot.sparkline.count >= 2 {
                    SwissMiniSparkline(points: snapshot.sparkline, direction: delta?.direction ?? .flat)
                        .frame(height: 56)
                        .padding(.top, 4)
                }
            }
            .padding(16)
            .swissCard(cornerRadius: 16)

            SwissMetricTableCard(items: DashboardMetricItems.items(for: snapshot))

            Text("Shared from Qumara – Stats for Matomo")
                .font(.caption2)
                .foregroundStyle(SwissTheme.inkMuted)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(20)
        .frame(width: DashboardShareContent.width)
        .background(SwissTheme.canvas)
    }
}

/// The share image, rendered only when the share sheet asks for it.
struct DashboardShareImage: Transferable {
    let content: DashboardShareContent

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let data = await item.content.renderPNG() else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }
        .suggestedFileName { item in
            "Qumara-\(item.content.siteName).png"
        }
    }
}

/// A CSV file for the share sheet, written to a temporary folder when it is shared.
struct CSVFile: Transferable {
    let fileName: String
    let contents: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("csv-export-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(file.fileName)
            // A byte-order mark lets spreadsheet apps read umlauts in UTF-8.
            try Data(("\u{FEFF}" + file.contents).utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Where a breakdown list came from, for its CSV export and its image.
struct BreakdownExport {
    let siteName: String
    /// For the image's badge and the line under the site's name.
    let siteID: Int
    let host: String
    let range: DashboardRange
    /// The report's name in the file name ("Top Pages").
    let reportName: String
    /// Column header for the item labels ("Page", "Referrer", "Country").
    let itemHeader: String
    /// Name of the segment the rows are filtered by, for the image; `nil` for all visits.
    var segmentName: String? = nil
}
