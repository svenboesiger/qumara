import Charts
import SwiftUI
import UjelangCore
import UjelangDesign

/// "Visits by hour" for Today and Yesterday: one bar for each hour of the day in the website's time zone. Today's
/// hours that are still to come stay empty.
struct HourlyVisitsCard: View {
    let hours: [HourRow]
    let isToday: Bool

    private var busiest: HourRow? {
        hours.max { $0.visits < $1.visits }
    }

    /// "2 PM" or "14 Uhr", as the device writes an hour.
    static func hourLabel(_ hour: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour)) ?? .distantPast
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = .gmt
        return date.formatted(style)
    }

    /// The hour is a number on the axis, where a bar has no width of its own: it gets its edges.
    private func bar(_ row: HourRow) -> some ChartContent {
        let left: Double = Double(row.hour) - 0.35
        let right: Double = Double(row.hour) + 0.35
        let isBusiest: Bool = row.hour == busiest?.hour
        let color: Color = isBusiest ? SwissTheme.cobalt : SwissTheme.cobalt.opacity(0.45)
        return RectangleMark(
            xStart: .value("Hour", left),
            xEnd: .value("Hour", right),
            yStart: .value("Visits", 0),
            yEnd: .value("Visits", row.visits)
        )
        .cornerRadius(2)
        .foregroundStyle(color)
        .accessibilityLabel(Self.hourLabel(row.hour))
        .accessibilityValue(String(localized: "\(row.visits) visits"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                SwissIconBadge(
                    systemImage: "clock.fill",
                    tint: SwissTheme.cobalt,
                    background: SwissTheme.cobaltTint,
                    size: 26,
                    iconScale: 0.48
                )
                SwissKicker(String(localized: "Visits by Hour"))
                    .accessibilityAddTraits(.isHeader)
            }

            Chart(hours, id: \.hour) { row in
                bar(row)
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18]) { value in
                    AxisValueLabel {
                        if let hour = value.as(Double.self).map({ Int($0) }) ?? value.as(Int.self) {
                            Text(verbatim: Self.hourLabel(hour))
                                .swissFont(size: 10.5, weight: .medium)
                                .foregroundStyle(SwissTheme.inkMuted)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                        .foregroundStyle(SwissTheme.border)
                    AxisValueLabel()
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(SwissTheme.inkMuted)
                }
            }
            .frame(height: 110)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            if let busiest, busiest.visits > 0 {
                let visits = String(localized: "\(busiest.visits) visits")
                Text(
                    isToday
                        ? "Busiest hour so far: \(Self.hourLabel(busiest.hour)), \(visits)"
                        : "Busiest hour: \(Self.hourLabel(busiest.hour)), \(visits)"
                )
                .font(.footnote)
                .foregroundStyle(SwissTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .swissCard(cornerRadius: 16)
    }
}
