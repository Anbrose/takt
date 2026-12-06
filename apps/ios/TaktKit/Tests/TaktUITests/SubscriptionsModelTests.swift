import Foundation
import Testing
import TaktAPI
@testable import TaktUI

@MainActor
@Suite struct SubscriptionsModelTests {
    /// Runs (watches live only in runs) 日本 › 第 3 天 › 富士山 (in 2 days), 日本 › 成田 (in 5 days),
    /// 面试 › 二面 (in 1 day). Returns the run names too.
    private func fixture() async throws -> (
        InMemoryBackend, fuji: String, narita: String, interview: String, trip: String, job: String
    ) {
        let b = InMemoryBackend()
        let day: TimeInterval = 86_400
        /// A run of a new project `name` (one template step so it can start).
        func run(_ name: String) async throws -> Run {
            let p = try await b.createProject(name: name)
            _ = await b.add(parent: p.rootTaskId, name: "准备")
            return try await b.startRun(p.id, startsAt: Date(), name: nil)
        }
        let trip = try await run("日本")
        let d3 = await b.add(parent: trip.rootTaskId, name: "第 3 天")
        let fuji = await b.add(parent: d3, name: "富士山", startsAt: Date().addingTimeInterval(2 * day))
        let narita = await b.add(parent: trip.rootTaskId, name: "成田", startsAt: Date().addingTimeInterval(5 * day))
        let job = try await run("面试")
        let interview = await b.add(parent: job.rootTaskId, name: "二面", startsAt: Date().addingTimeInterval(day))
        for id in [fuji, narita, interview] { _ = try await b.putWatch(id, lead: ._1d, keywords: ["a"]) }
        return (b, fuji, narita, interview, trip.name, job.name)
    }

    @Test func groupsByRunInStartOrderWithPath() async throws {
        let (b, fuji, narita, interview, trip, job) = try await fixture()
        let m = SubscriptionsModel(backend: b)
        await m.load()
        #expect(m.groups.map(\.name) == [job, trip])
        #expect(m.groups.map { $0.items.map(\.task.id) } == [[interview], [fuji, narita]])
        #expect(m.groups[1].items[0].path == ["第 3 天"])
        #expect(m.groups[1].items[1].path == [])
    }

    @Test func stopRemovesTheRowAndTheWatch() async throws {
        let (b, fuji, _, _, _, _) = try await fixture()
        let m = SubscriptionsModel(backend: b)
        await m.load()
        #expect(await m.stop(fuji))
        #expect(m.items?.contains { $0.task.id == fuji } == false)
        #expect(try await b.watch(fuji).watch == nil)
    }

    @Test func aFinishedRunsWatchesAreEnded() async throws {
        let (b, _, _, interview, trip, _) = try await fixture()
        let job = try #require(try await b.watches().first { $0.task.id == interview }?.runId)
        _ = try await b.updateRun(job, name: nil, startsAt: nil, finished: true)
        let m = SubscriptionsModel(backend: b)
        await m.load()
        #expect(m.groups.map(\.name) == [trip, "已开始"])
        #expect(m.groups[1].items.map(\.task.id) == [interview])
    }
}
