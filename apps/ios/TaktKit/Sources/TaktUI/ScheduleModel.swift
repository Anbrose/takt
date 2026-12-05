import Foundation
import Observation
import os
import TaktAPI
import TaktCore

private let log = Logger(subsystem: "dev.takt.app", category: "schedule")

/// Times and costs for one project's template or one of its runs: the whole tree laid out by `Schedule.make`, with transit legs
/// from the shared `TravelTimes`. Any level reads its slots, with a drag preview order swapped in.
@MainActor
@Observable
public final class ScheduleModel {
    public private(set) var project: Project
    /// The run whose tree is laid out; nil = the project template.
    public let run: Run?
    private let backend: any TaktBackend
    private let travel: TravelTimes

    public private(set) var tree: ProjectTree?
    /// nil when exchange rates are unavailable: only home-currency costs are summed.
    public private(set) var rates: Rates?
    /// Children by parent id, in saved order.
    private var children: [String: [TreeTask]] = [:]
    private var byId: [String: TreeTask] = [:]
    /// Bumped by each tree load; a response is dropped if a newer load started after it.
    @ObservationIgnored private var generation = 0

    public init(project: Project, run: Run? = nil, backend: any TaktBackend, travel: TravelTimes) {
        self.project = project
        self.run = run
        self.backend = backend
        self.travel = travel
    }

    public var timeZone: TimeZone { TimeZone(identifier: project.timeZone) ?? .current }

    /// "HH:mm" in the project's time zone.
    public func timeText(_ d: Date) -> String {
        var style = Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: timeZone, calendar: Calendar(identifier: .gregorian)
        )
        style.locale = Locale(identifier: "en_US_POSIX")
        return d.formatted(style)
    }

    // MARK: Loading

    /// Tree and rates. A rates failure leaves `rates` nil.
    public func load() async {
        await loadTree()
        await loadRates()
    }

    /// After create, update, delete or reorder. Rates are fetched again only if missing.
    public func refresh() async {
        await loadTree()
        if rates == nil { await loadRates() }
    }

    private func loadTree() async {
        generation += 1
        let mine = generation
        do {
            let t = if let run { try await backend.runTree(run.id) } else { try await backend.tree(project.id) }
            guard mine == generation else { return } // a newer load is (or was) on its way
            tree = t
            project = t.project
            byId = Dictionary(t.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var kids: [String: [TreeTask]] = [:]
            for task in t.tasks { if let p = task.parentId { kids[p, default: []].append(task) } }
            children = kids.mapValues { $0.sorted { $0.position < $1.position } }
        } catch {
            log.error("tree failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func loadRates() async {
        let currency = project.currency
        do {
            let r = try await backend.rates(base: currency)
            rates = Rates(base: r.base, date: r.date, rates: r.rates.additionalProperties)
        } catch {
            log.error("rates failed: \(String(describing: error), privacy: .public)")
            rates = nil
        }
    }

    // MARK: Derived

    /// Slots of `parentId`'s children with `order` as their order (the drag preview).
    public func slots(level parentId: String, order: [String]) -> [String: Slot] {
        guard let root = planTree(override: (parentId, order)) else { return [:] }
        let all = schedule(root)
        let ids = Set(children[parentId]?.map(\.id) ?? [])
        return all.filter { ids.contains($0.key) }
    }

    /// Duration and cost of the level itself, for the summary.
    public func totals(level parentId: String) -> (duration: Double?, cost: CostTotal) {
        let empty = CostTotal(amount: 0, unconverted: [])
        guard let root = planTree(override: nil) else { return (nil, empty) }
        let duration = schedule(root)[parentId]?.durationMinutes
        let cost = MoneyMath.totals(root, currency: project.currency, rates: rates)[parentId] ?? empty
        return (duration, cost)
    }

    /// The small line under each row's name: in a run its start time ("HH:mm"); in the template its duration and
    /// cost ("1 小时 20 分 · ¥6,200"). Rows with nothing to show (or skipped) are left out.
    public func meta(level parentId: String, order: [String]) -> [String: String] {
        guard let root = planTree(override: (parentId, order)) else { return [:] }
        let slots = schedule(root)
        let ids = children[parentId]?.map(\.id) ?? []
        var out: [String: String] = [:]
        if run != nil {
            for id in ids { if let start = slots[id]?.start { out[id] = timeText(start) } }
            return out
        }
        let costs = MoneyMath.totals(root, currency: project.currency, rates: rates)
        for id in ids {
            let parts = [slots[id]?.durationMinutes.map(durationText), costs[id].flatMap(costText)].compactMap { $0 }
            if !parts.isEmpty { out[id] = parts.joined(separator: " · ") }
        }
        return out
    }

    /// The level's total duration and cost as text (the template's footer); nil parts are unknown or zero.
    public func totalsText(level parentId: String) -> (duration: String?, cost: String?) {
        let t = totals(level: parentId)
        return (t.duration.map(durationText), costText(t.cost))
    }

    private func durationText(_ minutes: Double) -> String { MoneyMath.formatMinutes(Int(minutes.rounded())) }

    /// Home-currency sum, then anything that couldn't be converted; nil when there is no cost at all.
    private func costText(_ c: CostTotal) -> String? {
        let home = project.currency
        var parts: [String] = []
        if c.amount != 0 { parts.append(MoneyMath.formatMoney(c.amount, home, home: home)) }
        parts += c.unconverted.map { MoneyMath.formatMoney($0.amount, $0.currency, home: home) }
        return parts.isEmpty ? nil : parts.joined(separator: " + ")
    }

    private func schedule(_ root: PlanTask) -> [String: Slot] {
        _ = travel.version // so SwiftUI recomputes when real travel times land
        let travel = travel
        return Schedule.make(root) { travel.minutes($0, $1) }
    }

    /// The project as `PlanTask`s, with one parent's children reordered.
    private func planTree(override: (parent: String, order: [String])?) -> PlanTask? {
        guard tree != nil else { return nil }
        func build(_ id: String) -> PlanTask? {
            guard let t = byId[id] else { return nil }
            // A run's skipped tasks take no time (as on the timeline).
            var ids = children[id]?.filter { run == nil || !$0.skipped }.map(\.id) ?? []
            if let override, override.parent == id {
                // Preview order first; anything it doesn't know about keeps its saved place at the end.
                let known = Set(ids)
                let preview = override.order.filter { known.contains($0) }
                ids = preview + ids.filter { !preview.contains($0) }
            }
            return PlanTask(
                id: t.id, lat: t.lat, lng: t.lng, durationMinutes: t.durationMinutes, startsAt: t.startsAt,
                cost: t.cost.flatMap { c in Decimal(string: c.amount).map { Money(amount: $0, currency: c.currency) } },
                children: ids.compactMap(build)
            )
        }
        return build(run?.rootTaskId ?? project.rootTaskId)
    }
}
