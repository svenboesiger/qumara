import SwiftUI
import UjelangCore
import UjelangDesign

private struct EcommerceLoadKey: Hashable {
    let dimension: ProductDimension
    let refreshNonce: UInt
}

/// A shop's numbers for the dashboard's range, abandoned carts, and what was sold by name, SKU or category.
struct EcommerceView: View {
    @Bindable var viewModel: EcommerceViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var currencyCode: String? { viewModel.site.currency }
    private var list: EcommerceViewModel.ProductList { viewModel.list(viewModel.dimension) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SwissKicker(viewModel.snapshot.range.kickerLabel())
                if let message = viewModel.summaryMessage {
                    warning(message)
                }
                EcommerceTiles(summary: viewModel.snapshot.summary, currencyCode: currencyCode)
                abandonedCarts
                productCard
            }
            .padding(16)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle(Text("Ecommerce"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .toolbar {
            if !list.rows.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    let file = csvFile
                    ShareLink(item: file, preview: SharePreview(file.fileName)) {
                        Label("Export CSV", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .task(id: EcommerceLoadKey(dimension: viewModel.dimension, refreshNonce: viewModel.appState.foregroundRefreshNonce)) {
            await viewModel.load()
        }
        .refreshable {
            await viewModel.refresh()
        }
    }

    @ViewBuilder
    private var abandonedCarts: some View {
        if let carts = viewModel.snapshot.summary.abandonedCarts {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { abandonedTexts(carts) }
                VStack(alignment: .leading, spacing: 2) { abandonedTexts(carts) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .swissCard(cornerRadius: 16)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func abandonedTexts(_ carts: Int) -> some View {
        Text("\(carts) abandoned carts")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SwissTheme.inkPrimary)
        if carts > 0, let revenue = viewModel.snapshot.summary.abandonedRevenue {
            Spacer(minLength: 0)
            Text("\(GoalSummary.formatRevenue(revenue, currencyCode: currencyCode)) left in cart")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(SwissTheme.inkSecondary)
        }
    }

    private var productCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SwissKicker(String(localized: "Products"))
                .accessibilityAddTraits(.isHeader)
            dimensionPicker
            switch list.status {
            case .unavailable:
                Text("Not Available on This Server")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            case let .failed(message):
                warning(message)
            case .idle, .loading, .loaded:
                EmptyView()
            }
            if !list.rows.isEmpty {
                // Not lazy: 50 rows at most.
                VStack(spacing: 12) {
                    ForEach(Array(list.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle().fill(SwissTheme.divider).frame(height: 1)
                        }
                        productRow(row)
                    }
                }
            } else if list.status == .loaded {
                Text("No data recorded for this period.")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
            } else if list.status == .idle || list.status == .loading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text("Loading…"))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }

    /// Segments don't grow with the text size, so the largest sizes get a menu.
    @ViewBuilder
    private var dimensionPicker: some View {
        let picker = Picker(selection: $viewModel.dimension) {
            ForEach(ProductDimension.allCases, id: \.self) { dimension in
                Text(verbatim: Self.title(dimension)).tag(dimension)
            }
        } label: {
            Text("Products")
        }
        if dynamicTypeSize.isAccessibilitySize {
            picker.pickerStyle(.menu).tint(SwissTheme.cobalt)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private func productRow(_ row: ProductRow) -> some View {
        let highest = viewModel.list(viewModel.dimension).rows.map(\.revenue).max() ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            SwissAdaptiveStack(alignment: .firstTextBaseline, spacing: 8, columnSpacing: 2) {
                Text(verbatim: row.label.isEmpty ? String(localized: "(Unknown)") : row.label)
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                Spacer(minLength: 0)
                Text(verbatim: GoalSummary.formatRevenue(row.revenue, currencyCode: currencyCode))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
            }
            SwissAdaptiveStack(spacing: 10, columnSpacing: 2) {
                Text("\(row.orders) orders")
                Text("\(row.quantity) sold")
            }
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(SwissTheme.inkSecondary)
            SwissProgressTrack(fraction: highest > 0 ? row.revenue / highest : 0, height: 4, tint: SwissTheme.cobalt)
        }
        .accessibilityElement(children: .combine)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(SwissTheme.inkSecondary)
    }

    private static func title(_ dimension: ProductDimension) -> String {
        switch dimension {
        case .name: String(localized: "Name")
        case .sku: String(localized: "SKU")
        case .category: String(localized: "Category")
        }
    }

    private var csvFile: CSVFile {
        let dimension = Self.title(viewModel.dimension)
        let revenue = String(localized: "Revenue") + (currencyCode.map { " (\($0))" } ?? "")
        return CSVFile(
            fileName: CSVExporter.fileName(
                site: viewModel.site.name, range: viewModel.snapshot.range, report: "\(String(localized: "Products")) \(dimension)"
            ),
            contents: CSVExporter.productsCSV(
                rows: list.rows,
                header: [String(localized: "Rank"), dimension, revenue, String(localized: "Orders"), String(localized: "Quantity")]
            )
        )
    }
}
