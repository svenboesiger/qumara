import SwiftUI
import UjelangCore
import UjelangDesign

/// Per-site analytics dashboard with Swiss editorial hero trend card, unified 3×2 metric table, and breakdown cards.
struct SiteDashboardView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let viewModel: SiteDashboardViewModel
    @Environment(ScreenSheets.self) private var sheets: ScreenSheets?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutGeneration) private var layoutGeneration
    @Environment(\.tablePose) private var tablePose
    @Environment(\.paneLinks) private var paneLinks
    /// The detail sheet of a row of the pages card.
    @State private var pageDetail: PageDetailViewModel?
    /// The Ask sheet of the summary card; its questions and answers end with it.
    @State private var ask: AskViewModel?
    /// The options sheet of the PDF report, with the figures of the moment it was opened.
    @State private var report: ReportDraft?
    /// The "Year in Review" sheet of the site that was on screen when it was opened.
    @State private var yearInReview: YearInReviewViewModel?

    private var loadKey: DashboardLoadKey {
        DashboardLoadKey(
            profileID: viewModel.profileID,
            siteID: viewModel.site.id,
            range: viewModel.range,
            segment: viewModel.segmentDefinition,
            foregroundRefreshNonce: viewModel.appState.foregroundRefreshNonce
        )
    }

    private var livePollKey: LivePollKey {
        LivePollKey(
            profileID: viewModel.profileID,
            siteID: viewModel.site.id,
            range: viewModel.range,
            segment: viewModel.segmentDefinition,
            isActive: scenePhase == .active
        )
    }

    /// Where the cards' links lead.
    private var destination: SiteDestination {
        SiteDestination(profileID: viewModel.profileID, site: viewModel.site)
    }

    private var displayHost: String {
        viewModel.site.displayHost
    }

    private var page: some View {
        ScrollView {
            // Not lazy: with an accessibility client active (VoiceOver), a card that shrinks while the cards below
            // it are off screen sends a LazyVStack into an endless placement loop and the app hangs (seen on
            // iOS 26.5). There are about ten cards and none starts work when it appears, so laziness gains nothing.
            VStack(spacing: 14) {
                presetPicker

                if let segments = viewModel.availableSegments, !segments.isEmpty || viewModel.selectedSegment != nil {
                    SegmentFilterChip(
                        segments: segments,
                        selection: Binding(get: { viewModel.selectedSegment }, set: { viewModel.selectedSegment = $0 })
                    )
                }

                if !viewModel.isDemoProfile, !viewModel.isShowingStaleData,
                   RefreshStatusLabel.isVisible(fetchedAt: viewModel.snapshot?.fetchedAt, isLoading: viewModel.isLoading)
                {
                    RefreshStatusLabel(fetchedAt: viewModel.snapshot?.fetchedAt, isLoading: viewModel.isLoading)
                }

                if viewModel.isShowingStaleData, let snapshot = viewModel.snapshot {
                    StaleDataBanner(
                        fetchedAt: snapshot.fetchedAt,
                        errorMessage: viewModel.errorMessage,
                        onEditServer: editServerAction
                    ) {
                        Task {
                            await viewModel.loadAll(forceRefresh: true)
                        }
                    }
                }

                dashboardContent
            }
            // As wide as offered: a card too wide for the screen (largest text sizes) must not move the others.
            .frame(minWidth: 0, maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 24)
            .frame(maxWidth: horizontalSizeClass == .regular ? 860 : .infinity)
            .frame(maxWidth: .infinity)
        }
    }

    /// The iPhone stands half folded on a table: the chart on the upper half, everything to tap on the lower one.
    private func tablePage(_ pose: TablePose) -> some View {
        GeometryReader { proxy in
            VStack(spacing: pose.gap) {
                Group {
                    if let snapshot = viewModel.snapshot, !viewModel.isSegmentEmpty {
                        ViewThatFits(in: .vertical) {
                            trendCard(for: snapshot).environment(\.fillsHeight, true)
                            ScrollView { trendCard(for: snapshot) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    } else {
                        Color.clear
                    }
                }
                .frame(height: max(0, pose.foldTop - proxy.frame(in: .global).minY))
                page
            }
        }
    }

    var body: some View {
        Group {
            if let tablePose {
                tablePage(tablePose)
            } else {
                page
            }
        }
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle(viewModel.site.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(SwissTheme.canvas, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                siteTitleMenu
            }
            if viewModel.snapshot != nil, !viewModel.isSegmentEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    reportsMenu
                }
            }
            if let snapshot = viewModel.snapshot {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink(
                            item: DashboardShareImage(content: DashboardShareContent(
                                siteName: viewModel.site.name,
                                siteID: viewModel.site.id,
                                host: displayHost,
                                snapshot: snapshot,
                                segmentName: snapshot.segment == nil ? nil : viewModel.selectedSegment?.name
                            )),
                            preview: SharePreview(viewModel.site.name, image: Image(systemName: "chart.xyaxis.line"))
                        ) {
                            Label("Share image", systemImage: "photo")
                        }
                        Button {
                            report = viewModel.makeReportContent().map(ReportDraft.init)
                        } label: {
                            Label("Share PDF report…", systemImage: "doc.richtext")
                        }
                        Button {
                            yearInReview = viewModel.makeYearInReviewViewModel()
                        } label: {
                            Label("Year in Review…", systemImage: "chart.bar.xaxis")
                        }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .refreshable {
            await viewModel.screenLoad.refresh { await viewModel.refresh() }
        }
        .task(id: loadKey) {
            await viewModel.screenLoad.run(loadKey, in: layoutGeneration) { await viewModel.loadAll() }
        }
        .sheet(item: $pageDetail) { viewModel in
            PageDetailSheet(viewModel: viewModel)
        }
        .sheet(item: $ask) { viewModel in
            AskSheet(viewModel: viewModel)
        }
        .sheet(item: $report) { draft in
            ReportOptionsSheet(content: draft.content)
        }
        .sheet(item: $yearInReview) { viewModel in
            YearInReviewSheet(viewModel: viewModel)
        }
        .onChange(of: sheets?.closings) {
            pageDetail = nil
            ask = nil
            report = nil
            yearInReview = nil
        }
        // Real-time visitors: polls only while this screen is visible and the app is active.
        .task(id: livePollKey) {
            guard livePollKey.isActive else {
                return
            }
            await viewModel.pollLiveVisitors()
        }
        .onChange(of: livePollKey) { _, key in
            if key.range != .preset(.today) {
                viewModel.clearLiveVisitors()
            }
        }
    }

    /// Every report of the site, one tap from the top: the cards that lead to them are a long way down.
    private var reportsMenu: some View {
        Menu {
            Section {
                reportButton(String(localized: "Visitor Log"), "person.text.rectangle.fill", .visitorLog(destination))
                reportButton(String(localized: "Map"), "globe.europe.africa.fill", .visitorMap(destination))
                reportButton(String(localized: "Best Times"), "clock.fill", .bestTimes(destination))
                reportButton(String(localized: "Page Speed"), "speedometer", .pageSpeed(destination))
                if let goals = viewModel.goals, !goals.goals.isEmpty, goals.siteID == viewModel.site.id {
                    reportButton(String(localized: "Goals"), "flag.fill", .goals(destination))
                }
                if viewModel.visibleEcommerce != nil {
                    reportButton(String(localized: "Ecommerce"), "cart.fill", .ecommerce(destination))
                }
            }
            ForEach(BreakdownCatalog.grouped + viewModel.serverReportGroups, id: \.group) { entry in
                if !entry.descriptors.isEmpty {
                    Menu(entry.group.title) {
                        ForEach(entry.descriptors, id: \.id) { descriptor in
                            reportButton(descriptor.title, descriptor.systemImage, .report(destination, descriptorID: descriptor.id))
                        }
                    }
                }
            }
        } label: {
            Label("Reports", systemImage: "list.bullet")
        }
    }

    private func reportButton(_ title: String, _ systemImage: String, _ route: AppRoute) -> some View {
        Button {
            if let paneLinks {
                paneLinks.open(route, nil)
            } else {
                viewModel.appState.shownPath.append(route)
            }
        } label: {
            Label(title, systemImage: systemImage)
        }
    }

    private var siteTitleMenu: some View {
        Menu {
            ForEach(viewModel.availableSites) { candidate in
                Button {
                    switchToSite(candidate)
                } label: {
                    HStack {
                        Text(candidate.name)
                        if candidate.id == viewModel.site.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Divider()
            Button {
                sheets?.current = .target(destination)
            } label: {
                Label("Monthly target…", systemImage: "target")
            }
        } label: {
            HStack(spacing: 8) {
                SwissSiteBadge(name: viewModel.site.name, siteID: viewModel.site.id, size: 24)

                VStack(alignment: .leading, spacing: 0) {
                    Text(viewModel.site.name)
                        .swissFont(size: 14.5, weight: .semibold)
                        .foregroundStyle(SwissTheme.inkPrimary)
                        .lineLimit(1)

                    if !displayHost.isEmpty {
                        Text(displayHost)
                            .swissFont(size: 10.5)
                            .foregroundStyle(SwissTheme.inkMuted)
                            .lineLimit(1)
                    }
                }

                Image(systemName: "chevron.down")
                    .swissFont(size: 8.5, weight: .bold)
                    .foregroundStyle(SwissTheme.inkSecondary)
                    .frame(width: 18, height: 18)
                    .background(SwissTheme.surfaceSubtle, in: Circle())
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .background(SwissTheme.surface, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(SwissTheme.border, lineWidth: 1)
            )
            .shadow(color: SwissTheme.cardShadow, radius: 4, y: 1)
        }
        .accessibilityLabel("Switch site: \(viewModel.site.name)")
    }

    /// The preset capsule plus the custom-range button. At accessibility text sizes the six presets no
    /// longer fit side by side, so the capsule scrolls.
    private var presetPicker: some View {
        HStack(spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.horizontal, showsIndicators: false) {
                    presetPickerRow
                }
            } else {
                presetPickerRow
            }

            customRangeButton
        }
    }

    private var customRangeButton: some View {
        let isSelected = viewModel.preset == nil
        return Button {
            sheets?.current = .dateRange(destination)
        } label: {
            Image(systemName: "calendar")
                .swissFont(size: 14, weight: .semibold)
                .foregroundStyle(isSelected ? SwissTheme.primaryActionForeground : SwissTheme.inkSecondary)
                .padding(9)
                .background(
                    isSelected ? SwissTheme.primaryActionBackground : SwissTheme.surface,
                    in: Circle()
                )
                .overlay(Circle().strokeBorder(SwissTheme.border, lineWidth: isSelected ? 0 : 1))
                .shadow(color: SwissTheme.cardShadow, radius: 4, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Custom Range"))
        .accessibilityValue(isSelected ? Text(viewModel.range.title()) : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var presetPickerRow: some View {
        HStack(spacing: 2) {
            ForEach(DatePreset.allCases, id: \.self) { preset in
                let isSelected = viewModel.preset == preset
                Button {
                    viewModel.preset = preset
                } label: {
                    Text(preset.shortLabel)
                        .swissFont(size: 12.5, weight: isSelected ? .semibold : .medium)
                        .fixedSize()
                        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 12 : 0)
                        .foregroundStyle(
                            isSelected ? SwissTheme.primaryActionForeground : SwissTheme.inkSecondary
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(SwissTheme.primaryActionBackground)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.accessibilityTitle)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(SwissTheme.surface, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(SwissTheme.border, lineWidth: 1)
        )
        .shadow(color: SwissTheme.cardShadow, radius: 4, y: 1)
    }

    /// Opens the server form when this profile's URL was refused by the transport policy or its token is awaited.
    private var editServerAction: (() -> Void)? {
        guard viewModel.isTransportBlocked || viewModel.isWaitingForToken,
              let profile = viewModel.appState.profiles.first(where: { $0.id == viewModel.profileID })
        else {
            return nil
        }
        return { sheets?.current = .editServer(profile) }
    }

    @ViewBuilder
    private var dashboardContent: some View {
        if viewModel.snapshot == nil, let errorMessage = viewModel.errorMessage {
            ContentUnavailableView {
                Label("Could Not Load Dashboard", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                if let editServerAction {
                    Button("Edit Server", action: editServerAction)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Retry") {
                        Task {
                            await viewModel.loadAll(forceRefresh: true)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.top, 24)
        } else if viewModel.snapshot == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("Loading dashboard…")
                    .font(.subheadline)
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 64)
        } else if viewModel.isSegmentEmpty, let segment = viewModel.selectedSegment {
            SegmentEmptyState(segment: segment) {
                viewModel.selectedSegment = nil
            }
        } else if let snapshot = viewModel.snapshot {
            if tablePose == nil {
                trendCard(for: snapshot)
            }

            if let hours = viewModel.visibleHours {
                HourlyVisitsCard(hours: hours, isToday: viewModel.preset == .today)
            }

            metricTable(for: snapshot)

            if let target = viewModel.target {
                TargetCard(target: target, progress: viewModel.targetProgress)
            }

            if let year = viewModel.yearInReviewCard, !viewModel.isAccessRefused {
                YearInReviewTeaser(year: year) {
                    yearInReview = viewModel.makeYearInReviewViewModel()
                } onHide: {
                    viewModel.hideYearInReviewCard()
                }
            }

            if let movers = viewModel.visibleMovers {
                WhatChangedCard(viewModel: movers, destination: destination)
            }

            if let briefing = viewModel.briefing {
                SummaryCard(
                    briefing: briefing, availability: viewModel.assistantAvailability, canAsk: !viewModel.isAccessRefused
                ) {
                    ask = viewModel.makeAskViewModel()
                }
            }

            topListCard(.pages, of: snapshot)

            if horizontalSizeClass == .regular {
                HStack(alignment: .top, spacing: 14) {
                    topListCard(.referrers, of: snapshot)
                    topListCard(.countries, of: snapshot)
                }
            } else {
                topListCard(.referrers, of: snapshot)
                topListCard(.countries, of: snapshot)
            }

            if let goals = viewModel.goals, let overall = goals.overall, !goals.goals.isEmpty,
               goals.siteID == viewModel.site.id, goals.range == viewModel.range
            {
                GoalsCard(
                    goalCount: goals.goals.count,
                    summary: overall,
                    currencyCode: viewModel.site.currency,
                    destination: destination
                )
            }

            if let ecommerce = viewModel.visibleEcommerce {
                EcommerceCard(
                    summary: ecommerce.summary,
                    currencyCode: viewModel.site.currency,
                    destination: destination
                )
            }

            if let aiAssistants = viewModel.visibleAIAssistants {
                AIAssistantsCard(viewModel: aiAssistants, destination: destination)
            }

            ReportsCatalogCard(destination: destination, extraGroups: viewModel.serverReportGroups)
        }
    }

    private func trendCard(for snapshot: SiteDashboardSnapshot) -> some View {
        let availableMetrics = ChartMetric.available(in: snapshot.sparkline)
        let metric = availableMetrics.contains(viewModel.chartMetric) ? viewModel.chartMetric : .visits
        return VisitsTrendChartCard(
            periodKicker: viewModel.range.kickerLabel(),
            heroValue: metric.value(of: snapshot.summary),
            delta: heroDelta(for: snapshot, metric: metric),
            points: snapshot.sparkline,
            windowTitle: viewModel.range.windowDescription,
            liveVisitors: viewModel.liveVisitors,
            comparisonCaption: viewModel.range.comparisonCaption,
            metric: Binding(get: { metric }, set: { viewModel.chartMetric = $0 }),
            availableMetrics: availableMetrics,
            annotations: snapshot.annotations ?? []
        )
    }

    /// Change against the comparison window, for count metrics only: a rate or a duration has no
    /// meaningful "+12 %" and bounce rate would read as good news when it rises.
    private func heroDelta(for snapshot: SiteDashboardSnapshot, metric: ChartMetric) -> TrendDelta? {
        guard let previous = snapshot.previousSummary else {
            return nil
        }
        switch metric {
        case .visits, .uniqueVisitors, .actions:
            guard let current = metric.value(of: snapshot.summary), let before = metric.value(of: previous) else {
                return nil
            }
            return MetricFormatter.trend(current: Int(current), previous: Int(before))
        case .bounceRate, .avgTime:
            return nil
        }
    }

    private func topListCard(_ list: TopList, of snapshot: SiteDashboardSnapshot) -> some View {
        RankedListCard(
            title: list.title,
            systemImage: list.systemImage,
            valueHeader: list.valueHeader,
            rows: list.rows(of: snapshot),
            showsCountryFlags: list == .countries,
            accentColor: list.accentColor,
            accentTint: list.accentTint,
            isUnavailable: snapshot.isIncomplete(list.section),
            total: list.total(of: snapshot),
            route: .topList(destination, list),
            onSelect: list == .pages ? { pageDetail = viewModel.makePageDetail(for: $0) } : nil
        )
    }

    private func metricTable(for snapshot: SiteDashboardSnapshot) -> some View {
        SwissMetricTableCard(items: DashboardMetricItems.items(for: snapshot))
    }

    private func switchToSite(_ site: MatomoSite) {
        viewModel.selectSite(site)
        if viewModel.appState.selectedDestination?.profileID == viewModel.profileID {
            viewModel.appState.switchSelectedSite(to: destination)
        } else if let paneLinks {
            // The site beside the overview before one was chosen.
            paneLinks.open(.site(destination), nil)
        }
    }
}

private struct DashboardLoadKey: Hashable {
    let profileID: UUID
    let siteID: Int
    let range: DashboardRange
    let segment: String?
    let foregroundRefreshNonce: UInt
}

private struct LivePollKey: Equatable {
    let profileID: UUID
    let siteID: Int
    let range: DashboardRange
    let segment: String?
    let isActive: Bool
}

/// The dashboard's six metric cells, shared by the screen and the share image.
enum DashboardMetricItems {
    static func items(for snapshot: SiteDashboardSnapshot) -> [KPIMetricItem] {
        let summary = snapshot.summary
        let pageviews = snapshot.effectivePageviews
        let previous = snapshot.previousSummary
        // Small deltas for additive counts only, when the comparison window reports them.
        let usesActionsFallback = snapshot.actionsSummary?.pageviews == nil && summary.pageviews == nil
        let previousPageviews = usesActionsFallback ? previous?.actions : previous?.pageviews
        let pageviewsDelta = previousPageviews.map { MetricFormatter.trend(current: pageviews.value, previous: $0) }
        let actionsDelta: TrendDelta? = {
            guard let current = summary.actions, let before = previous?.actions else {
                return nil
            }
            return MetricFormatter.trend(current: current, previous: before)
        }()

        let items: [KPIMetricItem] = [
            KPIMetricItem(
                title: String(localized: "Unique"),
                value: summary.uniqueVisitors.map { MetricFormatter.integer($0) } ?? MetricFormatter.notAvailable,
                systemImage: "person.2.fill",
                iconTint: SwissTheme.cobalt
            ),
            KPIMetricItem(
                title: pageviews.label,
                value: MetricFormatter.integer(pageviews.value),
                delta: pageviewsDelta,
                systemImage: "eye.fill",
                iconTint: SwissTheme.cyan
            ),
            KPIMetricItem(
                title: String(localized: "Bounce Rate"),
                value: summary.bounceRate?.numericValue.map { MetricFormatter.percent($0) } ?? MetricFormatter.notAvailable,
                systemImage: "arrow.uturn.left.circle.fill",
                iconTint: SwissTheme.warning
            ),
            KPIMetricItem(
                title: String(localized: "Avg. Time"),
                value: summary.avgTimeOnSiteSeconds.map { MetricFormatter.duration(seconds: $0) } ?? MetricFormatter.notAvailable,
                systemImage: "clock.fill",
                iconTint: SwissTheme.positive
            ),
            KPIMetricItem(
                title: String(localized: "Actions / Visit"),
                value: formattedActionsPerVisit(summary.actionsPerVisit),
                systemImage: "cursorarrow.click.2",
                iconTint: SwissTheme.indigo
            ),
            KPIMetricItem(
                title: String(localized: "Actions"),
                value: summary.actions.map { MetricFormatter.integer($0) } ?? MetricFormatter.notAvailable,
                delta: actionsDelta,
                systemImage: "bolt.fill",
                iconTint: SwissTheme.cobalt
            ),
        ]

        return items
    }

    private static func formattedActionsPerVisit(_ value: Double?) -> String {
        guard let value, value.isFinite else {
            return MetricFormatter.notAvailable
        }
        return value.formatted(.number.precision(.fractionLength(1)))
    }
}
