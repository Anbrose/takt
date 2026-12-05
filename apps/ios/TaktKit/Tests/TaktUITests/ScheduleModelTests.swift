import Foundation
import Testing
import TaktAPI
import TaktCore
@testable import TaktUI

/// Opens only when the test says so, so travel results land "later".
private actor Gate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private struct GatedProvider: TravelProvider {
    let gate: Gate
    let minutes: Double
    func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double? {
        await gate.wait()
        return minutes
    }
}

/// 2026-12-01T01:00:00Z = 10:00 in Tokyo, 09:00 in Shanghai.
private let nineShanghai = Date(timeIntervalSince1970: 1_796_086_800)

private struct Fixture {
    let backend: InMemoryBackend
    let project: Project
    /// Times live on runs: every id below is the run's copy.
    let run: Run
    let osaka: String
    /// 大阪城, 环球影城, 道顿堀, … (saved order)
    let spots: [String]
}

/// A run of the 日本旅行 sample with 大阪 anchored at 09:00 and 60-minute 大阪城 / 环球影城.
private func fixture() async throws -> Fixture {
    let b = await InMemoryBackend.sample()
    let project = try await b.projects()[0]
    let run = try await b.startRun(project.id, startsAt: nineShanghai.addingTimeInterval(-3600), name: nil)
    let osaka = try await b.level(run.rootTaskId).children[0].id
    let spots = try await b.level(osaka).children.map(\.id)
    _ = try await b.updateTask(osaka, UpdateTaskBody(startsAt: nineShanghai))
    _ = try await b.updateTask(spots[0], UpdateTaskBody(durationMinutes: 60))
    _ = try await b.updateTask(spots[1], UpdateTaskBody(durationMinutes: 60))
    return Fixture(backend: b, project: project, run: run, osaka: osaka, spots: spots)
}

@MainActor
private func straightLine() -> TravelTimes {
    TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil)
}

@MainActor
@Suite struct ScheduleModelTests {
    @Test func slotsFollowPreviewOrder() async throws {
        let f = try await fixture()
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await m.load()
        let (a, b) = (f.spots[0], f.spots[1])

        let saved = m.slots(level: f.osaka, order: f.spots)
        let aStart = try #require(saved[a]?.start)
        let bStart = try #require(saved[b]?.start)
        #expect(aStart == nineShanghai)
        #expect(bStart > aStart)

        var swapped = f.spots
        swapped.swapAt(0, 1)
        let preview = m.slots(level: f.osaka, order: swapped)
        #expect(preview[b]?.start == aStart)
        #expect(try #require(preview[a]?.start) > aStart)
        #expect(Set(preview.keys) == Set(f.spots)) // only this level's tasks
    }

    @Test func travelVersionRecomputes() async throws {
        let f = try await fixture()
        let gate = Gate()
        let travel = TravelTimes(provider: GatedProvider(gate: gate, minutes: 60), cacheURL: nil)
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: travel)
        await m.load()
        let b = f.spots[1]

        let before = try #require(m.slots(level: f.osaka, order: f.spots)[b])
        #expect(before.travelEstimated)
        #expect(before.travelBeforeMinutes > 0 && before.travelBeforeMinutes != 60)
        #expect(travel.version == 0)

        await gate.release()
        var after = before
        for _ in 0..<200 where after.travelBeforeMinutes != 60 {
            try await Task.sleep(for: .milliseconds(10))
            after = try #require(m.slots(level: f.osaka, order: f.spots)[b])
        }
        #expect(travel.version > 0)
        #expect(after.travelBeforeMinutes == 60)
        #expect(!after.travelEstimated)
    }

    @Test func displayFollowsProjectTimeZone() async throws {
        let f = try await fixture()
        let a = f.spots[0]

        let shanghai = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await shanghai.load()
        #expect(shanghai.timeZone.identifier == "Asia/Shanghai")
        let start = try #require(shanghai.slots(level: f.osaka, order: f.spots)[a]?.start)
        #expect(shanghai.timeText(start) == "09:00")

        _ = try await f.backend.updateProject(f.project.id, UpdateProjectBody(timeZone: "Asia/Tokyo"))
        let tokyo = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await tokyo.load() // the tree carries the updated project
        #expect(tokyo.timeZone.identifier == "Asia/Tokyo")
        #expect(tokyo.timeText(start) == "10:00")
    }

    @Test func emptyLevelShowsNothing() async throws {
        let b = InMemoryBackend()
        let p = try await b.createProject(name: "搬家")
        let m = ScheduleModel(project: p, backend: b, travel: straightLine())
        await m.load()
        #expect(m.slots(level: p.rootTaskId, order: []).isEmpty)
        let totals = m.totals(level: p.rootTaskId)
        #expect(totals.duration == nil)
        #expect(totals.cost == CostTotal(amount: 0, unconverted: []))
    }

    @Test func ratesFailureKeepsHomeCurrencyTotals() async throws {
        let f = try await fixture()
        _ = try await f.backend.updateTask(f.spots[0], UpdateTaskBody(cost: MoneyBody(amount: "100", currency: "CNY")))
        _ = try await f.backend.updateTask(f.spots[1], UpdateTaskBody(cost: MoneyBody(amount: "8000", currency: "JPY")))
        _ = try await f.backend.updateTask(f.spots[2], UpdateTaskBody(cost: MoneyBody(amount: "20.5", currency: "CNY")))

        await f.backend.failNextCall(with: BackendError.api(status: 503, code: "fx_unavailable", message: "x"), on: "rates")
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await m.load()
        #expect(m.rates == nil)
        let cost = m.totals(level: f.osaka).cost
        #expect(cost.amount == Decimal(string: "120.5"))
        #expect(cost.unconverted == [Money(amount: 8000, currency: "JPY")])

        await m.refresh() // rates come back → JPY converted at 20 per CNY
        #expect(m.rates?.rates["JPY"] == 20)
        #expect(m.totals(level: f.osaka).cost == CostTotal(amount: Decimal(string: "520.5")!, unconverted: []))
    }

    @Test func skippedTasksTakeNoTimeInARun() async throws {
        let f = try await fixture()
        _ = try await f.backend.skip(f.spots[0])
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await m.load()
        let slots = m.slots(level: f.osaka, order: f.spots)
        #expect(slots[f.spots[0]] == nil)
        #expect(slots[f.spots[1]]?.start == nineShanghai)
        #expect(m.meta(level: f.osaka, order: f.spots)[f.spots[0]] == nil)
    }

    @Test func rowsShowTimesInARunAndDurationAndCostInTheTemplate() async throws {
        let f = try await fixture()
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await m.load()
        let times = m.meta(level: f.osaka, order: f.spots)
        #expect(times[f.spots[0]] == "09:00")
        #expect(times[f.spots[1]]?.count == 5) // HH:mm

        let tpl = try await f.backend.level(f.project.rootTaskId).children[0].id
        let spots = try await f.backend.level(tpl).children.map(\.id)
        _ = try await f.backend.updateTask(spots[0], UpdateTaskBody(durationMinutes: 80, cost: MoneyBody(amount: "6200", currency: "CNY")))
        _ = try await f.backend.updateTask(spots[1], UpdateTaskBody(durationMinutes: 40))
        let t = ScheduleModel(project: f.project, backend: f.backend, travel: straightLine())
        await t.load()
        let meta = t.meta(level: tpl, order: spots)
        #expect(meta[spots[0]] == "1 小时 20 分 · ¥6,200")
        #expect(meta[spots[1]] == "40 分")
        #expect(meta[spots[2]] == nil)
        let total = t.totalsText(level: tpl)
        #expect(total.cost == "¥6,200")
        #expect(total.duration != nil)
    }

    @Test func refreshPicksUpEditsAndClears() async throws {
        let f = try await fixture()
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await m.load()
        #expect(m.slots(level: f.osaka, order: f.spots)[f.spots[0]]?.durationMinutes == 60)

        let cleared = try await f.backend.updateTask(f.spots[0], UpdateTaskBody(), clearing: [.durationMinutes])
        #expect(cleared.durationMinutes == nil)
        await m.refresh()
        #expect(m.slots(level: f.osaka, order: f.spots)[f.spots[0]]?.durationMinutes == nil)
    }
}

/// Rate-limited on the first request, then answers.
private actor ThrottledOnce: TravelProvider {
    var calls = 0
    func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double? {
        calls += 1
        if calls == 1 { throw TravelThrottled() }
        return 42
    }
}

private actor AlwaysThrottled: TravelProvider {
    var calls = 0
    func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double? {
        calls += 1
        throw TravelThrottled()
    }
}

@MainActor
@Suite struct TravelTimesTests {
    let a = GeoPoint(lat: 34.6873, lng: 135.5262)
    let b = GeoPoint(lat: 34.6654, lng: 135.4323)

    @Test func throttledPairPausesAndResolves() async throws {
        let provider = ThrottledOnce()
        let travel = TravelTimes(provider: provider, cacheURL: nil, throttlePause: .milliseconds(5))
        #expect(travel.minutes(a, b).estimated)
        for _ in 0..<200 where travel.version == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(travel.minutes(a, b) == Travel(minutes: 42, estimated: false))
        #expect(await provider.calls == 2)
    }

    @Test func throttlingGivesUpOnAPairAfterThreePauses() async throws {
        let provider = AlwaysThrottled()
        let travel = TravelTimes(provider: provider, cacheURL: nil, throttlePause: .milliseconds(1))
        _ = travel.minutes(a, b)
        for _ in 0..<200 where await provider.calls < 4 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await provider.calls == 4) // first try + 3 retries after pauses, then no more
        #expect(travel.minutes(a, b).estimated)
        try await Task.sleep(for: .milliseconds(20))
        #expect(await provider.calls == 4) // not queued again this launch
    }
}

@MainActor
@Suite struct ScheduleRefreshOrderTests {
    @Test func newerTreeWinsOverASlowOlderResponse() async throws {
        let f = try await fixture()
        let m = ScheduleModel(project: f.project, run: f.run, backend: f.backend, travel: straightLine())
        await m.load()

        await f.backend.delayNextCall(on: "runTree", by: .milliseconds(200))
        let slow = Task { await m.refresh() } // snapshots the 60-minute tree, answers late
        try await Task.sleep(for: .milliseconds(20))
        _ = try await f.backend.updateTask(f.spots[0], UpdateTaskBody(durationMinutes: 15))
        await m.refresh() // newer, answers at once
        await slow.value

        #expect(m.slots(level: f.osaka, order: f.spots)[f.spots[0]]?.durationMinutes == 15)
    }
}

@Suite struct InMemoryBackendPatchTests {
    @Test func clearsAndRefusesLikeTheServer() async throws {
        let f = try await fixture()
        let a = f.spots[0]
        _ = try await f.backend.updateTask(a, UpdateTaskBody(cost: MoneyBody(amount: "12.5", currency: "JPY"), startsAt: nineShanghai))
        let kept = try await f.backend.updateTask(a, UpdateTaskBody(name: "大阪城公园"))
        #expect(kept.cost?.amount == "12.5" && kept.startsAt == nineShanghai && kept.durationMinutes == 60)

        let cleared = try await f.backend.updateTask(a, UpdateTaskBody(place: ""), clearing: [.cost, .startsAt, .location])
        #expect(cleared.cost == nil && cleared.startsAt == nil && cleared.lat == nil && cleared.lng == nil)
        #expect(cleared.durationMinutes == 60 && cleared.name == "大阪城公园")

        await #expect(throws: BackendError.self) {
            _ = try await f.backend.updateTask(f.osaka, UpdateTaskBody(durationMinutes: 10)) // derived_duration
        }
        await #expect(throws: BackendError.self) {
            _ = try await f.backend.updateTask(f.run.rootTaskId, UpdateTaskBody(name: "x")) // root_task
        }
    }

    @Test func treeIsParentFirstAndIncludesTheRoot() async throws {
        let f = try await fixture()
        let tree = try await f.backend.runTree(f.run.id)
        #expect(tree.tasks.first?.id == f.run.rootTaskId && tree.tasks.first?.parentId == nil)
        let index = Dictionary(uniqueKeysWithValues: tree.tasks.enumerated().map { ($1.id, $0) })
        for t in tree.tasks { if let p = t.parentId { #expect(index[p]! < index[t.id]!) } }
        let osakaKids = tree.tasks.filter { $0.parentId == f.osaka }
        #expect(osakaKids.map(\.id) == f.spots)
        #expect(osakaKids.map(\.position) == Array(0..<f.spots.count))
    }

    @Test func ratesInvertForOtherBases() async throws {
        let b = InMemoryBackend()
        let cny = try await b.rates(base: "CNY")
        #expect(cny.rates.additionalProperties == ["CNY": 1, "JPY": 20, "USD": 0.14])
        let jpy = try await b.rates(base: "JPY")
        #expect(jpy.base == "JPY")
        #expect(jpy.rates.additionalProperties["JPY"] == 1)
        #expect(jpy.rates.additionalProperties["CNY"] == 1.0 / 20)
        #expect(jpy.rates.additionalProperties["USD"] == 0.14 / 20)
    }
}
