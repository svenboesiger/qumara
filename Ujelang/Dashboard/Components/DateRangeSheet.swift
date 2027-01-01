import SwiftUI
import UjelangCore
import UjelangDesign

/// Picks a custom dashboard range: whole days, ending today at the latest, at most 366 days long.
struct DateRangeSheet: View {
    let today: DayStamp
    let onApply: (DashboardRange) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date

    private let calendar = Calendar.current

    /// Starts from the custom range on screen, or from the 7 days ending today.
    init(range: DashboardRange, today: DayStamp, onApply: @escaping (DashboardRange) -> Void) {
        self.today = today
        self.onApply = onApply
        let initial: (DayStamp, DayStamp)
        if case let .custom(start, end) = range {
            initial = (start, end)
        } else {
            initial = (today.adding(days: -6), today)
        }
        _start = State(initialValue: initial.0.date(in: .current))
        _end = State(initialValue: initial.1.date(in: .current))
    }

    private var startStamp: DayStamp { DayStamp(date: start, calendar: calendar) }
    private var endStamp: DayStamp { DayStamp(date: end, calendar: calendar) }

    private var selectedRange: DashboardRange? {
        DashboardRange.custom(from: startStamp, to: endStamp, today: today)
    }

    private var todayDate: Date { today.date(in: calendar) }

    /// The end may not precede the start, lie in the future, or make the range longer than 366 days.
    private var endBounds: ClosedRange<Date> {
        let latest = startStamp.adding(days: DashboardRange.maxCustomDays - 1)
        let upper = min(latest, today).date(in: calendar)
        return start...max(start, upper)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        String(localized: "Start Date"),
                        selection: $start,
                        in: ...todayDate,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.graphical)
                } header: {
                    Text("From")
                }

                Section {
                    DatePicker(
                        String(localized: "End Date"),
                        selection: $end,
                        in: endBounds,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.graphical)
                } header: {
                    Text("To")
                } footer: {
                    Text("Up to 366 days, ending today at the latest. Deltas compare with the same number of days just before.")
                }

                if let selectedRange {
                    Section {
                        LabeledContent(String(localized: "Range")) {
                            Text(selectedRange.title())
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent(String(localized: "Length")) {
                            Text(selectedRange.windowDescription)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(SwissTheme.canvas.ignoresSafeArea())
            .navigationTitle(String(localized: "Custom Range"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Apply")) {
                        if let selectedRange {
                            onApply(selectedRange)
                        }
                        dismiss()
                    }
                    .disabled(selectedRange == nil)
                }
            }
            .onChange(of: start) { _, _ in
                end = min(max(end, endBounds.lowerBound), endBounds.upperBound)
            }
        }
    }
}
