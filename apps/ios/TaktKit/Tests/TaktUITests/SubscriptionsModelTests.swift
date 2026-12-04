import Foundation
import Testing
import TaktAPI
@testable import TaktUI

@MainActor
@Suite struct SubscriptionsModelTests {
    /// 日本 › 第 3 天 › 富士山 (in 2 days), 日本 › 成田 (in 5 days), 面试 › 二面 (in 1 day).
    private func fixture() async throws -> (InMemoryBackend, fuji: String, narita: String, interview: String) {
        let b = InMemoryBackend()
        let day: TimeInterval = 86_400
        let trip = try await b.createProject(name: "日本")
        let d3 = await b.add(parent: trip.rootTaskId, name: "第 3 天")
        let fuji = await b.add(parent: d3, name: "富士山", startsAt: Date().addingTimeInterval(2 * day))
        let narita = await b.add(parent: trip.rootTaskId, name: "成田", startsAt: Date().addingTimeInterval(5 * day))
        let job = try await b.createProject(name: "面试")
        let interview = await b.add(parent: job.rootTaskId, name: "二面", startsAt: Date().addingTimeInterval(day))
        for id in [fuji, narita, interview] { _ = try await b.putWatch(id, lead: ._1d, keywords: ["a"]) }
        return (b, fuji, narita, interview)
    }

    @Test func groupsByProjectInStartOrderWithPath() async throws {
        let (b, fuji, narita, interview) = try await fixture()
        let m = SubscriptionsModel(backend: b)
        await m.load()
        #expect(m.groups.map(\.name) == ["面试", "日本"])
        #expect(m.groups.map { $0.items.map(\.task.id) } == [[interview], [fuji, narita]])
        #expect(m.groups[1].items[0].path == ["第 3 天"])
        #expect(m.groups[1].items[1].path == [])
    }

    @Test func stopRemovesTheRowAndTheWatch() async throws {
        let (b, fuji, _, _) = try await fixture()
        let m = SubscriptionsModel(backend: b)
        await m.load()
        #expect(await m.stop(fuji))
        #expect(m.items?.contains { $0.task.id == fuji } == false)
        #expect(try await b.watch(fuji).watch == nil)
    }
}
