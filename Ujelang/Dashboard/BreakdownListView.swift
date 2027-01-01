import SwiftUI
import UjelangCore
import UjelangDesign

/// Loading state of a lazily loaded report (`BreakdownViewModel`); the dashboard's own lists are `.ready`.
enum BreakdownListState: Equatable {
    case ready
    case loading
    case unavailable
    case failed(String)
}

/// Full searchable breakdown list, up to 50 rows: the dashboard's top lists and the catalog reports.
struct BreakdownListView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.paneLinks) private var paneLinks

    let title: String
    let valueHeader: String
    let rows: [RankedRow]
    let showsCountryFlags: Bool
    let accentColor: Color
    let accentTint: Color
    /// The period total the share percentages are relative to (`nil`: the sum of the listed rows).
    let total: Int?
    /// Site and range for the CSV export; `nil` hides the export button.
    let export: BreakdownExport?
    let state: BreakdownListState
    /// Header of the label column (the CSV uses `export.itemHeader`).
    let itemHeader: String
    /// Makes the trend sheet for a tapped row; `nil` leaves rows inert.
    let makeRowEvolution: ((RankedRow) -> RowEvolutionViewModel)?
    /// Makes the detail sheet for a tapped page row; `nil` for lists of anything else. Only rows with an address
    /// open it.
    let makePageDetail: ((RankedRow) -> PageDetailViewModel?)?
    /// Makes the tracking-link builder; `nil` for lists of anything but campaigns, which then have no button for it.
    let makeCampaignLinkBuilder: (() -> CampaignLinkBuilderModel?)?

    @State private var searchText = ""
    /// The trend sheet on screen.
    @State private var rowEvolution: RowEvolutionViewModel?
    /// The page detail sheet on screen.
    @State private var pageDetail: PageDetailViewModel?
    /// The tracking-link sheet on screen.
    @State private var campaignLinkBuilder: CampaignLinkBuilderModel?
    @Environment(ScreenSheets.self) private var sheets: ScreenSheets?

    init(
        title: String,
        valueHeader: String,
        rows: [RankedRow],
        showsCountryFlags: Bool,
        accentColor: Color = SwissTheme.cobalt,
        accentTint: Color = SwissTheme.cobaltTint,
        total: Int? = nil,
        export: BreakdownExport? = nil,
        state: BreakdownListState = .ready,
        itemHeader: String? = nil,
        makeRowEvolution: ((RankedRow) -> RowEvolutionViewModel)? = nil,
        rowEvolution: RowEvolutionViewModel? = nil,
        makePageDetail: ((RankedRow) -> PageDetailViewModel?)? = nil,
        makeCampaignLinkBuilder: (() -> CampaignLinkBuilderModel?)? = nil
    ) {
        self.makePageDetail = makePageDetail
        self.makeCampaignLinkBuilder = makeCampaignLinkBuilder
        _rowEvolution = State(initialValue: rowEvolution)
        self.state = state
        self.itemHeader = itemHeader ?? String(localized: "ITEM")
        self.makeRowEvolution = makeRowEvolution
        self.title = title
        self.valueHeader = valueHeader
        self.rows = rows
        self.showsCountryFlags = showsCountryFlags
        self.accentColor = accentColor
        self.accentTint = accentTint
        self.total = total
        self.export = export
    }

    /// All listed rows (not only the search matches), as a CSV file.
    private func csvFile(for export: BreakdownExport) -> CSVFile {
        CSVFile(
            fileName: CSVExporter.fileName(site: export.siteName, range: export.range, report: export.reportName),
            contents: CSVExporter.breakdownCSV(
                rows: cappedRows,
                itemHeader: export.itemHeader,
                valueHeader: valueHeader,
                shareHeader: String(localized: "Share %"),
                codeHeader: String(localized: "Country Code"),
                rankHeader: String(localized: "Rank"),
                total: total
            )
        )
    }

    /// The first ten rows as a picture, with the list's title and period.
    private func shareImage(for export: BreakdownExport) -> BreakdownShareImage {
        BreakdownShareImage(
            content: BreakdownShareContent(
                siteName: export.siteName, host: export.host, siteID: export.siteID, rangeTitle: export.range.title(),
                title: title, itemHeader: itemHeader, valueHeader: valueHeader, rows: cappedRows,
                segmentName: export.segmentName, total: total, showsCountryFlags: showsCountryFlags
            ),
            fileName: CSVExporter.fileName(
                site: export.siteName, range: export.range, report: export.reportName, fileExtension: "png"
            )
        )
    }

    private var cappedRows: [RankedRow] {
        Array(rows.prefix(50))
    }

    private var maxValue: Int {
        max(cappedRows.map(\.value).max() ?? 0, 1)
    }

    private var totalValue: Int {
        // Rows are only the top of the list, so their sum overstates each share; never go below it though.
        max(total ?? 0, rows.reduce(0) { $0 + $1.value })
    }

    private var filteredRows: [RankedRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return cappedRows
        }
        return cappedRows.filter { row in
            row.label.localizedCaseInsensitiveContains(query)
                || (row.code?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        ScrollView {
            // The dashboard beside it may show another range by now.
            if paneLinks != nil, let export {
                SwissKicker(export.range.kickerLabel())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 16)
            }
            Group {
                if filteredRows.isEmpty, searchText.isEmpty, state != .ready {
                    stateView
                        .padding(.top, 36)
                } else if filteredRows.isEmpty {
                    if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView.search(text: searchText)
                            .padding(.top, 36)
                    } else {
                        ContentUnavailableView(
                            "No Data",
                            systemImage: "list.bullet",
                            description: Text("No rows were recorded for this period.")
                        )
                        .padding(.top, 36)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        if case let .failed(message) = state {
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(SwissTheme.inkSecondary)
                        }
                        HStack {
                            SwissKicker(itemHeader)
                            Spacer()
                            SwissKicker(valueHeader)
                        }

                        LazyVStack(spacing: 12) {
                            ForEach(Array(filteredRows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    Rectangle()
                                        .fill(SwissTheme.divider)
                                        .frame(height: 1)
                                }

                                rowView(row, rank: index + 1)
                            }
                        }
                    }
                    .padding(16)
                    .swissCard(cornerRadius: 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .toolbar {
            if let makeCampaignLinkBuilder {
                // Also without rows: a link is what brings the first ones.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Create Tracking Link", systemImage: "link.badge.plus") {
                        campaignLinkBuilder = makeCampaignLinkBuilder()
                    }
                }
            }
            if let export, !cappedRows.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    let file = csvFile(for: export)
                    let image = shareImage(for: export)
                    Menu {
                        ShareLink(item: file, preview: SharePreview(file.fileName)) {
                            Label("Share CSV", systemImage: "tablecells")
                        }
                        // Only the row the server folds the rest into: no picture of nothing.
                        if !image.content.shownRows.isEmpty {
                            ShareLink(item: image, preview: SharePreview(image.fileName)) {
                                Label("Share image", systemImage: "photo")
                            }
                        }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if state == .loading, !cappedRows.isEmpty {
                ProgressView()
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 4)
            }
        }
        .sheet(item: $rowEvolution) { viewModel in
            RowEvolutionSheet(viewModel: viewModel)
        }
        .sheet(item: $pageDetail) { viewModel in
            PageDetailSheet(viewModel: viewModel)
        }
        .sheet(item: $campaignLinkBuilder) { model in
            CampaignLinkBuilderSheet(model: model)
        }
        .onChange(of: sheets?.closings) {
            rowEvolution = nil
            pageDetail = nil
            campaignLinkBuilder = nil
        }
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search \(title)"
        )
    }

    @ViewBuilder
    private func rowView(_ row: RankedRow, rank: Int) -> some View {
        let bar = RankedRowBarView(
            row: row,
            maxValue: maxValue,
            showsCountryFlag: showsCountryFlags,
            rank: rank,
            totalValue: totalValue,
            barTint: accentColor
        )
        if let makePageDetail, row.pageURL != nil {
            Button {
                pageDetail = makePageDetail(row)
            } label: {
                bar.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Shows this page's figures, its trend, and where its visitors came from and went next."))
        } else if let makeRowEvolution {
            Button {
                rowEvolution = makeRowEvolution(row)
            } label: {
                bar.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Shows this row's trend over the last 30 days."))
        } else {
            bar
        }
    }

    @ViewBuilder
    private var stateView: some View {
        switch state {
        case .ready:
            EmptyView()
        case .loading:
            ProgressView("Loading…")
                .frame(maxWidth: .infinity)
        case .unavailable:
            ReportUnavailableView()
        case let .failed(message):
            ContentUnavailableView(
                "Couldn't Load",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        }
    }
}

/// The server doesn't have the report, or doesn't let this token read it.
struct ReportUnavailableView: View {
    var body: some View {
        ContentUnavailableView(
            "Not Available on This Server",
            systemImage: "puzzlepiece.extension",
            description: Text("This Matomo server doesn't offer this report, or your token can't read it.")
        )
    }
}
