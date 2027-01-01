import CoreImage.CIFilterBuiltins
import Observation
import SwiftUI
import UIKit
import UjelangCore
import UjelangDesign

/// What the tracking-link sheet edits: a page, the campaign's fields and the parameter names, and the links last
/// copied or shared. Everything happens on the device; the server is asked for nothing and told nothing.
@MainActor
@Observable
final class CampaignLinkBuilderModel: Identifiable {
    var page: String
    var name = ""
    var source = ""
    var medium = ""
    var keyword = ""
    var content = ""
    var style: CampaignLink.Style
    /// Newest first.
    private(set) var recent: [CampaignLink]
    /// `true` for a moment after "Copy Link".
    private(set) var didCopy = false
    /// The link the share sheet is asked for; the view presents the sheet and clears this when it closes.
    var shareRequest: URL?

    /// `nil` in Demo Mode: its list lives in this model only.
    @ObservationIgnored
    private let store: CampaignLinkStore?
    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date
    @ObservationIgnored
    private let writeToPasteboard: (URL) -> Void
    @ObservationIgnored
    private var copyNotice: Task<Void, Never>?

    /// - Parameters:
    ///   - store: the user's list. `nil` keeps what is made in memory until the sheet closes, and neither reads nor
    ///     writes a file: for Demo Mode.
    ///   - samples: what "Recent" starts with when there is no store.
    ///   - page: where the page field starts, usually the site's address.
    init(
        store: CampaignLinkStore?,
        samples: [CampaignLink] = [],
        page: String,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        writeToPasteboard: @escaping (URL) -> Void = { UIPasteboard.general.string = $0.absoluteString }
    ) {
        self.store = store
        self.page = page
        self.nowProvider = nowProvider
        self.writeToPasteboard = writeToPasteboard
        let recent = store?.load() ?? samples
        self.recent = recent
        // The names used last time.
        style = recent.first?.style ?? .matomo
    }

    /// The fields as they are now.
    var link: CampaignLink {
        CampaignLink(
            page: page, name: name, source: source, medium: medium, keyword: keyword, content: content, style: style,
            createdAt: nowProvider()
        )
    }

    /// The finished link; `nil` while the page or the campaign's name is missing.
    var url: URL? { link.url }

    /// `true` when the page alone keeps the link from being made.
    var isPageInvalid: Bool {
        var named = link
        named.name = "x"
        return named.url == nil
    }

    func copy() {
        guard let url else { return }
        writeToPasteboard(url)
        save()
        didCopy = true
        copyNotice?.cancel()
        copyNotice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
                self?.didCopy = false
            }
        }
    }

    /// Keeps the finished link and asks for the share sheet: the one thing "Share Link" does, however it is pressed.
    func share() {
        guard let url else { return }
        save()
        shareRequest = url
    }

    /// Puts the finished link first in "Recent".
    func save() {
        guard url != nil else { return }
        guard let store else {
            recent = CampaignLinkStore.adding(link, to: recent)
            return
        }
        // The list is a convenience: when it can't be written, the link itself still went where it should.
        try? store.add(link)
        recent = store.load()
    }

    /// Fills the fields from a link of "Recent".
    func reuse(_ link: CampaignLink) {
        page = link.page
        name = link.name
        source = link.source
        medium = link.medium
        keyword = link.keyword
        content = link.content
        style = link.style
    }

    func remove(_ link: CampaignLink) {
        guard let store else {
            recent.removeAll { $0.id == link.id }
            return
        }
        try? store.remove(id: link.id)
        recent = store.load()
    }
}

/// Presents the system's share sheet for `url` from the view it sits behind, which is also where the sheet points on
/// an iPad and a Mac, and clears `url` when the sheet closes.
struct ShareSheetPresenter: UIViewRepresentable {
    @Binding var url: URL?

    final class Coordinator {
        /// What the sheet on screen shares.
        var presented: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard let url, context.coordinator.presented != url else { return }
        let coordinator = context.coordinator
        let request = $url
        coordinator.presented = url
        // Not while the view updates.
        Task { @MainActor in
            var responder = view.next
            while let current = responder, !(current is UIViewController) {
                responder = current.next
            }
            guard var presenter = responder as? UIViewController else {
                coordinator.presented = nil
                request.wrappedValue = nil
                return
            }
            while let front = presenter.presentedViewController, !front.isBeingDismissed {
                presenter = front
            }
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = view.bounds
            sheet.completionWithItemsHandler = { _, _, _, _ in
                MainActor.assumeIsolated {
                    coordinator.presented = nil
                    request.wrappedValue = nil
                }
            }
            presenter.present(sheet, animated: true)
        }
    }
}

/// Draws a QR code on the device.
enum CampaignQRCode {
    private static let context = CIContext()

    /// One module is `scale` pixels wide; `nil` when the text is too long for a QR code.
    static func image(for text: String, scale: CGFloat = 8) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else {
            return nil
        }
        return context.createCGImage(output, from: output.extent)
    }
}

/// Sheet with the tracking-link builder, opened from the toolbar of a campaigns list.
struct CampaignLinkBuilderSheet: View {
    @State var model: CampaignLinkBuilderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CampaignLinkBuilderView(model: model)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// A page, the campaign's fields, the finished link with its QR code, and the links made before.
struct CampaignLinkBuilderView: View {
    @Bindable var model: CampaignLinkBuilderModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Form {
            Section {
                field("Page URL", text: $model.page, prompt: "https://")
                    .keyboardType(.URL)
                    .textContentType(.URL)
            } footer: {
                Text("The page the link opens. Its own parameters stay, except campaign parameters, which are replaced.")
            }

            Section {
                field("Campaign Name", text: $model.name, prompt: String(localized: "Required"))
                field("Campaign Source", text: $model.source, prompt: String(localized: "Optional"))
                field("Campaign Medium", text: $model.medium, prompt: String(localized: "Optional"))
                field("Campaign Keyword", text: $model.keyword, prompt: String(localized: "Optional"))
                field("Campaign Content", text: $model.content, prompt: String(localized: "Optional"))
            } header: {
                Text("Campaign")
            }

            Section {
                Picker("Parameter Names", selection: $model.style) {
                    Text(verbatim: "Matomo (mtm)").tag(CampaignLink.Style.matomo)
                    Text(verbatim: "Google (utm)").tag(CampaignLink.Style.google)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Parameter Names")
            } footer: {
                Text("Matomo reads both. Choose Google's names when other tools measure the link, too.")
            }

            linkSection

            if !model.recent.isEmpty {
                recentSection
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(SwissTheme.canvas.ignoresSafeArea())
        .navigationTitle("Tracking Link")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(SwissTheme.inkSecondary)
                .accessibilityHidden(true)
            TextField(title, text: text, prompt: Text(verbatim: prompt))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    @ViewBuilder
    private var linkSection: some View {
        Section {
            if let url = model.url {
                // Not selectable: a selection would copy the break points with the link. "Copy Link" is below.
                Text(verbatim: Self.breakable(url.absoluteString))
                    .font(.footnote.monospaced())
                    .foregroundStyle(SwissTheme.inkPrimary)
                    .accessibilityLabel(Text(verbatim: url.absoluteString))
                // Two buttons of their own in one row: each takes only its own taps.
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        // The icons leave too little room for the words at these sizes.
                        VStack(alignment: .leading, spacing: 10) { actions(for: url, isWide: true) }
                            .labelStyle(.titleOnly)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { actions(for: url) }
                            VStack(alignment: .leading, spacing: 10) { actions(for: url) }
                        }
                    }
                }
                .buttonStyle(.bordered)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                if let code = CampaignQRCode.image(for: url.absoluteString) {
                    Image(decorative: code, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 184, height: 184)
                        // Also in dark mode: a scanner needs dark on light, with a quiet margin.
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .accessibilityElement()
                        .accessibilityLabel(Text("QR code of the link"))
                }
            } else {
                Text(
                    model.isPageInvalid
                        ? "Enter the page's full address, starting with https://."
                        : "Enter a campaign name."
                )
                .foregroundStyle(SwissTheme.inkSecondary)
            }
        } header: {
            Text("Link")
        } footer: {
            Text("Made on this device: nothing is sent to your Matomo server. Visits that come through the link appear under Campaigns.")
        }
    }

    @ViewBuilder
    private func actions(for url: URL, isWide: Bool = false) -> some View {
        Button {
            model.copy()
        } label: {
            Label(model.didCopy ? "Copied" : "Copy Link", systemImage: model.didCopy ? "checkmark" : "doc.on.doc")
                .frame(maxWidth: isWide ? .infinity : nil)
        }
        // A button of its own, not a share link, which would not say that it was pressed.
        Button {
            model.share()
        } label: {
            Label("Share Link", systemImage: "square.and.arrow.up")
                .frame(maxWidth: isWide ? .infinity : nil)
        }
        .background(ShareSheetPresenter(url: $model.shareRequest))
    }

    /// The text with a zero-width space after every character: a line may end anywhere, and the layout adds no
    /// hyphen, which would read as part of the link. For display only.
    static func breakable(_ text: String) -> String {
        text.map(String.init).joined(separator: "\u{200B}")
    }

    private var recentSection: some View {
        Section {
            ForEach(model.recent) { link in
                Button {
                    model.reuse(link)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: link.name.trimmingCharacters(in: .whitespacesAndNewlines))
                            .foregroundStyle(SwissTheme.inkPrimary)
                        Text(verbatim: link.url?.absoluteString ?? link.page)
                            .font(.caption)
                            .foregroundStyle(SwissTheme.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Fills the fields with this link."))
                .swipeActions(edge: .trailing) {
                    Button("Delete", role: .destructive) { model.remove(link) }
                }
                // A mouse can't swipe.
                .contextMenu {
                    Button("Delete", systemImage: "trash", role: .destructive) { model.remove(link) }
                }
            }
        } header: {
            Text("Recent")
        }
    }
}
