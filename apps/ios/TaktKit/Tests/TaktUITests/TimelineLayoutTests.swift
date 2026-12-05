import Foundation
import Testing
@testable import TaktUI

@MainActor
struct TimelineLayoutTests {
    private func step(_ id: String, _ state: RunModel.StepState) -> RunModel.Step {
        RunModel.Step(id: id, name: id, place: "", state: state, time: nil, fixed: false)
    }

    private func heights(_ ids: [String]) -> [TimelineLayout.HeightKey: CGFloat] {
        var h: [TimelineLayout.HeightKey: CGFloat] = [:]
        for id in ids {
            h[.init(id: id, role: .current)] = 160
            h[.init(id: id, role: .next)] = 70
        }
        return h
    }

    /// A step added in 编辑 becomes next before its probe reports: the last measured layout stays on screen (no
    /// empty frame), then the new one takes over once the heights are in.
    @Test func unmeasuredNextStepHoldsTheLastLayout() {
        let before = [step("a", .current), step("b", .upcoming)]
        let measured = TimelineLayout(steps: before, finished: false, heights: heights(["a", "b"]))
        #expect(measured.ready)

        let after = [step("a", .current), step("new", .upcoming), step("b", .upcoming)]
        let pending = TimelineLayout(steps: after, finished: false, heights: heights(["a", "b"]))
        #expect(!pending.ready)
        let shown = pending.held(measured)
        #expect(shown == measured)
        #expect(shown.items.map(\.id) == ["a", "b"])

        let arrived = TimelineLayout(steps: after, finished: false, heights: heights(["a", "b", "new"]))
        #expect(arrived.held(measured) == arrived)
    }

    /// Only the first open, with nothing measured yet, starts from an empty timeline.
    @Test func firstOpenStaysUnreadyUntilMeasured() {
        let steps = [step("a", .current), step("b", .upcoming)]
        let pending = TimelineLayout(steps: steps, finished: false, heights: [:])
        #expect(!pending.held(nil).ready)
    }
}
