import Foundation
import Observation
import os
import TaktAPI
import TaktCore

private let log = Logger(subsystem: "dev.takt.app", category: "run")

/// 执行: one run as a timeline. The run's leaf steps in order, each completed / skipped / current / upcoming,
/// with its time (fixed on the step, else laid out from the run's start) and the leg from the current step
/// to the next.
@MainActor
@Observable
public final class RunModel {
    public enum StepState: Equatable, Sendable { case completed, skipped, current, upcoming }

    public struct Step: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var place: String
        public var state: StepState
        /// When the step starts: its own fixed time, or where the schedule puts it. nil = unknown, or skipped
        /// (a skipped step takes no time).
        public var time: Date?
        /// `time` is the step's own fixed start.
        public var fixed: Bool
        /// The stages it is in.
        public var within: [String] = []
    }

    /// From the current step to the next.
    public struct Leg: Equatable, Sendable {
        /// Straight line; nil when either step has no coordinates.
        public var km: Double?
        /// Travel time; nil when either step has no coordinates.
        public var minutes: Double?
    }

    public let runId: String
    private let backend: any TaktBackend
    private let travel: TravelTimes

    public private(set) var detail: RunDetail?
    /// The run's task tree, for the steps' states and times.
    public private(set) var tree: ProjectTree?
    /// The run's leaf steps in order.
    public var steps: [Step] {
        guard let tree else { return [] }
        _ = travel.version // recomputed when real travel times land
        // A finished run (by its last step or by hand) has no current step.
        return Self.steps(tree, current: isFinished ? nil : detail?.state.current?.task.id, travel: travel)
    }
    public private(set) var busy = false
    /// Short, user-facing message for the last failure. Cleared on the next action.
    public var notice: String?

    public init(runId: String, backend: any TaktBackend, travel: TravelTimes? = nil) {
        self.runId = runId
        self.backend = backend
        self.travel = travel ?? TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil)
    }

    public var isFinished: Bool { detail?.run.finishedAt != nil }
    public var current: Step? { steps.first { $0.state == .current } }
    /// The step after the current one (skipped steps are passed over).
    public var next: Step? {
        guard !isFinished, let id = detail?.state.next?.step.task.id else { return nil }
        return steps.first { $0.id == id }
    }

    public var leg: Leg? {
        guard !isFinished, let n = detail?.state.next else { return nil }
        let point = { (t: RunTask) in t.lat.flatMap { lat in t.lng.map { GeoPoint(lat: lat, lng: $0) } } }
        guard let cur = detail?.state.current, let a = point(cur.task), let b = point(n.step.task) else {
            return Leg(km: n.km, minutes: nil)
        }
        return Leg(km: n.km, minutes: travel.minutes(a, b).minutes)
    }

    /// The project's time zone (times show in it).
    public var timeZone: TimeZone { tree.flatMap { TimeZone(identifier: $0.project.timeZone) } ?? .current }

    /// Steps done (completed or skipped) / all steps, as on the 进行中 list.
    public var progress: (done: Int, total: Int) {
        let s = steps
        return (s.count { $0.state == .completed || $0.state == .skipped }, s.count)
    }

    /// "HH:mm" on the current step's day (else the first timed step's), "M/d HH:mm" on any other day; nil when the
    /// step has no time.
    /// `among`: `steps` already at hand (saves laying the run out again).
    public func timeText(_ step: Step, among steps: [Step]? = nil) -> String? {
        guard let time = step.time else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let all = steps ?? self.steps
        let day = (all.first { $0.state == .current } ?? all.first { $0.time != nil })?.time
        let clock = Self.format("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", time, cal)
        if let day, cal.isDate(time, inSameDayAs: day) { return clock }
        return Self.format("\(month: .defaultDigits)/\(day: .defaultDigits) ", time, cal) + clock
    }

    private static func format(_ format: Date.FormatString, _ d: Date, _ cal: Calendar) -> String {
        var style = Date.VerbatimFormatStyle(format: format, timeZone: cal.timeZone, calendar: cal)
        style.locale = Locale(identifier: "en_US_POSIX")
        return d.formatted(style)
    }

    // MARK: Loading

    public func load() async {
        notice = nil
        do {
            async let d = backend.run(runId)
            async let t = backend.runTree(runId)
            show(try await d, try await t)
        } catch {
            log.error("run failed: \(String(describing: error), privacy: .public)")
            notice = "加载失败"
        }
    }

    // MARK: Actions

    /// 完成 the current step.
    public func complete() async {
        guard let id = detail?.state.current?.task.id else { return }
        await change { try await $0.complete(id) }
    }

    /// 上一项: the step before the current one is not done again (a finished run reopens).
    public func previous() async {
        guard let id = detail?.state.previousTaskId else { return }
        await change { try await $0.reopen(id) }
    }

    /// 跳过 a step or a stage.
    public func skip(_ taskId: String) async {
        await change { try await $0.skip(taskId) }
    }

    /// 恢复 a skipped step or stage.
    public func unskip(_ taskId: String) async {
        await change { try await $0.unskip(taskId) }
    }

    /// Moves the run's start; every fixed time moves with it.
    public func retime(_ startsAt: Date) async {
        await change { [runId] in try await $0.updateRun(runId, name: nil, startsAt: startsAt, finished: nil) }
    }

    /// 结束 the run by hand.
    public func finish() async {
        await change { [runId] in try await $0.updateRun(runId, name: nil, startsAt: nil, finished: true) }
    }

    /// One write, then the tree again (states and times changed with it). A refused write keeps what is shown; a
    /// write that went through shows at once, even if the tree then fails to load.
    private func change(_ write: @escaping (any TaktBackend) async throws -> RunDetail) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        let d: RunDetail
        do {
            d = try await write(backend)
        } catch {
            log.error("run change failed: \(String(describing: error), privacy: .public)")
            notice = "保存失败"
            return
        }
        detail = d
        do {
            let t = try await backend.runTree(runId)
            tree = t
        } catch {
            log.error("run tree failed: \(String(describing: error), privacy: .public)")
            notice = "加载失败"
        }
    }

    private func show(_ d: RunDetail, _ t: ProjectTree) {
        detail = d
        tree = t
    }

    // MARK: Derived

    /// Leaves of `tree` in run order, with their states and times.
    static func steps(_ tree: ProjectTree, current: String?, travel: TravelTimes) -> [Step] {
        guard let root = tree.tasks.first(where: { $0.parentId == nil }) else { return [] }
        var kids: [String: [TreeTask]] = [:]
        for t in tree.tasks { if let p = t.parentId { kids[p, default: []].append(t) } }
        kids = kids.mapValues { $0.sorted { $0.position < $1.position } }

        // Skipped tasks take no time.
        func plan(_ t: TreeTask) -> PlanTask {
            PlanTask(
                id: t.id, lat: t.lat, lng: t.lng, durationMinutes: t.durationMinutes, startsAt: t.startsAt,
                children: (kids[t.id] ?? []).filter { !$0.skipped }.map(plan))
        }
        let slots = Schedule.make(plan(root)) { travel.minutes($0, $1) }

        var out: [Step] = []
        func walk(_ id: String, _ within: [String]) {
            for t in kids[id] ?? [] {
                if let below = kids[t.id], !below.isEmpty {
                    walk(t.id, within + [t.id])
                    continue
                }
                let state: StepState =
                    t.skipped ? .skipped : t.completed ? .completed : t.id == current ? .current : .upcoming
                out.append(Step(
                    id: t.id, name: t.name, place: t.place, state: state,
                    time: t.skipped ? nil : t.startsAt ?? slots[t.id]?.start, fixed: !t.skipped && t.startsAt != nil,
                    within: within))
            }
        }
        walk(root.id, [])
        return out
    }
}
