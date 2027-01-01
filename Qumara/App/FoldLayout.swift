import SwiftUI

/// The fold of an open iPhone Duo.
struct Fold: Equatable, Sendable {
    /// In the window, with the margins the system wants free of controls.
    var frame: CGRect
    /// Half folded; `false` while the screen lies flat.
    var isActive: Bool

    /// The two halves are next to each other, not on top of each other.
    var isVertical: Bool { frame.height > frame.width }

    /// Across the middle of an open screen that hasn't reported its fold yet.
    static func assumed(in size: CGSize) -> Fold? {
        guard size.width > 0, size.height > 0 else { return nil }
        let gap: CGFloat = 40
        let frame = size.width > size.height
            ? CGRect(x: (size.width - gap) / 2, y: 0, width: gap, height: size.height)
            : CGRect(x: 0, y: (size.height - gap) / 2, width: size.width, height: gap)
        return Fold(frame: frame, isActive: false)
    }
}

/// How the fold divides the window. `first` is the width or height of the left or upper half, `gap` that of the fold.
enum FoldLayout: Equatable, Sendable {
    /// The whole window is one page.
    case single
    case sideBySide(first: CGFloat, gap: CGFloat)
    case stacked(first: CGFloat, gap: CGFloat)

    /// Narrower or lower than this, a half has no room for a screen.
    static let minimumPaneLength: CGFloat = 300

    /// - Parameter isAccessibilitySize: the largest text sizes need the whole width.
    init(size: CGSize, fold: Fold?, isAccessibilitySize: Bool = false) {
        guard let fold, !isAccessibilitySize else {
            self = .single
            return
        }
        let (first, gap, length) = fold.isVertical
            ? (fold.frame.minX, fold.frame.width, size.width)
            : (fold.frame.minY, fold.frame.height, size.height)
        guard min(first, length - first - gap) >= Self.minimumPaneLength else {
            self = .single
            return
        }
        if fold.isVertical {
            self = .sideBySide(first: first, gap: gap)
        } else {
            // Flat, the crease is no reason to break a page in two.
            self = fold.isActive ? .stacked(first: first, gap: gap) : .single
        }
    }

    var isStacked: Bool {
        if case .stacked = self { true } else { false }
    }
}

/// The window and its fold, as the system reports them.
struct FoldReading: Equatable, Sendable {
    /// Of the whole window.
    var size: CGSize = .zero
    var fold: Fold?
}

extension FoldReading {
    init(_ proxy: GeometryProxy) {
        let insets = proxy.safeAreaInsets
        size = CGSize(
            width: proxy.size.width + insets.leading + insets.trailing,
            height: proxy.size.height + insets.top + insets.bottom
        )
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *) {
            // Flat, the region is there but inactive.
            fold = proxy.reservedRegions(kind: .division, options: .includeInactive).first.map {
                Fold(frame: $0.frame.offsetBy(dx: insets.leading, dy: insets.top), isActive: $0.isActive)
            }
        }
        #endif
    }
}

extension EnvironmentValues {
    /// Window and fold for tests, which can't fold a device.
    @Entry var simulatedFold: FoldReading?
    /// Whether the window is on a screen that folds, in any pose.
    @Entry var hasFold = false
    /// Set for a dashboard that has both halves of an iPhone standing half folded on a table.
    @Entry var tablePose: TablePose?
    /// Whether a card takes all the height it is offered.
    @Entry var fillsHeight = false
}

struct TablePose: Equatable, Sendable {
    /// Where the upper half ends, in the window.
    let foldTop: CGFloat
    let gap: CGFloat
}
