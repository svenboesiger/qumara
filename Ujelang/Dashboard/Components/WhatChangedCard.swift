import SwiftUI
import UjelangCore
import UjelangDesign

/// Dashboard card: per report, what gained and lost the most against the window before. A row opens its report.
/// Shown only when something moved enough. On compact width it starts with two rows per report.
struct WhatChangedCard: View {
    let viewModel: MoversViewModel
    let destination: SiteDestination

    @State private var isExpanded: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.hasFold) private var hasFold

    init(viewModel: MoversViewModel, destination: SiteDestination, isExpanded: Bool = false) {
        self.viewModel = viewModel
        self.destination = destination
        _isExpanded = State(initialValue: isExpanded)
    }

    private var canExpand: Bool {
        horizontalSizeClass != .regular && viewModel.sections.contains { $0.previewRows.count < $0.allRows.count }
    }

    private func rows(of section: MoversViewModel.Section) -> [Mover] {
        horizontalSizeClass == .regular || isExpanded ? section.allRows : section.previewRows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                SwissAdaptiveStack(spacing: 9, columnSpacing: 6) {
                    HStack(spacing: 9) {
                        SwissIconBadge(
                            systemImage: "arrow.up.arrow.down",
                            tint: SwissTheme.cobalt,
                            background: SwissTheme.cobaltTint,
                            size: 26,
                            iconScale: 0.48
                        )
                        SwissKicker(String(localized: "What Changed"))
                    }
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                    }
                    if let caption = viewModel.range.moversCaption {
                        Text(verbatim: caption)
                            .swissFont(size: 11)
                            .foregroundStyle(SwissTheme.inkMuted)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                if horizontalSizeClass == .regular, !dynamicTypeSize.isAccessibilitySize {
                    ForEach(sectionRows, id: \.first?.id) { sections in
                        HStack(alignment: .top, spacing: 24) {
                            ForEach(sections) { section in
                                sectionView(section)
                            }
                            if sections.count < sectionRows[0].count {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                            }
                        }
                    }
                } else {
                    ForEach(viewModel.sections) { section in
                        sectionView(section)
                    }
                }
            }

            if canExpand {
                expandButton
            }
        }
        .padding([.horizontal, .top], 16)
        // The button brings its own space around its label.
        .padding(.bottom, canExpand ? 4 : 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }

    /// Side by side on regular width; an open folding iPhone is too narrow for three columns with whole names.
    private var sectionRows: [[MoversViewModel.Section]] {
        let columns = hasFold ? 2 : max(viewModel.sections.count, 1)
        return stride(from: 0, to: viewModel.sections.count, by: columns).map {
            Array(viewModel.sections[$0..<min($0 + columns, viewModel.sections.count)])
        }
    }

    private var expandButton: some View {
        Button {
            withAnimation(.snappy) {
                isExpanded.toggle()
            }
        } label: {
            Text(verbatim: isExpanded ? String(localized: "Show less") : String(localized: "Show all"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SwissTheme.cobalt)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sectionView(_ section: MoversViewModel.Section) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The unit stands over the numbers: pages count hits, the other reports visits.
            HStack {
                SwissKicker(section.descriptor.title)
                Spacer(minLength: 8)
                SwissKicker(section.descriptor.valueHeader)
            }
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ForEach(Array(rows(of: section).enumerated()), id: \.element.id) { index, mover in
                if index > 0 {
                    Rectangle().fill(SwissTheme.divider).frame(height: 1)
                }
                RouteLink(route: .report(destination, descriptorID: section.descriptor.id), row: "\(section.id)/\(mover.id)") {
                    MoverRow(mover: mover, descriptor: section.descriptor)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the report."))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// "/pricing  +312  +48%"
private struct MoverRow: View {
    let mover: Mover
    let descriptor: BreakdownDescriptor

    private var trend: TrendDelta {
        MetricFormatter.trend(current: mover.current, previous: mover.previous)
    }

    private var title: String {
        let base = mover.label.isEmpty ? String(localized: "(Unknown)") : mover.label
        guard descriptor.labelStyle == .country, let code = mover.code, let flag = MetricFormatter.flagEmoji(countryCode: code) else {
            return base
        }
        return "\(flag) \(base)"
    }

    private var spokenValue: String {
        let current = MetricFormatter.integer(mover.current)
        let previous = MetricFormatter.integer(mover.previous)
        return String(
            localized: "\(descriptor.valueHeader): \(current), before: \(previous), \(trend.accessibilityText)",
            comment: "VoiceOver, What Changed card: unit, current value, value in the window before, change (up 48 percent)"
        )
    }

    var body: some View {
        SwissAdaptiveStack(spacing: 8, columnSpacing: 2) {
            Text(verbatim: title)
                .font(.subheadline)
                .foregroundStyle(SwissTheme.inkPrimary)
                .swissLineLimit()
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: MetricFormatter.signedInteger(mover.change))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SwissDeltaStyle(direction: mover.change > 0 ? .up : .down).foreground)
                Text(verbatim: MetricFormatter.moverChange(mover))
                    .swissFont(size: 11, weight: .medium)
                    .foregroundStyle(SwissTheme.inkMuted)
                    .frame(minWidth: 42, alignment: .trailing)
            }
            .monospacedDigit()
            .fixedSize()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: spokenValue))
    }
}
