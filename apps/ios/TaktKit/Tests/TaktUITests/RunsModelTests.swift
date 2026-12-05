import Foundation
import Testing
import TaktAPI
@testable import TaktUI

@MainActor
@Suite struct RunsModelTests {
    private func project() async throws -> (InMemoryBackend, Project) {
        let b = InMemoryBackend()
        let p = try await b.createProject(name: "日本")
        let osaka = await b.add(parent: p.rootTaskId, name: "大阪")
        await b.add(parent: osaka, name: "大阪城")
        return (b, p)
    }

    @Test func startAppearsInActive() async throws {
        let (b, p) = try await project()
        let m = RunsModel(projectId: p.id, backend: b)
        await m.load()
        #expect(m.active.isEmpty && m.finished.isEmpty)
        let late = try #require(await m.start(at: Date(timeIntervalSince1970: 1_900_000_000)))
        let early = try #require(await m.start(at: Date(timeIntervalSince1970: 1_800_000_000)))
        // By start, ascending.
        #expect(m.active.map(\.id) == [early.id, late.id])
        await m.load()
        #expect(m.active.map(\.id) == [early.id, late.id])
    }

    @Test func finishMovesToFinished() async throws {
        let (b, p) = try await project()
        let m = RunsModel(projectId: p.id, backend: b)
        await m.load()
        let run = try #require(await m.start(at: Date()))
        let r = RunModel(runId: run.id, backend: b)
        await r.load()
        await r.finish()
        await m.load()
        #expect(m.active.isEmpty && m.finished.map(\.id) == [run.id])
    }

    @Test func emptyProjectCannotStart() async throws {
        let b = InMemoryBackend()
        let p = try await b.createProject(name: "空")
        let m = RunsModel(projectId: p.id, backend: b)
        #expect(await m.start(at: Date()) == nil)
        #expect(m.error?.code == "empty_project" && m.notice != nil)
    }

    @Test func deleteIsOptimisticAndRollsBack() async throws {
        let (b, p) = try await project()
        let m = RunsModel(projectId: p.id, backend: b)
        let run = try #require(await m.start(at: Date()))
        await b.failNextCall(with: BackendError.unexpected(status: 500), on: "deleteRun")
        await m.delete(run.id)
        #expect(m.active.map(\.id) == [run.id] && m.notice == "删除失败")
        await m.delete(run.id)
        #expect(m.active.isEmpty)
        #expect(try await b.runs(p.id).active.isEmpty)
    }
}
