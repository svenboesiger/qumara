import CoreGraphics

/// Visits of a period next to those of the period before, as one bar: the level both periods share, then what
/// was gained or lost since.
public struct VisitsComparison: Sendable, Equatable {
    /// Between the shared level and the change.
    public static let segmentGap: CGFloat = 1.5
    /// A segment that isn't zero is at least this wide, so that an outline still shows as one.
    public static let minimumSegment: CGFloat = 3

    public let current: Int
    /// `nil` when the server didn't say.
    public let previous: Int?

    public init(current: Int, previous: Int?) {
        self.current = max(0, current)
        self.previous = previous.map { max(0, $0) }
    }

    public init(_ site: SiteOverviewItem) {
        self.init(current: site.visits, previous: site.reportsVisits && site.reportsPreviousVisits ? site.comparableVisits : nil)
    }

    /// All sites together. One site without a previous value would make the sum before too small, and the change
    /// too large, so there is none then.
    public init(total sites: [SiteOverviewItem]) {
        let comparisons = sites.map { VisitsComparison($0) }
        let previous = comparisons.compactMap(\.previous)
        self.init(
            current: comparisons.reduce(0) { $0 + $1.current },
            previous: previous.count == comparisons.count ? previous.reduce(0, +) : nil
        )
    }

    public var change: Int? { previous.map { current - $0 } }
    /// What both periods have.
    public var base: Int { min(current, previous ?? current) }
    public var gain: Int { max(0, change ?? 0) }
    public var loss: Int { max(0, -(change ?? 0)) }
    /// The number the whole bar stands for.
    public var extent: Int { max(current, previous ?? 0) }

    public struct BarWidths: Sendable, Equatable {
        public let base: CGFloat
        /// Of the gain or the loss; a bar never has both.
        public let change: CGFloat

        public init(base: CGFloat, change: CGFloat) {
            self.base = base
            self.change = change
        }
    }

    /// The segments' widths in a bar where `scale` visits are `width` wide, the gap between two segments included.
    public func barWidths(in width: CGFloat, scale: Int) -> BarWidths {
        guard width > 0, scale > 0, extent > 0 else { return BarWidths(base: 0, change: 0) }
        let full = min(width, width * CGFloat(extent) / CGFloat(scale))
        let changed = gain + loss
        if changed == 0 { return BarWidths(base: max(full, Self.minimumSegment), change: 0) }
        if base == 0 { return BarWidths(base: 0, change: max(full, Self.minimumSegment)) }

        let available = max(full - Self.segmentGap, 2 * Self.minimumSegment)
        let share = available * CGFloat(base) / CGFloat(extent)
        let baseWidth = min(max(share, Self.minimumSegment), available - Self.minimumSegment)
        return BarWidths(base: baseWidth, change: available - baseWidth)
    }
}
