import SwiftUI
import UjelangCore
import UjelangDesign

/// What one half of an open iPhone Duo shows.
enum Pane: Hashable, Identifiable {
    case overview
    case route(AppRoute)
    /// The selected visit of a visitor log. Which one is known only to the log's model.
    case visit(AppRoute)
    /// No site to show, or not yet.
    case empty

    /// Another site of the same server keeps its dashboard, see `ScreenModels`.
    var id: AnyHashable {
        if case let .route(.site(destination)) = self { destination.profileID } else { self }
    }

    var route: AppRoute? {
        if case let .route(route) = self { route } else { nil }
    }

    /// The last two levels of the path. On a table, the dashboard alone has both halves.
    /// - Parameter implied: the site beside the overview while the path is empty.
    static func shown(for path: [AppRoute], implied: SiteDestination?, isStacked: Bool) -> [Pane] {
        guard let last = path.last else {
            return [.overview, implied.map { .route(.site($0)) } ?? .empty]
        }
        return switch last {
        case .site: isStacked ? [.route(last)] : [.overview, .route(last)]
        case .visitorLog: [.route(last), .visit(last)]
        default: [.route(.site(last.destination)), .route(last)]
        }
    }

    /// The path after a tap in either half: a report always stands on its site.
    static func path(opening route: AppRoute) -> [AppRoute] {
        if case .site = route { [route] } else { [.site(route.destination), route] }
    }
}

/// Opens screens from the halves, where a link of one half would push its screen onto that half alone.
struct PaneLinks {
    struct Opened: Equatable {
        let route: AppRoute
        let row: String?
    }

    /// The screen in the second half.
    let shown: AppRoute?
    let opened: Opened?
    let open: (AppRoute, _ row: String?) -> Void

    /// Whether the second half shows what this row opens. Of several rows with the same report, the tapped one.
    func isOpen(_ route: AppRoute, row: String?) -> Bool {
        guard let shown else { return false }
        if case let (.site(one), .site(other)) = (shown, route) {
            // The overview knows less about a site than the site list.
            return one.profileID == other.profileID && one.site.id == other.site.id
        }
        return shown == route && row == (opened?.route == route ? opened?.row : nil)
    }
}

extension EnvironmentValues {
    /// Set in the halves only.
    @Entry var paneLinks: PaneLinks?
}

/// Two neighbouring screens on both sides of the fold, each with its own bar. The screens are told apart by what
/// they show, so a dashboard that moves to the other half stays the same view: it keeps its scroll position and
/// doesn't load again.
struct TwoPaneView<Overview: View>: View {
    let panes: [Pane]
    let foldLayout: FoldLayout
    /// See `RouteView.opening`.
    let reopenings: UInt
    let links: PaneLinks
    let models: ScreenModels
    let onBack: () -> Void
    @ViewBuilder let overview: () -> Overview

    private var arrangement: (layout: AnyLayout, width: CGFloat?, height: CGFloat?, tablePose: TablePose?) {
        switch foldLayout {
        case .single:
            (AnyLayout(HStackLayout(spacing: 0)), nil, nil, nil)
        case let .sideBySide(first, gap):
            (AnyLayout(HStackLayout(spacing: gap)), first, nil, nil)
        case let .stacked(first, gap):
            panes.count > 1
                ? (AnyLayout(VStackLayout(spacing: gap)), nil, first, nil)
                : (AnyLayout(VStackLayout(spacing: gap)), nil, nil, TablePose(foldTop: first, gap: gap))
        }
    }

    var body: some View {
        let _ = models.arrange(panes, isStacked: foldLayout.isStacked)
        let arrangement = arrangement
        arrangement.layout {
            ForEach(Array(panes.enumerated()), id: \.element.id) { index, pane in
                NavigationStack {
                    screen(pane)
                        .toolbar {
                            if index == 0, pane != .overview {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Back", systemImage: "chevron.backward", action: onBack)
                                }
                            }
                        }
                        // Inside: a stack sets the size class anew.
                        .environment(\.horizontalSizeClass, .compact)
                        .environment(\.layoutGeneration, ScreenLoad.inPane)
                        .environment(\.paneLinks, links)
                        .environment(\.tablePose, arrangement.tablePose)
                }
                .frame(width: index == 0 ? arrangement.width : nil, height: index == 0 ? arrangement.height : nil)
                .accessibilityElement(children: .contain)
                .accessibilitySortPriority(Double(-index))
            }
        }
        .background(SwissTheme.canvas)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func screen(_ pane: Pane) -> some View {
        switch pane {
        case .overview:
            overview()
        case let .route(route):
            RouteView(route: route, models: models, opening: reopenings)
        case let .visit(route):
            if let log = models.visitorLog(for: route) {
                VisitDetailView(viewModel: log)
            } else {
                SwissTheme.canvas.ignoresSafeArea()
            }
        case .empty:
            SwissTheme.canvas.ignoresSafeArea()
        }
    }
}

/// A link to a screen: pushes it, or shows it in the other half and marks what was tapped.
struct RouteLink<Label: View>: View {
    let route: AppRoute
    /// Tells rows apart that open the same report.
    var row: String?
    var mark = OpenRowMark.Shape.row
    @ViewBuilder let label: () -> Label

    @Environment(\.paneLinks) private var paneLinks

    var body: some View {
        if let paneLinks {
            let isOpen = paneLinks.isOpen(route, row: row)
            Button {
                paneLinks.open(route, row)
            } label: {
                label()
            }
            .openRowMark(isOpen, mark)
            .accessibilityAddTraits(isOpen ? .isSelected : [])
        } else {
            NavigationLink(value: route, label: label)
        }
    }
}

/// Marks the row whose screen the other half shows.
struct OpenRowMark: ViewModifier {
    enum Shape {
        /// A row across a card.
        case row
        /// A few words, such as "See All".
        case text
        /// A card of its own.
        case card
    }

    let isOpen: Bool
    let shape: Shape

    func body(content: Content) -> some View {
        switch shape {
        case .card:
            content.overlay {
                if isOpen { outline(cornerRadius: 16) }
            }
        case .row, .text:
            content.background {
                if isOpen {
                    outline(cornerRadius: 10)
                        .background(SwissTheme.cobaltTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.horizontal, -8)
                        .padding(.vertical, shape == .text ? -5 : 0)
                }
            }
        }
    }

    private func outline(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(SwissTheme.cobalt, lineWidth: 1.5)
    }
}

extension View {
    func openRowMark(_ isOpen: Bool, _ shape: OpenRowMark.Shape = .row) -> some View {
        modifier(OpenRowMark(isOpen: isOpen, shape: shape))
    }
}
