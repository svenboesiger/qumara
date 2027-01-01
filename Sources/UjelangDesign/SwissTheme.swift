import Charts
import SwiftUI
import UjelangCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Design tokens for Ujelang's Swiss Precision Studio (Editorial Light & adaptive Dark) visual system.
public enum SwissTheme: Sendable {
    // MARK: - Surfaces & Hairlines

    public static let canvas = adaptiveColor(light: SwissPalette.canvas.light, dark: SwissPalette.canvas.dark)
    public static let surface = adaptiveColor(light: SwissPalette.surface.light, dark: SwissPalette.surface.dark)
    public static let surfaceSubtle = adaptiveColor(light: 0xF1F5F9, dark: 0x1C2434)
    public static let border = adaptiveColor(light: 0xE5E7EB, dark: 0x243044)
    public static let divider = adaptiveColor(light: 0xEDF0F4, dark: 0x1E293B)

    // MARK: - Typography Inks

    public static let inkPrimary = adaptiveColor(light: 0x0F172A, dark: 0xF8FAFC)
    public static let inkSecondary = adaptiveColor(light: 0x526072, dark: 0x94A3B8)
    public static let inkMuted = adaptiveColor(light: SwissPalette.inkMuted.light, dark: SwissPalette.inkMuted.dark)

    // MARK: - Brand & Semantic Accents

    public static let cobalt = adaptiveColor(light: 0x1D4ED8, dark: 0x60A5FA)
    public static let cobaltTint = adaptiveColor(light: 0xEEF2FF, lightAlpha: 1.0, dark: 0x172554, darkAlpha: 0.55)
    public static let cobaltBorder = adaptiveColor(light: 0xDBEAFE, dark: 0x1E3A8A)

    public static let cyan = adaptiveColor(light: 0x0891B2, dark: 0x22D3EE)
    public static let cyanTint = adaptiveColor(light: 0xECFEFF, lightAlpha: 1.0, dark: 0x083344, darkAlpha: 0.55)

    public static let indigo = adaptiveColor(light: 0x4F46E5, dark: 0x818CF8)
    public static let indigoTint = adaptiveColor(light: 0xEEF2FF, lightAlpha: 1.0, dark: 0x1E1B4B, darkAlpha: 0.55)

    public static let mint = adaptiveColor(light: 0x10B981, dark: 0x34D399)

    public static let positive = adaptiveColor(light: 0x059669, dark: 0x34D399)
    public static let positiveTint = adaptiveColor(light: 0xECFDF5, lightAlpha: 1.0, dark: 0x064E3B, darkAlpha: 0.55)

    public static let negative = adaptiveColor(light: 0xDC2626, dark: 0xF87171)
    public static let negativeTint = adaptiveColor(light: 0xFEF2F2, lightAlpha: 1.0, dark: 0x7F1D1D, darkAlpha: 0.45)

    public static let neutral = adaptiveColor(light: 0x64748B, dark: 0x94A3B8)
    public static let neutralTint = adaptiveColor(light: 0xF1F5F9, dark: 0x1E293B)

    public static let warning = adaptiveColor(light: 0xD97706, dark: 0xFBBF24)
    public static let warningTint = adaptiveColor(light: 0xFFFBEB, lightAlpha: 1.0, dark: 0x78350F, darkAlpha: 0.40)
    public static let warningBorder = adaptiveColor(light: 0xFDE68A, dark: 0x92400E)

    // MARK: - Then and Now (Top Sites widget)

    public static let comparisonTop = adaptiveColor(light: SwissPalette.comparisonTop.light, dark: SwissPalette.comparisonTop.dark)
    public static let comparisonBottom = adaptiveColor(light: SwissPalette.comparisonBottom.light, dark: SwissPalette.comparisonBottom.dark)
    public static let comparisonSecondary = adaptiveColor(
        light: SwissPalette.comparisonSecondary.light, dark: SwissPalette.comparisonSecondary.dark
    )
    /// The level both periods share.
    public static let comparisonBase = adaptiveColor(light: 0x2456D6, dark: 0x5B8CFF)
    public static let comparisonGain = adaptiveColor(light: 0x12A87C, dark: 0x22B985)
    public static let comparisonLoss = adaptiveColor(light: 0xD9691E, dark: 0xDC7D36)
    public static let comparisonGainText = adaptiveColor(
        light: SwissPalette.comparisonGainText.light, dark: SwissPalette.comparisonGainText.dark
    )
    public static let comparisonLossText = adaptiveColor(
        light: SwissPalette.comparisonLossText.light, dark: SwissPalette.comparisonLossText.dark
    )

    // MARK: - Midnight Observatory Hero Surfaces

    public static let heroTop = adaptiveColor(light: 0x0D1833, dark: 0x101E3D)
    public static let heroBottom = adaptiveColor(light: 0x173366, dark: 0x0B1328)
    public static let heroBorder = adaptiveColor(light: 0x284375, dark: 0x243B6B)
    public static let heroInkPrimary = adaptiveColor(light: 0xF8FAFC, dark: 0xF8FAFC)
    public static let heroInkSecondary = adaptiveColor(light: 0xCBD5E1, dark: 0xCBD5E1)
    public static let heroInkMuted = adaptiveColor(light: 0x94A3B8, dark: 0x94A3B8)

    public static var brandAccentGradient: LinearGradient {
        LinearGradient(
            colors: [cobalt, cyan, mint],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    // MARK: - Primary Actions & Elevation

    public static let primaryActionBackground = adaptiveColor(light: 0x0F172A, dark: 0xF8FAFC)
    public static let primaryActionForeground = adaptiveColor(light: 0xFFFFFF, dark: 0x0F172A)
    public static let cardShadow = adaptiveColor(
        light: 0x0F172A,
        lightAlpha: 0.04,
        dark: 0x000000,
        darkAlpha: 0.0
    )

    // MARK: - Helpers

    public static func adaptiveColor(
        light: UInt32,
        lightAlpha: Double = 1.0,
        dark: UInt32,
        darkAlpha: Double = 1.0
    ) -> Color {
        #if os(watchOS)
        // Watch apps are always dark, and UIKit has no dynamic colors there.
        return Color(
            red: Double((dark >> 16) & 0xFF) / 255.0,
            green: Double((dark >> 8) & 0xFF) / 255.0,
            blue: Double(dark & 0xFF) / 255.0,
            opacity: darkAlpha
        )
        #elseif canImport(UIKit)
        return Color(
            uiColor: UIColor { traits in
                if traits.userInterfaceStyle == .dark {
                    return uiColor(hex: dark, alpha: darkAlpha)
                }
                return uiColor(hex: light, alpha: lightAlpha)
            }
        )
        #elseif canImport(AppKit)
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                if isDark {
                    return nsColor(hex: dark, alpha: darkAlpha)
                }
                return nsColor(hex: light, alpha: lightAlpha)
            }
        )
        #else
        return Color(
            red: Double((light >> 16) & 0xFF) / 255.0,
            green: Double((light >> 8) & 0xFF) / 255.0,
            blue: Double(light & 0xFF) / 255.0,
            opacity: lightAlpha
        )
        #endif
    }

    #if canImport(UIKit) && !os(watchOS)
    private static func uiColor(hex: UInt32, alpha: Double) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: CGFloat(alpha)
        )
    }
    #elseif canImport(AppKit)
    private static func nsColor(hex: UInt32, alpha: Double) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: CGFloat(alpha)
        )
    }
    #endif
}

// MARK: - Card Modifier

public extension View {
    /// Applies a pure hairline-bordered Swiss Precision Studio card surface with subtle elevation.
    func swissCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(SwissCardModifier(cornerRadius: cornerRadius))
    }

    /// Applies the Midnight Observatory hero card surface with ambient radial glow and crisp border.
    func swissHeroCard(cornerRadius: CGFloat = 20) -> some View {
        modifier(SwissHeroCardModifier(cornerRadius: cornerRadius))
    }
}

private struct SwissCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(SwissTheme.surface, in: shape)
            .overlay(
                shape.strokeBorder(SwissTheme.border, lineWidth: 1)
            )
            .shadow(color: SwissTheme.cardShadow, radius: 6, y: 2)
    }
}

private struct SwissHeroCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    LinearGradient(
                        colors: [SwissTheme.heroTop, SwissTheme.heroBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    RadialGradient(
                        colors: [
                            SwissTheme.mint.opacity(0.22),
                            SwissTheme.cyan.opacity(0.10),
                            Color.clear,
                        ],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: 220
                    )

                    RadialGradient(
                        colors: [
                            SwissTheme.cobalt.opacity(0.22),
                            Color.clear,
                        ],
                        center: .bottomLeading,
                        startRadius: 0,
                        endRadius: 180
                    )
                }
                .clipShape(shape)
            }
            .overlay(
                shape.strokeBorder(SwissTheme.heroBorder, lineWidth: 1)
            )
            .shadow(
                color: Color(red: 13.0 / 255.0, green: 24.0 / 255.0, blue: 51.0 / 255.0).opacity(0.18),
                radius: 14,
                y: 6
            )
    }
}

// MARK: - Shared Typographic & Data Primitives

/// Uppercase wide-tracked micro-kicker used for Swiss editorial section headers and metric labels.
public struct SwissKicker: View {
    private let text: String
    private let size: CGFloat
    private let tracking: CGFloat

    public init(_ text: String, size: CGFloat = 10.5, tracking: CGFloat = 0.8) {
        self.text = text
        self.size = size
        self.tracking = tracking
    }

    public var body: some View {
        Text(text.uppercased())
            .font(.system(size: size, weight: .semibold))
            .tracking(tracking)
            .foregroundStyle(SwissTheme.inkMuted)
            .lineLimit(1)
    }
}

/// Crisp hairline horizontal progress track filled with precision cobalt or a custom accent tint.
public struct SwissProgressTrack: View {
    public let fraction: CGFloat
    public let height: CGFloat
    public let tint: Color?

    public init(fraction: CGFloat, height: CGFloat = 3.5, tint: Color? = nil) {
        self.fraction = min(1, max(0, fraction))
        self.height = height
        self.tint = tint
    }

    private var fillStyle: LinearGradient {
        if let tint {
            return LinearGradient(
                colors: [tint.opacity(0.88), tint],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        return LinearGradient(
            colors: [SwissTheme.cobalt, SwissTheme.cyan],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    public var body: some View {
        GeometryReader { proxy in
            let clampedWidth = max(fraction > 0 ? height : 0, proxy.size.width * fraction)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(SwissTheme.divider)
                    .frame(height: height)

                Capsule()
                    .fill(fillStyle)
                    .frame(width: clampedWidth, height: height)
            }
        }
        .frame(height: height)
    }
}

/// Deterministic 6-color Swiss accent palette ensuring every site keeps a consistent visual identity.
public enum SwissSiteAccent: Sendable {
    public static func color(for siteID: Int) -> Color {
        switch abs(siteID) % 6 {
        case 0:
            return SwissTheme.adaptiveColor(light: 0x1D4ED8, dark: 0x60A5FA) // Cobalt
        case 1:
            return SwissTheme.adaptiveColor(light: 0x0891B2, dark: 0x22D3EE) // Teal/Cyan
        case 2:
            return SwissTheme.adaptiveColor(light: 0x4F46E5, dark: 0x818CF8) // Indigo
        case 3:
            return SwissTheme.adaptiveColor(light: 0x059669, dark: 0x34D399) // Emerald
        case 4:
            return SwissTheme.adaptiveColor(light: 0xD97706, dark: 0xFBBF24) // Amber
        default:
            return SwissTheme.adaptiveColor(light: 0xE11D48, dark: 0xFB7185) // Rose
        }
    }

    public static func tint(for siteID: Int) -> Color {
        switch abs(siteID) % 6 {
        case 0:
            return SwissTheme.adaptiveColor(light: 0xEEF2FF, dark: 0x172554, darkAlpha: 0.65)
        case 1:
            return SwissTheme.adaptiveColor(light: 0xECFEFF, dark: 0x083344, darkAlpha: 0.65)
        case 2:
            return SwissTheme.adaptiveColor(light: 0xEEF2FF, dark: 0x1E1B4B, darkAlpha: 0.65)
        case 3:
            return SwissTheme.adaptiveColor(light: 0xECFDF5, dark: 0x064E3B, darkAlpha: 0.65)
        case 4:
            return SwissTheme.adaptiveColor(light: 0xFFFBEB, dark: 0x78350F, darkAlpha: 0.55)
        default:
            return SwissTheme.adaptiveColor(light: 0xFFF1F2, dark: 0x881337, darkAlpha: 0.55)
        }
    }
}

/// Crisp rounded-square monogram badge uniquely color-coded by `siteID`.
public struct SwissSiteBadge: View {
    public let name: String
    public let siteID: Int
    public let size: CGFloat

    public init(name: String, siteID: Int, size: CGFloat = 38) {
        self.name = name
        self.siteID = siteID
        self.size = size
    }

    private var initials: String {
        let words = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split { $0.isWhitespace || $0 == "-" || $0 == "_" }
            .filter { !$0.isEmpty }
        guard let first = words.first else {
            return "?"
        }
        if words.count >= 2, let firstChar = first.first, let secondChar = words[1].first {
            return "\(firstChar)\(secondChar)".uppercased()
        }
        if let firstChar = first.first {
            return String(firstChar).uppercased()
        }
        return "?"
    }

    public var body: some View {
        let base = SwissSiteAccent.color(for: siteID)
        let cornerRadius = size * 0.28
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Text(initials)
            .font(.system(size: size * (initials.count > 1 ? 0.36 : 0.44), weight: .bold, design: .rounded))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [base.opacity(0.86), base],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: shape
            )
            .overlay(
                shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )
            .shadow(color: base.opacity(0.22), radius: max(2, size * 0.12), y: max(1, size * 0.05))
            .accessibilityHidden(true)
    }
}

/// Centered SF Symbol housed in a soft-tinted rounded square for clear visual scanning.
public struct SwissIconBadge: View {
    public let systemImage: String
    public let tint: Color
    public let background: Color
    public let size: CGFloat
    public let iconScale: CGFloat

    public init(
        systemImage: String,
        tint: Color,
        background: Color,
        size: CGFloat = 26,
        iconScale: CGFloat = 0.46
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.background = background
        self.size = size
        self.iconScale = iconScale
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Image(systemName: systemImage)
            .font(.system(size: size * iconScale, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: shape)
            .overlay(
                shape.strokeBorder(tint.opacity(0.12), lineWidth: 0.75)
            )
            .accessibilityHidden(true)
    }
}

/// Qumara's signature 4×4 ascending luminous dot-matrix motif echoing the app icon.
public struct SwissDotMatrixMotif: View {
    public let dotSize: CGFloat
    public let spacing: CGFloat
    public let onDark: Bool

    public init(dotSize: CGFloat = 6, spacing: CGFloat = 4.5, onDark: Bool = true) {
        self.dotSize = dotSize
        self.spacing = spacing
        self.onDark = onDark
    }

    private func dotColor(row: Int, col: Int) -> Color {
        // Ascending staircase filled in bottom-right matching BrandIcon.png
        let activeThreshold = 3 - row
        guard col >= activeThreshold else {
            return onDark ? Color.white.opacity(0.10) : SwissTheme.border.opacity(0.55)
        }
        switch col {
        case 0:
            return Color(red: 59.0 / 255.0, green: 130.0 / 255.0, blue: 246.0 / 255.0) // Cobalt
        case 1:
            return row == 3
                ? Color(red: 59.0 / 255.0, green: 130.0 / 255.0, blue: 246.0 / 255.0)
                : Color(red: 34.0 / 255.0, green: 211.0 / 255.0, blue: 238.0 / 255.0)
        case 2:
            return row == 3
                ? Color(red: 6.0 / 255.0, green: 182.0 / 255.0, blue: 212.0 / 255.0)
                : Color(red: 16.0 / 255.0, green: 185.0 / 255.0, blue: 129.0 / 255.0)
        default:
            return Color(red: 52.0 / 255.0, green: 211.0 / 255.0, blue: 153.0 / 255.0) // Mint
        }
    }

    public var body: some View {
        VStack(spacing: spacing) {
            ForEach(0 ..< 4, id: \.self) { row in
                HStack(spacing: spacing) {
                    ForEach(0 ..< 4, id: \.self) { col in
                        Circle()
                            .fill(dotColor(row: row, col: col))
                            .frame(width: dotSize, height: dotSize)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Multi-segment horizontal capsule bar displaying proportional traffic share across sites.
public struct SwissTrafficShareBar: View {
    public struct Segment: Identifiable, Sendable {
        public let id: Int
        public let fraction: Double

        public init(id: Int, fraction: Double) {
            self.id = id
            self.fraction = max(0, fraction)
        }
    }

    public let segments: [Segment]
    public let height: CGFloat
    public let onDark: Bool

    public init(segments: [(id: Int, fraction: Double)], height: CGFloat = 6, onDark: Bool = true) {
        self.segments = segments
            .filter { $0.fraction > 0 }
            .map { Segment(id: $0.id, fraction: $0.fraction) }
        self.height = height
        self.onDark = onDark
    }

    public var body: some View {
        let trackColor = onDark ? Color.white.opacity(0.10) : SwissTheme.divider
        GeometryReader { proxy in
            let totalFraction = max(segments.reduce(0) { $0 + $1.fraction }, 1.0)
            let gap: CGFloat = 2
            let totalGap = CGFloat(max(segments.count - 1, 0)) * gap
            let usableWidth = max(proxy.size.width - totalGap, 0)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: height)

                HStack(spacing: gap) {
                    ForEach(segments) { segment in
                        let width = max(height * 0.65, usableWidth * CGFloat(segment.fraction / totalFraction))
                        Rectangle()
                            .fill(SwissSiteAccent.color(for: segment.id))
                            .frame(width: width, height: height)
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Semantic foreground and background token pair for a `TrendDirection`.
public struct SwissDeltaStyle: Sendable {
    public let foreground: Color
    public let background: Color

    public init(direction: TrendDirection) {
        switch direction {
        case .up:
            self.foreground = SwissTheme.positive
            self.background = SwissTheme.positiveTint
        case .down:
            self.foreground = SwissTheme.negative
            self.background = SwissTheme.negativeTint
        case .flat:
            self.foreground = SwissTheme.neutral
            self.background = SwissTheme.neutralTint
        case .new:
            self.foreground = SwissTheme.cobalt
            self.background = SwissTheme.cobaltTint
        }
    }
}

/// Non-interactive inline 7-day sparkline curve styled with sentiment-aware Swiss Precision colors.
public struct SwissMiniSparkline: View {
    public let points: [SparklinePoint]
    public let direction: TrendDirection

    public init(points: [SparklinePoint], direction: TrendDirection) {
        self.points = points
        self.direction = direction
    }

    private var strokeStyle: AnyShapeStyle {
        switch direction {
        case .up, .new:
            return AnyShapeStyle(
                LinearGradient(
                    colors: [SwissTheme.cobalt, SwissTheme.positive],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        case .down:
            return AnyShapeStyle(SwissTheme.negative.opacity(0.85))
        case .flat:
            return AnyShapeStyle(SwissTheme.neutral.opacity(0.85))
        }
    }

    private var areaColor: Color {
        switch direction {
        case .up, .new:
            return SwissTheme.positive
        case .down:
            return SwissTheme.negative
        case .flat:
            return SwissTheme.neutral
        }
    }

    private var yDomain: ClosedRange<Double> {
        let values = points.map { Double($0.visits) }
        guard let minVal = values.min(), let maxVal = values.max() else {
            return 0 ... 1
        }
        if minVal == maxVal {
            let padding = max(minVal * 0.25, 1)
            return max(0, minVal - padding) ... (maxVal + padding)
        }
        let span = maxVal - minVal
        return max(0, minVal - span * 0.2) ... (maxVal + span * 0.12)
    }

    public var body: some View {
        Chart {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                AreaMark(
                    x: .value("Day", index),
                    yStart: .value("Baseline", yDomain.lowerBound),
                    yEnd: .value("Visits", Double(point.visits))
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            areaColor.opacity(0.16),
                            areaColor.opacity(0.01),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("Day", index),
                    y: .value("Visits", Double(point.visits))
                )
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                .foregroundStyle(strokeStyle)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: yDomain)
        .chartXScale(domain: 0 ... max(points.count - 1, 1))
        .chartPlotStyle { plotArea in
            plotArea.clipped()
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Raw sRGB values of the tokens whose contrast is checked by tests.
public enum SwissPalette {
    public static let canvas: (light: UInt32, dark: UInt32) = (0xF6F7F9, 0x0B0F17)
    public static let surface: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x131926)
    /// At least 4.5:1 (WCAG AA for text) on `canvas` and `surface` in both appearances.
    public static let inkMuted: (light: UInt32, dark: UInt32) = (0x617085, 0x8A99AD)

    /// Background of the Top Sites widget, and its texts: at least 4.5:1 on both ends.
    public static let comparisonTop: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x262B38)
    public static let comparisonBottom: (light: UInt32, dark: UInt32) = (0xFFFFFF, 0x181C26)
    public static let comparisonSecondary: (light: UInt32, dark: UInt32) = (0x56627A, 0xAAB3C5)
    public static let comparisonGainText: (light: UInt32, dark: UInt32) = (0x07704F, 0x5FE6B6)
    public static let comparisonLossText: (light: UInt32, dark: UInt32) = (0xA84A0C, 0xFFB87F)

    /// WCAG 2.x contrast ratio between two opaque sRGB colors (`0xRRGGBB`), from 1 to 21.
    public static func contrastRatio(_ first: UInt32, _ second: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ value: UInt32) -> Double {
                let c = Double(value & 0xFF) / 255
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
