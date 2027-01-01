import SwiftUI
import UIKit
import UjelangCore
import UjelangDesign

/// The wall display: one site at a time, full screen and always dark, for a screen that hangs on a wall. It asks the
/// server only while it shows and the app is in front (`WallPresence`), and keeps the screen on for that long while
/// there are sites to show (see `WallDisplayViewModel.run`). A tap shows a close button for five seconds; Escape closes it.
struct WallDisplayView: View {
    let model: WallDisplayViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// What UIKit says of the app, and what the screen knows of itself: a presented screen does not always hear of the
    /// scene's phase.
    @State private var presence = WallPresence()

    /// See `WallPresence.runs`: active on iPhone and iPad, not in the background on a Mac.
    private var runs: Bool {
        var presence = presence
        presence.isSceneInBackground = scenePhase == .background
        return presence.runs(onMac: PlatformTexts.current.isMac)
    }

    var body: some View {
        // The wall's own clock says what shows; the timeline only makes the screen look at it once a second.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            WallBoard(model: model, now: model.now()) { close() }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .accessibilityAction(.escape) { close() }
        .task(id: runs) {
            guard runs else { return }
            await model.run()
        }
        // The task that ends lets the screen sleep again, but only when it next runs: this does it at once.
        .onChange(of: runs) { _, runs in
            if !runs { model.releaseIdleTimer() }
        }
        .onAppear { presence.isOnScreen = true }
        .onDisappear { leave { $0.isOnScreen = false } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            presence.isAppActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            presence.isAppActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            leave { $0.isAppInBackground = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            presence.isAppInBackground = false
        }
        // Nothing listens for a scene that disconnects: it need not be the wall's (an external display, AirPlay). The
        // wall's own scene goes to the background before it disconnects, and its screen disappears with it.
    }

    /// The wall is left for certain: the screen may sleep before the view has drawn again.
    private func leave(_ change: (inout WallPresence) -> Void) {
        change(&presence)
        model.releaseIdleTimer()
    }

    private func close() {
        model.releaseIdleTimer()
        dismiss()
    }
}

/// The wall at one moment.
struct WallBoard: View {
    let model: WallDisplayViewModel
    let now: Date
    let close: () -> Void

    private var isCloseButtonVisible: Bool {
        model.status != .showing || model.isCloseButtonVisible(at: now)
    }

    var body: some View {
        GeometryReader { proxy in
            let unit = max(min(proxy.size.width, proxy.size.height) / 40, 8)
            let shift = WallRotation.shift(now: now)
            content(size: proxy.size, unit: unit)
                // Room for the content to move in.
                .padding(CGFloat(WallRotation.maximumShift) + unit)
                .offset(x: CGFloat(shift.dx), y: CGFloat(shift.dy))
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .onTapGesture { model.tapped() }
                .overlay(alignment: .topTrailing) { closeButton(unit: unit) }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func content(size: CGSize, unit: CGFloat) -> some View {
        if let page = model.page(at: now) {
            WallSitePage(page: page, isWide: size.width >= size.height * 1.2, unit: unit)
        } else {
            switch model.status {
            case let .stopped(message):
                notice(message, String(localized: "The wall display has stopped."), unit: unit)
            case let .failed(message):
                notice(message, String(localized: "Qumara tries again."), unit: unit)
            case .loading, .showing:
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }
        }
    }

    private func notice(_ message: String, _ hint: String, unit: CGFloat) -> some View {
        VStack(spacing: unit) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: unit * 3))
                .foregroundStyle(SwissTheme.warning)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.system(size: max(unit * 1.6, 17), weight: .semibold))
            Text(verbatim: hint)
                .font(.system(size: max(unit * 1.3, 15)))
                .foregroundStyle(.white.opacity(0.7))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 640)
    }

    private func closeButton(unit: CGFloat) -> some View {
        ZStack {
            // Always there for the keyboard: Escape closes the wall whether or not the button shows.
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if isCloseButtonVisible {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.18), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .padding(unit)
    }
}

/// One site, as large as the screen allows. The sizes follow the screen, not the text size setting: the wall is read
/// from across a room.
private struct WallSitePage: View {
    let page: WallDisplayViewModel.Page
    let isWide: Bool
    let unit: CGFloat

    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    private var dim: Color { .white.opacity(0.62) }

    var body: some View {
        VStack(alignment: .leading, spacing: unit) {
            if isWide {
                HStack(alignment: .top, spacing: unit * 3) {
                    VStack(alignment: .leading, spacing: unit * 0.4) {
                        name
                        Spacer(minLength: 0)
                        headline
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: unit * 1.2) {
                        details
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: unit * 1.4) {
                    name
                    headline
                    details
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if page.count > 1 {
                position
            }
        }
    }

    private var name: some View {
        Text(verbatim: page.site.label)
            .font(.system(size: unit * 2.4, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - The large number

    private var headline: some View {
        VStack(alignment: .leading, spacing: unit * 0.3) {
            Text(verbatim: MetricFormatter.integer(page.number, locale: locale))
                .font(.system(size: unit * (isWide ? 15 : 11), weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.2)
            HStack(spacing: unit * 0.6) {
                if let asOf = page.asOf {
                    Text(verbatim: String(localized: "as of \(time(asOf))"))
                        .font(.system(size: unit * 1.3, weight: .semibold))
                        .foregroundStyle(SwissTheme.warning)
                } else if page.headline == .live {
                    Circle()
                        .fill(SwissTheme.positive)
                        .frame(width: unit * 0.9, height: unit * 0.9)
                        .accessibilityHidden(true)
                }
                Text(page.headline == .live ? "Visitors in the Last 30 Minutes" : "Visits Today")
                    .font(.system(size: unit * 1.5, weight: .medium))
                    .foregroundStyle(dim)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
            if page.headline == .visits, let change {
                changeText(change)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "14:32", in the language and the time zone of the screen.
    private func time(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = locale
        style.timeZone = timeZone
        return date.formatted(style)
    }

    // MARK: - Today

    /// Against the whole of yesterday, as the Overview compares today; `nil` when the server gave no number for it.
    private var change: TrendDelta? {
        page.site.reportsPreviousVisits
            ? MetricFormatter.trend(current: page.site.visits, previous: page.site.comparableVisits, locale: locale)
            : nil
    }

    private func changeText(_ change: TrendDelta) -> some View {
        let color: Color = switch change.direction {
        case .up: SwissTheme.positive
        case .down: SwissTheme.negative
        case .flat, .new: dim
        }
        return Text(verbatim: String(localized: "\(change.formatted) vs. yesterday"))
            .font(.system(size: unit * 1.4, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(String(localized: "\(change.accessibilityText) vs. yesterday"))
    }

    @ViewBuilder
    private var details: some View {
        if page.headline == .live {
            VStack(alignment: .leading, spacing: unit * 0.2) {
                kicker("Visits Today")
                HStack(alignment: .firstTextBaseline, spacing: unit) {
                    Text(verbatim: MetricFormatter.integer(page.site.visits, locale: locale))
                        .font(.system(size: unit * 3, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    if let change {
                        changeText(change)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
        if let hours = page.hours {
            VStack(alignment: .leading, spacing: unit * 0.5) {
                kicker("Today by Hour")
                WallHourBars(hours: hours, unit: unit)
                    .frame(minHeight: unit * 4, maxHeight: isWide ? .infinity : unit * 16)
            }
        }
        if !page.pages.isEmpty {
            VStack(alignment: .leading, spacing: unit * 0.5) {
                kicker("Most Viewed Pages Today")
                ForEach(page.pages) { row in
                    HStack(alignment: .firstTextBaseline, spacing: unit) {
                        Text(verbatim: row.label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: unit)
                        Text(verbatim: MetricFormatter.integer(row.value, locale: locale))
                            .monospacedDigit()
                            .foregroundStyle(dim)
                    }
                    .font(.system(size: unit * 1.6))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func kicker(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: unit * 1.15, weight: .semibold))
            .textCase(.uppercase)
            .kerning(unit * 0.08)
            .foregroundStyle(dim)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityAddTraits(.isHeader)
    }

    /// Which of the sites this is.
    private var position: some View {
        HStack(spacing: unit * 0.5) {
            ForEach(0..<page.count, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(index == page.index ? 0.9 : 0.25))
                    .frame(width: index == page.index ? unit * 1.6 : unit * 0.6, height: unit * 0.6)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Site \(page.index + 1) of \(page.count)"))
    }
}

/// Today's visits as one bar for each hour of the day; the hours that are still to come have none.
private struct WallHourBars: View {
    let hours: [HourRow]
    let unit: CGFloat

    private var visits: [Int: Int] {
        Dictionary(hours.map { ($0.hour, max(0, $0.visits)) }, uniquingKeysWith: +)
    }

    var body: some View {
        let visits = visits
        let peak = max(visits.values.max() ?? 0, 1)
        VStack(spacing: unit * 0.3) {
            GeometryReader { proxy in
                HStack(alignment: .bottom, spacing: unit * 0.25) {
                    ForEach(0..<HourlyHeatmap.hourCount, id: \.self) { hour in
                        let value = visits[hour]
                        RoundedRectangle(cornerRadius: unit * 0.2)
                            .fill(value == nil ? Color.white.opacity(0.14) : SwissTheme.cobalt)
                            .frame(height: value.map { max(2, proxy.size.height * CGFloat($0) / CGFloat(peak)) } ?? 2)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
            HStack(spacing: unit * 0.25) {
                ForEach(0..<HourlyHeatmap.hourCount, id: \.self) { hour in
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: unit * 1.2)
                        .overlay(alignment: .leading) {
                            if hour % 6 == 0 {
                                Text(verbatim: "\(hour)")
                                    .font(.system(size: unit))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .fixedSize()
                            }
                        }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
