import Foundation

/// Mirrors packages/core/src/schedule.ts. Verified against packages/fixtures/data/schedule.json.
public struct Money: Hashable, Sendable {
    public var amount: Decimal
    public var currency: String
    public init(amount: Decimal, currency: String) {
        self.amount = amount
        self.currency = currency
    }
}

public struct PlanTask: Sendable {
    public var id: String
    public var lat: Double?
    public var lng: Double?
    public var durationMinutes: Int?
    public var startsAt: Date?
    public var cost: Money?
    /// execution order
    public var children: [PlanTask]
    public init(id: String, lat: Double? = nil, lng: Double? = nil, durationMinutes: Int? = nil,
                startsAt: Date? = nil, cost: Money? = nil, children: [PlanTask] = []) {
        self.id = id
        self.lat = lat
        self.lng = lng
        self.durationMinutes = durationMinutes
        self.startsAt = startsAt
        self.cost = cost
        self.children = children
    }
}

public struct Travel: Hashable, Sendable {
    public var minutes: Double
    public var estimated: Bool
    public init(minutes: Double, estimated: Bool) {
        self.minutes = minutes
        self.estimated = estimated
    }
}

public struct Slot: Hashable, Sendable {
    /// nil when no anchor above or before it
    public var start: Date?
    public var end: Date?
    /// own (leaf) or derived (parent); nil = unknown
    public var durationMinutes: Double?
    /// travel inserted right before this task (0 when none)
    public var travelBeforeMinutes: Double
    public var travelEstimated: Bool
    /// > 0 when the chain arrives after this task's fixed startsAt
    public var lateMinutes: Double?
    /// some task before it in the chain has no duration
    public var approximate: Bool
    public init(start: Date?, end: Date?, durationMinutes: Double?, travelBeforeMinutes: Double,
                travelEstimated: Bool, lateMinutes: Double?, approximate: Bool) {
        self.start = start
        self.end = end
        self.durationMinutes = durationMinutes
        self.travelBeforeMinutes = travelBeforeMinutes
        self.travelEstimated = travelEstimated
        self.lateMinutes = lateMinutes
        self.approximate = approximate
    }
}

public enum Schedule {
    private static func own(_ t: PlanTask) -> GeoPoint? {
        if let lat = t.lat, let lng = t.lng { return GeoPoint(lat: lat, lng: lng) }
        return nil
    }

    /// First located descendant, else its own place.
    public static func entryPoint(_ t: PlanTask) -> GeoPoint? {
        for c in t.children {
            if let p = entryPoint(c) { return p }
        }
        return own(t)
    }

    /// Last located descendant, else its own place.
    public static func exitPoint(_ t: PlanTask) -> GeoPoint? {
        for c in t.children.reversed() {
            if let p = exitPoint(c) { return p }
        }
        return own(t)
    }

    private struct Level {
        var durationMinutes: Double?
        var unknown: Bool
    }

    /// Pure: lays the tree out from `root.startsAt`, inserting `travel` between located tasks.
    public static func make(_ root: PlanTask, travel: (GeoPoint, GeoPoint) -> Travel) -> [String: Slot] {
        var slots: [String: Slot] = [:]

        // Times are seconds since 1970; converted to Date only when stored.
        func date(_ s: Double?) -> Date? { s.map { Date(timeIntervalSince1970: $0) } }

        func level(_ parent: PlanTask, start: Double?, approximate: Bool) -> Level {
            var cursor = start
            var lastPoint = entryPoint(parent)
            var sum = 0.0
            var known = false
            var unknown = false
            var first: (start: Double?, end: Double?)?
            var last: (start: Double?, end: Double?)?

            for c in parent.children {
                let entry = entryPoint(c)
                var travelMinutes = 0.0
                var estimated = false
                if let entry, let lp = lastPoint, entry != lp {
                    let t = travel(lp, entry)
                    travelMinutes = t.minutes
                    estimated = t.estimated
                }
                if let cur = cursor { cursor = cur + travelMinutes * 60 }
                sum += travelMinutes

                var begin = cursor
                var late: Double?
                if let startsAt = c.startsAt {
                    let fixed = startsAt.timeIntervalSince1970
                    if let cur = cursor, cur > fixed { late = (cur - fixed) / 60 }
                    begin = fixed
                }

                let approx = approximate || unknown
                let duration: Double?
                let inner: Bool
                if !c.children.isEmpty {
                    let sub = level(c, start: begin, approximate: approx)
                    duration = sub.durationMinutes
                    inner = sub.unknown
                } else {
                    duration = c.durationMinutes.map(Double.init)
                    inner = duration == nil
                }
                if duration != nil { known = true }
                if inner { unknown = true }

                let end = begin.map { $0 + (duration ?? 0) * 60 }
                slots[c.id] = Slot(start: date(begin), end: date(end), durationMinutes: duration,
                                   travelBeforeMinutes: travelMinutes, travelEstimated: estimated,
                                   lateMinutes: late, approximate: approx)
                if first == nil { first = (begin, end) }
                last = (begin, end)
                sum += duration ?? 0
                cursor = end
                lastPoint = exitPoint(c) ?? lastPoint
            }

            guard let first, let last, known else { return Level(durationMinutes: nil, unknown: true) }
            if let s = first.start, let e = last.end {
                return Level(durationMinutes: (e - s) / 60, unknown: unknown)
            }
            return Level(durationMinutes: sum, unknown: unknown)
        }

        let start = root.startsAt?.timeIntervalSince1970
        let duration: Double? = root.children.isEmpty
            ? root.durationMinutes.map(Double.init)
            : level(root, start: start, approximate: false).durationMinutes
        slots[root.id] = Slot(start: date(start), end: date(start.map { $0 + (duration ?? 0) * 60 }),
                              durationMinutes: duration, travelBeforeMinutes: 0, travelEstimated: false,
                              lateMinutes: nil, approximate: false)
        return slots
    }
}
