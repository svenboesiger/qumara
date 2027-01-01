import Foundation
import Testing
@testable import UjelangCore

/// The numbers behind the "Then and now" bars of the Top Sites widget.
struct VisitsComparisonTests {
    private func site(_ id: Int, _ visits: Int, _ previous: Int, reportsPrevious: Bool = true) -> SiteOverviewItem {
        SiteOverviewItem(
            id: id, label: "S\(id)", mainURL: "", visits: visits, previousVisits: previous, pageviews: 0, actions: 0,
            reportsPreviousVisits: reportsPrevious
        )
    }

    // MARK: - Segments

    @Test(arguments: [
        // current, previous, base, gain, loss, change
        (29, 2, 2, 27, 0, 27),
        (38, 45, 38, 0, 7, -7),
        (13, 0, 0, 13, 0, 13),
        (9, 9, 9, 0, 0, 0),
        (0, 4, 0, 0, 4, -4),
        (0, 0, 0, 0, 0, 0),
    ])
    func segments(current: Int, previous: Int, base: Int, gain: Int, loss: Int, change: Int) {
        let comparison = VisitsComparison(current: current, previous: previous)
        #expect(comparison.base == base)
        #expect(comparison.gain == gain)
        #expect(comparison.loss == loss)
        #expect(comparison.change == change)
        #expect(comparison.extent == max(current, previous))
    }

    @Test func anUnknownPreviousValueIsNoChange() {
        let comparison = VisitsComparison(current: 12, previous: nil)
        #expect(comparison.change == nil)
        #expect((comparison.base, comparison.gain, comparison.loss) == (12, 0, 0))
    }

    // MARK: - Widths

    @Test func allRowsShareOneScale() {
        // The longest row fills the width, gap included.
        let shrunk = VisitsComparison(current: 60, previous: 100).barWidths(in: 201.5, scale: 100)
        #expect(shrunk == .init(base: 120, change: 80))
        let grown = VisitsComparison(current: 50, previous: 25).barWidths(in: 201.5, scale: 100)
        #expect(grown.base == grown.change)
        #expect(abs(grown.base + grown.change + VisitsComparison.segmentGap - 100.75) < 0.001)
        #expect(VisitsComparison(current: 50, previous: 50).barWidths(in: 200, scale: 100) == .init(base: 100, change: 0))
    }

    @Test func tinySegmentsStayVisible() {
        let tinyGain = VisitsComparison(current: 10_001, previous: 10_000).barWidths(in: 200, scale: 10_001)
        #expect(tinyGain.change == VisitsComparison.minimumSegment)
        #expect(abs(tinyGain.base + tinyGain.change + VisitsComparison.segmentGap - 200) < 0.001)

        let tinyBase = VisitsComparison(current: 1, previous: 10_000).barWidths(in: 200, scale: 10_000)
        #expect(tinyBase.base == VisitsComparison.minimumSegment)

        let tinyRow = VisitsComparison(current: 2, previous: 1).barWidths(in: 200, scale: 1_000_000)
        #expect(tinyRow == .init(base: VisitsComparison.minimumSegment, change: VisitsComparison.minimumSegment))
    }

    @Test func nothingIsDrawnForZeroOrWithoutAScale() {
        #expect(VisitsComparison(current: 0, previous: 0).barWidths(in: 200, scale: 10) == .init(base: 0, change: 0))
        #expect(VisitsComparison(current: 0, previous: 0).barWidths(in: 200, scale: 0) == .init(base: 0, change: 0))
        #expect(VisitsComparison(current: 5, previous: 1).barWidths(in: 0, scale: 5) == .init(base: 0, change: 0))
    }

    // MARK: - Sites

    @Test func totalOfTheListedSites() {
        let total = VisitsComparison(total: [site(1, 38, 45), site(2, 29, 2), site(3, 13, 0), site(4, 8, 5)])
        #expect(total == VisitsComparison(current: 88, previous: 52))
        #expect(total.change == 36)
    }

    @Test func oneUnknownPreviousValueLeavesTheTotalWithoutAComparison() {
        let sites = [site(1, 38, 45), site(2, 29, 0, reportsPrevious: false)]
        #expect(VisitsComparison(total: sites) == VisitsComparison(current: 67, previous: nil))
        #expect(VisitsComparison(sites[1]) == VisitsComparison(current: 29, previous: nil))
        #expect(VisitsComparison(sites[0]) == VisitsComparison(current: 38, previous: 45))
    }

    // MARK: - Cache

    @Test func theCacheKeepsThatAPreviousValueIsUnknown() throws {
        let sites = [site(1, 5, 0, reportsPrevious: false), site(2, 5, 0), site(3, 5, 4)]
        let decoded = try JSONDecoder().decode([SiteOverviewItem].self, from: JSONEncoder().encode(sites))
        #expect(decoded == sites)
        #expect(decoded.map(\.reportsPreviousVisits) == [false, true, true])
    }

    @Test func cachesOfEarlierVersionsStillDecode() throws {
        let json = #"[{"idsite":3,"label":"Shop","main_url":"","nb_visits":12,"previous_nb_visits":8,"nb_pageviews":1,"nb_actions":1}]"#
        let decoded = try JSONDecoder().decode([SiteOverviewItem].self, from: Data(json.utf8))
        #expect(decoded.map { VisitsComparison($0) } == [VisitsComparison(current: 12, previous: 8)])
    }
}
