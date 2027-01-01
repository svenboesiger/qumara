import SwiftUI
import UjelangCore
import UjelangDesign

/// Sets, changes or removes a site's monthly visits target.
struct TargetSheet: View {
    let site: MatomoSite
    /// The target that is there; `nil` for a new one.
    let existing: SiteTarget?
    /// Both say whether it worked.
    let onSave: (SiteTarget) -> Bool
    let onRemove: () -> Bool
    private let authorizer: any NotificationAuthorizing

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var text: String
    @State private var notifies: Bool
    @State private var hasFailed = false
    /// The switch is on, but notifications were turned off for Qumara.
    @State private var isDenied = false

    init(
        site: MatomoSite, existing: SiteTarget?, authorizer: any NotificationAuthorizing = SystemNotificationAuthorizer(),
        onSave: @escaping (SiteTarget) -> Bool, onRemove: @escaping () -> Bool
    ) {
        self.site = site
        self.existing = existing
        self.authorizer = authorizer
        self.onSave = onSave
        self.onRemove = onRemove
        _text = State(initialValue: Self.text(for: existing))
        _notifies = State(initialValue: existing?.notifies ?? true)
    }

    /// What the field starts with: the number alone, as it is typed.
    static func text(for target: SiteTarget?) -> String {
        target.map { String($0.monthlyVisits) } ?? ""
    }

    /// The whole number typed, from 1 to 1,000,000,000; `nil` for anything else. Spaces, apostrophes and the
    /// language's own thousands separator may stand between the digits.
    static func visits(from text: String, locale: Locale = .current) -> Int? {
        var separators: Set<Character> = [" ", "\u{00A0}", "\u{202F}", "'", "\u{2019}"]
        if let grouping = locale.groupingSeparator, grouping.count == 1, let character = grouping.first {
            separators.insert(character)
        }
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines).filter { !separators.contains($0) }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let visits = Int(digits),
              SiteTarget.isValid(monthlyVisits: visits)
        else {
            return nil
        }
        return visits
    }

    private var visits: Int? {
        Self.visits(from: text, locale: locale)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(String(localized: "Visits per month"), text: $text)
                        .keyboardType(.numberPad)
                        .accessibilityLabel(Text("Visits per month"))
                    Toggle(String(localized: "Notify me when it is reached"), isOn: $notifies)
                } header: {
                    Text(verbatim: site.name)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Counts all visits of the calendar month, in the website's time zone.")
                        if isDenied {
                            Text(PlatformTexts.current.summaryDenied)
                                .foregroundStyle(SwissTheme.warning)
                        }
                        if hasFailed {
                            Text("The target could not be saved.")
                                .foregroundStyle(SwissTheme.negative)
                        }
                    }
                }

                if existing != nil {
                    Section {
                        Button(String(localized: "Remove Target"), role: .destructive) {
                            finish(onRemove())
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(SwissTheme.canvas.ignoresSafeArea())
            // Saving asks for permission the first time (`TargetNotifications`); this only says when it was refused.
            .task(id: notifies) {
                isDenied = notifies ? await authorizer.isDenied() : false
            }
            .navigationTitle(String(localized: "Monthly Target"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        if let visits {
                            finish(onSave(SiteTarget(siteID: site.id, monthlyVisits: visits, notifies: notifies)))
                        }
                    }
                    .disabled(visits == nil)
                }
            }
        }
    }

    private func finish(_ succeeded: Bool) {
        if succeeded {
            dismiss()
        } else {
            hasFailed = true
        }
    }
}
