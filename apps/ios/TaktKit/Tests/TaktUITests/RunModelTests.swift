import Foundation
import Testing
import TaktAPI
@testable import TaktUI

/// 日本: 大阪 (大阪城 at 34.6873,135.5262 for 60 min; 道顿堀 at 34.6687,135.5013) and 东京 (浅草寺).
/// Started as a run at `start`; returns the run and the copies' ids.
private func started(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) async throws
    -> (b: InMemoryBackend, run: Run, castle: String, dotonbori: String, asakusa: String) {
    let b = InMemoryBackend()
    let p = try await b.createProject(name: "日本")
    let osaka = await b.add(parent: p.rootTaskId, name: "大阪")
    let tokyo = await b.add(parent: p.rootTaskId, name: "东京")
    let castle = await b.add(parent: osaka, name: "大阪城", place: "大阪城公园", lat: 34.6873, lng: 135.5262, durationMinutes: 60)
    let dotonbori = await b.add(parent: osaka, name: "道顿堀", place: "难波", lat: 34.6687, lng: 135.5013)
    let asakusa = await b.add(parent: tokyo, name: "浅草寺", place: "浅草")
    let run = try await b.startRun(p.id, startsAt: start, name: nil)
    func copy(_ id: String) async throws -> String { try #require(await b.copyOf(id, in: run.id)) }
    return (b, run, try await copy(castle), try await copy(dotonbori), try await copy(asakusa))
}

@MainActor
@Suite struct RunModelTests {
    @Test func loadListsTheStepsInOrder() async throws {
        let t = try await started()
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        #expect(m.detail?.run.id == t.run.id)
        #expect(m.steps.map(\.name) == ["大阪城", "道顿堀", "浅草寺"])
        #expect(m.steps.map(\.state) == [.current, .upcoming, .upcoming])
        #expect(m.steps[0].place == "大阪城公园")
        // The first step starts with the run; the next one after its 60 minutes and the travel.
        #expect(m.steps[0].time == t.run.startsAt && m.steps[0].fixed == false)
        #expect(try #require(m.steps[1].time) > t.run.startsAt.addingTimeInterval(3600))
        #expect(m.current?.id == t.castle && m.next?.id == t.dotonbori)
        let km = try #require(m.leg?.km)
        #expect(km > 2 && km < 4)
        #expect(m.notice == nil && !m.isFinished)
    }

    @Test func completeAdvances() async throws {
        let t = try await started()
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        await m.complete()
        #expect(m.steps.map(\.state) == [.completed, .current, .upcoming])
        #expect(m.current?.id == t.dotonbori && m.detail?.state.previousTaskId == t.castle)
        #expect(m.leg?.km == nil) // 浅草寺 has no coordinates
        await m.skip(t.dotonbori)
        #expect(m.steps.map(\.state) == [.completed, .skipped, .current])
        #expect(m.steps[1].time == nil)
        await m.unskip(t.dotonbori)
        #expect(m.steps.map(\.state) == [.completed, .current, .upcoming])
    }

    @Test func previousReopensAFinishedRun() async throws {
        let t = try await started()
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        await m.complete()
        await m.complete()
        await m.complete()
        #expect(m.isFinished && m.current == nil)
        #expect(m.steps.allSatisfy { $0.state == .completed })
        await m.previous()
        #expect(!m.isFinished && m.current?.id == t.asakusa)
        await m.previous()
        #expect(m.current?.id == t.dotonbori)
        #expect(m.steps.map(\.state) == [.completed, .current, .upcoming])
    }

    @Test func retimeAndFinish() async throws {
        let t = try await started()
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        let later = t.run.startsAt.addingTimeInterval(86_400)
        await m.retime(later)
        #expect(m.detail?.run.startsAt == later && m.steps[0].time == later)
        await m.finish()
        #expect(m.isFinished && m.detail?.run.finishedAt != nil)
        // Steps keep their state; the run is just over, so nothing is current.
        #expect(m.steps.map(\.state) == [.upcoming, .upcoming, .upcoming])
        #expect(m.current == nil && m.next == nil)
    }

    @Test func fixedTimesAreMarked() async throws {
        let t = try await started()
        let fixed = t.run.startsAt.addingTimeInterval(5 * 3600)
        _ = try await t.b.updateTask(t.dotonbori, UpdateTaskBody(startsAt: fixed))
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        #expect(m.steps[1].time == fixed && m.steps[1].fixed)
    }

    @Test func failureLeavesTheStateAndSetsANotice() async throws {
        let t = try await started()
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        await t.b.failNextCall(with: BackendError.unexpected(status: 500), on: "complete")
        await m.complete()
        #expect(m.notice == "保存失败")
        #expect(m.current?.id == t.castle)
    }

    @Test func aFailedRefetchStillShowsTheWrite() async throws {
        let t = try await started()
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        await t.b.failNextCall(with: BackendError.unexpected(status: 500), on: "runTree")
        await m.complete()
        // The write went through: the run moved on, only the reload failed.
        #expect(m.detail?.state.current?.task.id == t.dotonbori)
        #expect(m.current?.id == t.dotonbori)
        #expect(m.notice == "加载失败")
    }

    @Test func timesShowTheDayOnlyOffTheCurrentDay() async throws {
        // 2027-01-15 08:00 Shanghai.
        let start = Date(timeIntervalSince1970: 1_799_971_200)
        let t = try await started(start: start)
        _ = try await t.b.updateTask(t.asakusa, UpdateTaskBody(startsAt: start.addingTimeInterval(86_400 + 3600)))
        let m = RunModel(runId: t.run.id, backend: t.b)
        await m.load()
        #expect(m.timeText(m.steps[0]) == "08:00")
        #expect(m.timeText(m.steps[2]) == "1/16 09:00")
        await m.skip(t.dotonbori)
        #expect(m.timeText(m.steps[1]) == nil)
    }
}
