import SwiftUI
import UjelangCore
import UjelangDesign

/// Settings → Alerts (M5.4, N1.3, N1.4): traffic alerts against each site's usual level, goal alerts and the
/// weekly summary, checked in the background and posted as local notifications. Off until the first rule is
/// added or the summary is turned on.
struct AlertsSettingsView: View {
    @State private var model: AlertsSettingsViewModel
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @Environment(\.platformTexts) private var texts

    init(model: AlertsSettingsViewModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        Form {
            if model.isAvailable {
                if model.notificationsDenied {
                    deniedSection
                }
                rulesSection
                addSection
                weeklySummarySection
            } else {
                Section {
                    if model.isPausedByDemoMode {
                        Label("Your alerts and the weekly summary are paused while Demo Mode is on. Turn Demo Mode off in Settings to get them again.", systemImage: "bell.slash")
                            .foregroundStyle(SwissTheme.inkSecondary)
                    } else {
                        Label("Alerts aren't available in Demo Mode. Connect a Matomo server to set them up.", systemImage: "bell.slash")
                            .foregroundStyle(SwissTheme.inkSecondary)
                    }
                }
            }
            aboutSection
        }
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.refreshPermissionState()
        }
        .task(id: GoalsRequest(kind: model.newKind, siteID: model.newSiteID)) {
            await model.loadGoals()
        }
    }

    private struct GoalsRequest: Equatable {
        let kind: AlertKindOption
        let siteID: Int?
    }

    private var deniedSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Notifications are off for Qumara", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(SwissTheme.warning)
                    .font(.subheadline.weight(.semibold))
                Text(texts.notificationsDenied)
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.inkSecondary)
                Button(texts.openSettings) {
                    if let url = texts.settingsURL {
                        openURL(url)
                    }
                }
            }
        }
    }

    private var rulesSection: some View {
        Section {
            if model.rules.isEmpty {
                Text("No alerts yet.")
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
            ForEach(model.rules) { rule in
                AlertRuleRow(
                    siteName: model.siteName(for: rule),
                    rule: rule,
                    onPercentChange: { model.updatePercent(of: rule, to: $0) }
                )
                // A mouse can't swipe. Only there: SwiftUI gives the whole row the menu, and a finger that holds the
                // stepper would open it.
                .contextMenu {
                    if texts.isMac {
                        Button("Delete", systemImage: "trash", role: .destructive) { model.delete(rule) }
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets {
                    model.delete(model.rules[index])
                }
            }
        } header: {
            Text("Your Alerts")
        } footer: {
            if let profile = model.profile {
                Text("For \(profile.name); the alerts of your other servers keep running. An alert for all sites looks at the 10 busiest, or for revenue at the 10 that earn the most. Each alert notifies you at most once a day, goal and new-referrer alerts whenever a check finds something new.")
            }
        }
    }

    private var addSection: some View {
        Section {
            Picker("Alert", selection: $model.newKind) {
                ForEach(AlertKindOption.allCases, id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            if model.offersMetric {
                Picker("Metric", selection: $model.newMetric) {
                    Text("Visits").tag(SiteMetric.visits)
                    Text("Revenue").tag(SiteMetric.revenue)
                }
            }
            Picker("Site", selection: $model.newSiteID) {
                if model.newKind.needsSite {
                    Text("Choose a site").tag(Int?.none)
                } else {
                    Text("All sites").tag(Int?.none)
                }
                ForEach(model.sites) { site in
                    Text(site.name).tag(Int?.some(site.id))
                }
            }
            if model.newKind == .goalConversions, model.newSiteID != nil {
                goalPicker
            }
            Button {
                Task {
                    await model.addNewRule()
                }
            } label: {
                Label("Add Alert", systemImage: "plus.circle.fill")
            }
            .disabled(!model.canAdd)
        } header: {
            Text("New Alert")
        } footer: {
            // Nothing at all without either: an empty stack would still take room.
            if let hint = model.newKind.hint {
                VStack(alignment: .leading, spacing: 8) {
                    Text(hint)
                    if model.rules.isEmpty {
                        Text(texts.firstAlert)
                    }
                }
            } else if model.rules.isEmpty {
                Text(texts.firstAlert)
            }
        }
    }

    @ViewBuilder
    private var goalPicker: some View {
        switch model.goalsState {
        case .loading:
            LabeledContent("Goal") {
                ProgressView()
                    .accessibilityLabel(Text("Loading…"))
            }
        case let .loaded(goals) where goals.isEmpty:
            Text("This site has no goals.")
                .foregroundStyle(SwissTheme.inkSecondary)
        case let .loaded(goals):
            Picker("Goal", selection: $model.newGoalID) {
                Text("Any goal").tag(Int?.none)
                ForEach(goals) { goal in
                    Text(AlertsSettingsViewModel.goalTitle(id: goal.id, name: goal.name)).tag(Int?.some(goal.id))
                }
            }
        case .unavailable:
            Text("Goals aren't available on this server.")
                .foregroundStyle(SwissTheme.inkSecondary)
        case .failed:
            Text("Couldn't load the goals.")
                .foregroundStyle(SwissTheme.inkSecondary)
            Button("Retry") {
                Task {
                    await model.retryGoals()
                }
            }
        }
    }

    private var weeklySummarySection: some View {
        Section {
            Toggle("Weekly notification", isOn: Binding(
                get: { model.digest.isEnabled },
                set: { isOn in Task { await model.setDigestEnabled(isOn) } }
            ))
            if model.digest.isEnabled {
                Picker("Day", selection: Binding(
                    get: { model.digest.weekday },
                    set: { model.setDigestTime(weekday: $0, hour: model.digest.hour) }
                )) {
                    ForEach(AlertsSettingsViewModel.weekdays(locale: locale), id: \.id) { day in
                        Text(day.name).tag(day.id)
                    }
                }
                Picker("Time", selection: Binding(
                    get: { model.digest.hour },
                    set: { model.setDigestTime(weekday: model.digest.weekday, hour: $0) }
                )) {
                    ForEach(0 ..< 24, id: \.self) { hour in
                        Text(AlertsSettingsViewModel.hourTitle(hour, locale: locale)).tag(hour)
                    }
                }
                if model.notificationsDenied {
                    Label(texts.summaryDenied, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(SwissTheme.warning)
                }
            }
            if model.digestSaveFailed {
                Text("Couldn't save the weekly summary.")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.warning)
            }
        } header: {
            Text("Weekly Summary")
        } footer: {
            Text(texts.weeklySummary)
        }
    }

    private var aboutSection: some View {
        Section {
            // Closed at first: accurate, long, and needed only by someone who wonders why an alert did or did not fire.
            DisclosureGroup("How Alerts Work") {
            Text("A spike alert fires when a site's visits today, or yesterday, are well above its usual level: the median of the last 14 complete days. A drop alert looks at the completed previous day. Sites need at least 7 days of history and about 50 visits a day.")
            Text("With the same minimum, a no-traffic alert fires when a site had no visits yesterday, or none today by noon, and a record alert when today beats each of the last 28 days. A goal alert covers today: checks run now and then, and each reports the conversions since the one before.")
            Text("A spike or drop alert can watch revenue instead: all goals and orders of a day together, as in the overview. The usual revenue must be at least 1 a day. For all sites, those that earn the most are checked.")
            }
            // Stays in view: it says why an alert can be late.
            Text(texts.checks)
        }
        .font(.footnote)
        .foregroundStyle(SwissTheme.inkSecondary)
    }
}

private struct AlertRuleRow: View {
    let siteName: String
    let rule: AlertRule
    let onPercentChange: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(siteName)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let percent = rule.kind.percent {
                Stepper(
                    value: Binding(get: { percent }, set: { onPercentChange($0) }),
                    in: rule.kind.isSpike ? 10 ... 500 : 10 ... 90,
                    step: 10
                ) {
                    detailText
                }
            } else {
                detailText
            }
        }
        .padding(.vertical, 2)
    }

    private var detailText: some View {
        Text(detail)
            .font(.subheadline)
            .foregroundStyle(SwissTheme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var detail: String {
        switch rule.kind {
        case let .spike(percent) where rule.measuredMetric == .revenue: String(localized: "Revenue spike: \(percent)% above usual")
        case let .drop(percent) where rule.measuredMetric == .revenue: String(localized: "Revenue drop: \(percent)% below usual")
        case let .spike(percent): String(localized: "Spike: \(percent)% above usual")
        case let .drop(percent): String(localized: "Drop: \(percent)% below usual")
        case .noTraffic: String(localized: "No traffic")
        case .record: String(localized: "Record day")
        case .goalConversions(goalID: nil): String(localized: "Conversions: any goal")
        case let .goalConversions(goalID?):
            String(localized: "Conversions: \(AlertsSettingsViewModel.goalTitle(id: goalID, name: rule.goalName))")
        case .newReferrer: AlertKindOption.newReferrer.title
        case .notFound: AlertKindOption.notFound.title
        case .slowPages: AlertKindOption.slowPages.title
        }
    }

    private var icon: String {
        switch rule.kind {
        case .spike: "arrow.up.right.circle.fill"
        case .drop: "arrow.down.right.circle.fill"
        case .noTraffic: "exclamationmark.circle.fill"
        case .record: "star.circle.fill"
        case .goalConversions: "flag.circle.fill"
        case .newReferrer: "link.circle.fill"
        case .notFound: "questionmark.circle.fill"
        case .slowPages: "hourglass.circle.fill"
        }
    }

    private var tint: Color {
        switch rule.kind {
        case .spike, .record, .goalConversions, .newReferrer: SwissTheme.mint
        case .drop, .noTraffic, .notFound, .slowPages: SwissTheme.warning
        }
    }
}
