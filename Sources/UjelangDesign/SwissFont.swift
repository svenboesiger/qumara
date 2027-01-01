import SwiftUI

/// Dynamic Type for the design system's point-size fonts.
///
/// `Font.system(size:)` never scales. `swissFont(size:weight:relativeTo:)` keeps the design's exact size at
/// the default content size (`.large`) and scales it with the user's text size like the given text style,
/// through `@ScaledMetric`.
public enum SwissFont {
    /// The text style a point size scales with: big numbers like titles, small labels like captions.
    public static func textStyle(forSize size: CGFloat) -> Font.TextStyle {
        switch size {
        case 28...: .largeTitle
        case 22..<28: .title
        case 18..<22: .title3
        case 15.5..<18: .body
        case 14.5..<15.5: .callout
        case 13..<14.5: .subheadline
        case 12..<13: .footnote
        case 11..<12: .caption
        default: .caption2
        }
    }
}

/// View modifier behind `swissFont(size:weight:design:relativeTo:)`.
public struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    public init(size: CGFloat, weight: Font.Weight, design: Font.Design, relativeTo textStyle: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        self.weight = weight
        self.design = design
    }

    public func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

public extension View {
    /// A system font of `size` points at the default text size that follows Dynamic Type.
    /// `relativeTo` defaults to the text style closest to `size` (see `SwissFont.textStyle(forSize:)`).
    func swissFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default,
        relativeTo textStyle: Font.TextStyle? = nil
    ) -> some View {
        modifier(
            ScaledFont(
                size: size,
                weight: weight,
                design: design,
                relativeTo: textStyle ?? SwissFont.textStyle(forSize: size)
            )
        )
    }
}

/// A row that becomes a leading-aligned column at accessibility text sizes, where side-by-side content
/// would truncate.
public struct SwissAdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let alignment: VerticalAlignment
    private let spacing: CGFloat?
    private let columnSpacing: CGFloat?
    private let content: Content

    public init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat? = nil,
        columnSpacing: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.columnSpacing = columnSpacing
        self.content = content()
    }

    public var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: columnSpacing ?? spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout {
            content
        }
        .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
    }
}

public extension View {
    /// `lineLimit(1)` normally; up to `accessibilityLines` lines at accessibility text sizes.
    func swissLineLimit(_ accessibilityLines: Int = 3) -> some View {
        modifier(SwissLineLimit(accessibilityLines: accessibilityLines))
    }
}

private struct SwissLineLimit: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let accessibilityLines: Int

    func body(content: Content) -> some View {
        content.lineLimit(dynamicTypeSize.isAccessibilitySize ? accessibilityLines : 1)
    }
}
