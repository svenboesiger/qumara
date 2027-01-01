import Testing
@testable import UjelangCore

@Suite("Rating prompt")
struct RatingPromptStateTests {
    private let start = DayStamp(year: 2027, month: 1, day: 4)

    private func state(usedOn offsets: [Int]) -> RatingPromptState {
        var state = RatingPromptState()
        offsets.forEach { state.noteUse(on: start.adding(days: $0)) }
        return state
    }

    @Test func aDayCountsOnce() {
        var state = state(usedOn: [0])
        let again = state.noteUse(on: start)
        let earlier = state.noteUse(on: start.adding(days: -1))
        #expect(!again && !earlier)
        #expect(state.dayCount == 1)
    }

    @Test(arguments: [
        ([], 30, false), ([0, 1, 2, 3], 30, false), ([0, 1, 2, 3, 4], 4, false), ([0, 1, 2, 3, 4], 6, false),
        ([0, 1, 2, 3, 4], 7, true), ([0, 3, 9, 20, 40], 40, true),
    ])
    func needsFiveDaysOverAWeek(offsets: [Int], today: Int, expected: Bool) {
        #expect(state(usedOn: offsets).shouldAsk(on: start.adding(days: today), version: "1.3") == expected)
    }

    @Test func asksAgainOnlyLaterInANewVersionAfterMoreUse() {
        var state = state(usedOn: Array(0...7))
        state.noteQuestion(on: start.adding(days: 7), version: "1.3")
        let later = start.adding(days: 7 + RatingPromptState.pause)
        #expect(!state.shouldAsk(on: later, version: "1.4"))
        for day in 8...30 { state.noteUse(on: start.adding(days: day)) }
        #expect(!state.shouldAsk(on: start.adding(days: 30), version: "1.4"))
        #expect(!state.shouldAsk(on: later.adding(days: -1), version: "1.4"))
        #expect(!state.shouldAsk(on: later, version: "1.3"))
        #expect(state.shouldAsk(on: later, version: "1.4"))
    }
}
