import Foundation
import Testing
@testable import TaktCore

private indirect enum J: Decodable {
    case null, bool(Bool), num(Double), str(String), arr([J]), obj([String: J])
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .num(n) }
        else if let s = try? c.decode(String.self) { self = .str(s) }
        else if let a = try? c.decode([J].self) { self = .arr(a) }
        else { self = .obj(try c.decode([String: J].self)) }
    }
}

private struct RawTask: Decodable {
    let id: String
    let lat: Double?
    let lng: Double?
    let durationMinutes: Int?
    let startsAt: String?
    let cost: RawMoney?
    let children: [RawTask]
}
private struct RawMoney: Decodable { let amount: String; let currency: String }
private struct RawRates: Decodable { let base: String; let date: String; let rates: [String: Double] }
private struct RawTravel: Decodable { let minutes: Double; let estimated: Bool }

private struct Fixture: Decodable {
    struct ScheduleCase: Decodable {
        let name: String
        let tree: RawTask
        let travel: [String: RawTravel]
        let expected: [String: [String: J]]
    }
    struct CostWant: Decodable { let amount: Double; let unconverted: [RawMoney] }
    struct CostCase: Decodable {
        let name: String
        let currency: String
        let rates: RawRates?
        let tree: RawTask
        let expected: [String: CostWant]
    }
    struct MinutesCase: Decodable { let min: Int; let text: String }
    struct MoneyCase: Decodable { let amount: Double; let currency: String; let home: String; let text: String }
    struct Format: Decodable { let minutes: [MinutesCase]; let money: [MoneyCase] }
    let schedule: [ScheduleCase]
    let cost: [CostCase]
    let format: Format

    static let shared: Fixture = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../../../packages/fixtures/data/schedule.json")
            .standardized
        return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }()
}

private func instant(_ s: String) -> Date {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: s)!
}

private func utc(_ d: Date?) -> String? {
    guard let d else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(identifier: "UTC")
    return f.string(from: d)
}

private func plan(_ r: RawTask) -> PlanTask {
    PlanTask(id: r.id, lat: r.lat, lng: r.lng, durationMinutes: r.durationMinutes,
             startsAt: r.startsAt.map(instant),
             cost: r.cost.map { Money(amount: Decimal(string: $0.amount)!, currency: $0.currency) },
             children: r.children.map(plan))
}

private func firstPlaceIds(_ t: PlanTask, into ids: inout [String: String]) {
    if let lat = t.lat, let lng = t.lng, ids["\(lat),\(lng)"] == nil { ids["\(lat),\(lng)"] = t.id }
    for c in t.children { firstPlaceIds(c, into: &ids) }
}

private func double(_ d: Decimal) -> Double { NSDecimalNumber(decimal: d).doubleValue }

@Test func scheduleMatchesTypeScript() {
    #expect(!Fixture.shared.schedule.isEmpty)
    for c in Fixture.shared.schedule {
        let tree = plan(c.tree)
        var ids: [String: String] = [:]
        firstPlaceIds(tree, into: &ids)
        let slots = Schedule.make(tree) { a, b in
            let x = ids["\(a.lat),\(a.lng)"]!, y = ids["\(b.lat),\(b.lng)"]!
            let t = c.travel["\(x)|\(y)"] ?? c.travel["\(y)|\(x)"]
            return t.map { Travel(minutes: $0.minutes, estimated: $0.estimated) } ?? Travel(minutes: 0, estimated: false)
        }
        for (id, want) in c.expected {
            guard let slot = slots[id] else { Issue.record("\(c.name): missing slot \(id)"); continue }
            let tag = "\(c.name)/\(id)"
            for (key, v) in want {
                switch key {
                case "start", "end":
                    let got = utc(key == "start" ? slot.start : slot.end)
                    switch v {
                    case .str(let s): #expect(got == s, "\(tag).\(key)")
                    default: #expect(got == nil, "\(tag).\(key)")
                    }
                case "durationMinutes", "lateMinutes":
                    let got = key == "lateMinutes" ? slot.lateMinutes : slot.durationMinutes
                    switch v {
                    case .num(let n): #expect(got != nil && abs(got! - n) < 1e-9, "\(tag).\(key)")
                    default: #expect(got == nil, "\(tag).\(key)")
                    }
                case "travelBeforeMinutes":
                    guard case .num(let n) = v else { Issue.record("\(tag).\(key) not a number"); continue }
                    #expect(abs(slot.travelBeforeMinutes - n) < 1e-9, "\(tag).\(key)")
                case "travelEstimated":
                    guard case .bool(let b) = v else { Issue.record("\(tag).\(key) not a bool"); continue }
                    #expect(slot.travelEstimated == b, "\(tag).\(key)")
                case "approximate":
                    guard case .bool(let b) = v else { Issue.record("\(tag).\(key) not a bool"); continue }
                    #expect(slot.approximate == b, "\(tag).\(key)")
                default:
                    Issue.record("\(tag): unknown key \(key)")
                }
            }
        }
    }
}

@Test func costMatchesTypeScript() {
    #expect(!Fixture.shared.cost.isEmpty)
    for c in Fixture.shared.cost {
        let rates = c.rates.map { Rates(base: $0.base, date: $0.date, rates: $0.rates) }
        let totals = MoneyMath.totals(plan(c.tree), currency: c.currency, rates: rates)
        for (id, want) in c.expected {
            guard let got = totals[id] else { Issue.record("\(c.name): missing \(id)"); continue }
            #expect(abs(double(got.amount) - want.amount) < 1e-9, "\(c.name)/\(id)")
            let wantMoney = want.unconverted.map { Money(amount: Decimal(string: $0.amount)!, currency: $0.currency) }
            #expect(got.unconverted == wantMoney, "\(c.name)/\(id)")
        }
    }
}

@Test func formatMatchesTypeScriptSchedule() {
    for c in Fixture.shared.format.minutes {
        #expect(MoneyMath.formatMinutes(c.min) == c.text, "\(c.min)")
    }
    for c in Fixture.shared.format.money {
        let amount = Decimal(string: "\(c.amount)")!
        #expect(MoneyMath.formatMoney(amount, c.currency, home: c.home) == c.text, "\(c.amount) \(c.currency)")
    }
    #expect(MoneyMath.formatMoney(-0.001, "USD", home: "USD") == "$0")
    #expect(MoneyMath.formatMoney(-1234.5, "USD", home: "CNY") == "-USD 1,234.50")
}
