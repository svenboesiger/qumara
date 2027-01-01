import SwiftUI
import UjelangCore
import UjelangDesign

/// Where the countries of a `WorldMap` are on a drawing of a given size, in the Equal Earth projection. The paths
/// are built once per size and kept: the map is drawn again with every tap and every live answer.
@MainActor
final class WorldMapLayout {
    struct Shape: Sendable {
        /// Lower-case country code; empty for land without one.
        let code: String
        /// All rings of the country; filled by the even-odd rule.
        let path: Path
    }

    /// The outlines in the app's bundle, with their paths, for every map on screen.
    static let bundled = WorldMapLayout(map: .bundled)

    let map: WorldMap
    /// The projected extent of the land: narrower in the south than the whole projection, as Antarctica is left out.
    private let south: Double
    private let north: Double
    private var built: (size: CGSize, shapes: [Shape])?
    private var centroids: [String: MapPoint?] = [:]

    init(map: WorldMap) {
        self.map = map
        let heights = map.countries.flatMap(\.rings).joined().map { EqualEarth.project($0).y }
        south = heights.min() ?? -EqualEarth.yLimit
        north = heights.max() ?? EqualEarth.yLimit
    }

    /// Width to height of the map.
    var aspectRatio: CGFloat {
        CGFloat(2 * EqualEarth.xLimit / max(north - south, 0.1))
    }

    /// A place on the globe as a point of the drawing: east is right, north is up, the map centred in `size`.
    func point(_ place: MapPoint, in size: CGSize) -> CGPoint {
        let scale = min(Double(size.width) / (2 * EqualEarth.xLimit), Double(size.height) / max(north - south, 0.1))
        let projected = EqualEarth.project(place)
        let left = (Double(size.width) - 2 * EqualEarth.xLimit * scale) / 2
        let top = (Double(size.height) - (north - south) * scale) / 2
        return CGPoint(x: left + (projected.x + EqualEarth.xLimit) * scale, y: top + (north - projected.y) * scale)
    }

    /// One shape per country, in the map's order.
    func shapes(in size: CGSize) -> [Shape] {
        if let built, built.size == size {
            return built.shapes
        }
        let shapes = map.countries.map { country in
            var path = Path()
            for ring in country.rings {
                path.addLines(ring.map { point($0, in: size) })
                path.closeSubpath()
            }
            return Shape(code: country.code, path: path)
        }
        built = (size, shapes)
        return shapes
    }

    /// Where a country's dot goes: the centroid of its largest part. `nil` for a country the map doesn't have.
    func dotCentre(of code: String, in size: CGSize) -> CGPoint? {
        if centroids[code] == nil {
            centroids[code] = .some(map.centroid(of: code))
        }
        return (centroids[code] ?? nil).map { point($0, in: size) }
    }

    /// How thick the outline of the chosen country is drawn.
    static let outlineWidth: CGFloat = 1.5
    /// How far the ring is from the bounds of what it goes around.
    static let ringMargin: CGFloat = 2 * outlineWidth + 1
    /// A country narrower or lower than this gets a ring: a line along its border would cover its shade.
    static let smallestOutlinedSide: CGFloat = 12

    /// What marks a country as the chosen one: its border, or for a small country a ring that leaves its shade
    /// visible. The ring goes around the country's largest part, where its dot goes, too: around all parts it would
    /// be large for a country with islands, and larger than the map for Fiji, which lies at both of its ends. It is
    /// as wide and as high as that part and round at its ends, so that a narrow country is not in the middle of a
    /// large circle: a circle for a country as wide as high, a longer shape for Mongolia.
    /// `nil` for a country the map doesn't have.
    func outline(of code: String, in size: CGSize) -> Path? {
        guard !code.isEmpty, let shape = shapes(in: size).first(where: { $0.code == code }) else {
            return nil
        }
        let all = shape.path.boundingRect
        guard min(all.width, all.height) < Self.smallestOutlinedSide else {
            return shape.path
        }
        var largest = Path()
        largest.addLines((map.largestRing(of: code) ?? []).map { point($0, in: size) })
        let bounds = largest.isEmpty ? all : largest.boundingRect
        let frame = bounds.insetBy(dx: -Self.ringMargin, dy: -Self.ringMargin)
        // Round as far as the line stays its own width away from the corners of the part's bounds: it touches
        // nothing of the part.
        let roundest = (2.0.squareRoot() * Self.ringMargin - Self.outlineWidth) / (2.0.squareRoot() - 1)
        let radius = min(min(frame.width, frame.height) / 2, roundest)
        return Path(roundedRect: frame, cornerRadius: radius, style: .circular)
    }

    /// A dot grows with the logarithm of its count, up to four times the smallest, which is a little larger on a
    /// wide map.
    static func dotRadius(count: Int, width: CGFloat) -> CGFloat {
        let smallest = min(6, max(3, width / 110))
        return smallest * min(4, 1 + 0.6 * CGFloat(log2(Double(max(1, count)))))
    }

    /// The country at a point of the drawing: a dot first, the smallest before a larger one over it, and a little
    /// beyond its edge; then the land. `nil` for the sea and for land without a code.
    func code(at location: CGPoint, in size: CGSize, dots: [String: Int] = [:]) -> String? {
        let slack: CGFloat = 6
        let hit = dots.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }.first { code, count in
            guard let centre = dotCentre(of: code, in: size) else {
                return false
            }
            return hypot(centre.x - location.x, centre.y - location.y) <= Self.dotRadius(count: count, width: size.width) + slack
        }
        if let hit {
            return hit.key
        }
        return shapes(in: size).first { !$0.code.isEmpty && $0.path.contains(location, eoFill: true) }?.code
    }
}

/// The world's countries, drawn by the app from the outlines in its bundle: no map service and no tiles. Countries
/// are shaded in five steps of the accent colour, or marked with dots; land without a figure is neutral. One
/// element for VoiceOver: the caller gives it a summary, and the list under the map has the figures.
struct WorldMapCanvas: View {
    /// Steps of the accent colour, lightest first; a country without visits has none.
    static let shadeCount = 5

    /// 1…`shadeCount` by lower-case country code; a country that is not named is neutral land.
    var shades: [String: Int] = [:]
    /// Counts by lower-case country code, each drawn as a dot at the country's centre.
    var dots: [String: Int] = [:]
    /// The country that is outlined, or whose dot is: the one the user chose.
    var selected: String?
    /// A tap on a country, or `nil` for a tap on the sea.
    var onSelect: (String?) -> Void = { _ in }

    static func color(shade: Int) -> Color {
        shade <= 0 ? SwissTheme.border : SwissTheme.cobalt.opacity(0.22 + 0.78 * Double(min(shade, shadeCount)) / Double(shadeCount))
    }

    var body: some View {
        let layout = WorldMapLayout.bundled
        GeometryReader { proxy in
            let size = proxy.size
            let shapes = layout.shapes(in: size)
            // Large dots first, so that a small one on top of them stays visible.
            let marks = dots.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.compactMap { code, count in
                layout.dotCentre(of: code, in: size).map { centre in
                    (code: code, centre: centre, radius: WorldMapLayout.dotRadius(count: count, width: size.width))
                }
            }
            // With dots on the map the chosen country's dot is outlined, not its border.
            let outline = dots.isEmpty ? selected.flatMap { layout.outline(of: $0, in: size) } : nil
            Canvas { context, _ in
                for shape in shapes {
                    context.fill(shape.path, with: .color(Self.color(shade: shades[shape.code] ?? 0)), style: FillStyle(eoFill: true))
                    context.stroke(shape.path, with: .color(SwissTheme.surface), lineWidth: 0.5)
                }
                if let outline {
                    context.stroke(outline, with: .color(SwissTheme.inkPrimary), lineWidth: WorldMapLayout.outlineWidth)
                }
                for mark in marks {
                    let circle = Path(ellipseIn: CGRect(
                        x: mark.centre.x - mark.radius, y: mark.centre.y - mark.radius, width: 2 * mark.radius, height: 2 * mark.radius
                    ))
                    context.fill(circle, with: .color(SwissTheme.cobalt.opacity(0.85)))
                    context.stroke(
                        circle, with: .color(mark.code == selected ? SwissTheme.inkPrimary : SwissTheme.surface),
                        lineWidth: mark.code == selected ? WorldMapLayout.outlineWidth : 1
                    )
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                onSelect(layout.code(at: tap.location, in: size, dots: dots))
            })
        }
        .aspectRatio(layout.aspectRatio, contentMode: .fit)
    }
}
