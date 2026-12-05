import Foundation
import Testing
import TaktAPI
@testable import TaktUI

private func status(_ e: Error) -> (Int, String)? {
    if case BackendError.api(let s, let c, _) = e { return (s, c) }
    return nil
}

private func expectError(_ s: Int, _ code: String, _ op: () async throws -> Void) async {
    do {
        try await op()
        Issue.record("expected \(s) \(code)")
    } catch {
        #expect(status(error)?.0 == s && status(error)?.1 == code, "\(error)")
    }
}

/// Project with 大阪 (2 children: a, b) and 东京 (empty).
private func tree() async throws -> (b: InMemoryBackend, root: String, osaka: String, tokyo: String, a: String, c: String) {
    let b = InMemoryBackend()
    let p = try await b.createProject(name: "日本")
    let osaka = await b.add(parent: p.rootTaskId, name: "大阪")
    let tokyo = await b.add(parent: p.rootTaskId, name: "东京")
    let a = await b.add(parent: osaka, name: "大阪城")
    let c = await b.add(parent: osaka, name: "道顿堀")
    return (b, p.rootTaskId, osaka, tokyo, a, c)
}

/// The same tree, started as a run: every id is the run's copy (`root` = the run root).
private func runTree() async throws
    -> (b: InMemoryBackend, run: Run, root: String, osaka: String, tokyo: String, a: String, c: String) {
    let t = try await tree()
    let p = try await t.b.projects()[0]
    let run = try await t.b.startRun(p.id, startsAt: Date().addingTimeInterval(3600), name: nil)
    func copy(_ id: String) async throws -> String { try #require(await t.b.copyOf(id, in: run.id)) }
    return (t.b, run, run.rootTaskId, try await copy(t.osaka), try await copy(t.tokyo), try await copy(t.a),
            try await copy(t.c))
}

@Suite struct InMemoryBackendTests {
    @Test func moveIntoAndBack() async throws {
        let t = try await tree()
        let before = try await t.b.level(t.tokyo).version
        let r = try await t.b.moveTask(t.a, to: t.tokyo, before: nil)
        #expect(r.from.task.id == t.osaka && r.from.children.map(\.id) == [t.c])
        #expect(r.to.task.id == t.tokyo && r.to.children.map(\.id) == [t.a])
        #expect(r.to.version > before)
        #expect(r.from.version == (try await t.b.level(t.osaka).version))
        // And back, before the remaining sibling.
        let back = try await t.b.moveTask(t.a, to: t.osaka, before: t.c)
        #expect(back.to.children.map(\.id) == [t.a, t.c])
        #expect(back.from.children.isEmpty)
    }

    @Test func moveWithinSameParentIsOneLevel() async throws {
        let t = try await tree()
        let v = try await t.b.level(t.osaka).version
        let r = try await t.b.moveTask(t.c, to: t.osaka, before: t.a)
        #expect(r.from.children.map(\.id) == [t.c, t.a] && r.to.children.map(\.id) == [t.c, t.a])
        #expect(r.to.version > v)
    }

    @Test func moveIntoDescendantThrows() async throws {
        let t = try await tree()
        await expectError(400, "move_into_self") { _ = try await t.b.moveTask(t.osaka, to: t.a, before: nil) }
        await expectError(400, "move_into_self") { _ = try await t.b.moveTask(t.osaka, to: t.osaka, before: nil) }
    }

    @Test func moveErrors() async throws {
        let t = try await tree()
        await expectError(400, "root_task") { _ = try await t.b.moveTask(t.root, to: t.osaka, before: nil) }
        await expectError(404, "not_found") { _ = try await t.b.moveTask("nope", to: t.osaka, before: nil) }
        await expectError(404, "not_found") { _ = try await t.b.moveTask(t.a, to: "nope", before: nil) }
        await expectError(400, "bad_before") { _ = try await t.b.moveTask(t.a, to: t.tokyo, before: t.c) }
        let other = try await t.b.createProject(name: "别的")
        await expectError(400, "cross_tree") { _ = try await t.b.moveTask(t.a, to: other.rootTaskId, before: nil) }
    }

    @Test func importBefore() async throws {
        let b = InMemoryBackend()
        let p = try await b.createProject(name: "京都")
        let x = await b.add(parent: p.rootTaskId, name: "甲")
        let y = await b.add(parent: p.rootTaskId, name: "乙")
        let noteId = "11111111-1111-4111-8111-111111111111"
        _ = try await b.createNote(id: noteId, title: nil, locale: "zh-CN", createdAt: Date())
        _ = try await b.updateNote(
            noteId, title: nil, durationMs: nil,
            transcript: [TranscriptLine(startMs: 0, endMs: 1000, text: "去伏见稻荷", speaker: "1")], speakers: nil)
        let draft = try await b.extract(note: noteId)
        let chain = draft.extraction.chains[0]
        let pick = ImportPick(chainId: chain.id, stepIds: chain.steps.map(\.id), places: [:])
        let r = try await b.importNote(noteId, parent: p.rootTaskId, picks: [pick], before: y)
        let ids = r.level.children.map(\.id)
        #expect(ids.count == 3 && ids[0] == x && ids[2] == y)
        #expect(r.level.children[1].name == "去伏见稻荷")

        await expectError(400, "bad_before") {
            _ = try await b.importNote(noteId, parent: p.rootTaskId, picks: [], before: "nope")
        }
    }

    @Test func searchGroups() async throws {
        let b = await InMemoryBackend.sample()
        let r = try await b.search("京都")
        #expect(r.projects.isEmpty && r.tasks.isEmpty)
        #expect(r.notes.count == 3)  // title + the 2 matching lines
        #expect(r.notes[0].lineIndex == nil && r.notes[0].title == "京都讨论")
        #expect(r.notes.dropFirst().allSatisfy { $0.lineIndex != nil && $0.startMs != nil })

        let up = try await b.search("teamlab")
        #expect(up.tasks.map(\.name) == ["teamLab Planets"])
        #expect(up.tasks[0].path == ["日本旅行", "东京"])
        #expect(up.tasks[0].parentTaskId.isEmpty == false)

        let proj = try await b.search("日本")
        #expect(proj.projects.map(\.name) == ["日本旅行"])
        #expect(try await b.search("zzzz").tasks.isEmpty)
    }

    @Test func watchRules() async throws {
        let t = try await runTree()
        await expectError(409, "root_task") { _ = try await t.b.putWatch(t.root, lead: ._1d, keywords: []) }
        await expectError(409, "no_starts_at") { _ = try await t.b.putWatch(t.osaka, lead: ._1d, keywords: []) }
        _ = try await t.b.updateTask(t.osaka, UpdateTaskBody(startsAt: Date().addingTimeInterval(86_400)))
        let tooMany = (1...11).map { "k\($0)" }
        await expectError(400, "validation") { _ = try await t.b.putWatch(t.osaka, lead: ._1d, keywords: tooMany) }
        await expectError(400, "validation") { _ = try await t.b.putWatch(t.osaka, lead: ._1d, keywords: ["  "]) }
        await expectError(400, "validation") {
            _ = try await t.b.putWatch(t.osaka, lead: ._1d, keywords: [String(repeating: "a", count: 41)])
        }
        await expectError(404, "not_found") { _ = try await t.b.watch("nope") }
        let v = try await t.b.putWatch(t.osaka, lead: ._1d, keywords: [" 大阪 ", "大阪", "天气"])
        #expect(v.watch?.keywords == ["大阪", "天气"])
        #expect(v.watch?.active == true && v.watch?.items.isEmpty == true)
        // The 1h window has not opened yet: watching, not active.
        let early = try await t.b.putWatch(t.osaka, lead: ._1h, keywords: ["大阪"])
        #expect(early.watch?.active == false && early.watch?.nextCheckAt != nil)
    }

    @Test func watchPresets() async throws {
        let t = try await tree()
        #expect(try await t.b.watch(t.osaka).presetKeywords.isEmpty)
        let b = InMemoryBackend()
        let p = try await b.createProject(name: "p")
        let x = await b.add(parent: p.rootTaskId, name: "x")
        let y = await b.add(parent: x, name: "y", place: "梅田")
        await b.add(parent: y, name: "z", place: "难波")
        await b.add(parent: x, name: "w", place: "梅田")
        #expect(try await b.watch(x).presetKeywords == ["梅田", "难波", "天气"])
    }

    @Test func watchRejectsAPastStart() async throws {
        let t = try await runTree()
        _ = try await t.b.updateTask(t.osaka, UpdateTaskBody(startsAt: Date().addingTimeInterval(-60)))
        await expectError(409, "no_starts_at") { _ = try await t.b.putWatch(t.osaka, lead: ._1d, keywords: []) }
    }

    @Test func watchBadges() async throws {
        let t = try await runTree()
        _ = try await t.b.updateTask(t.a, UpdateTaskBody(startsAt: Date().addingTimeInterval(86_400)))
        _ = try await t.b.putWatch(t.a, lead: ._1d, keywords: ["大阪城"])
        #expect(try await t.b.level(t.osaka).children.first?.watch == WatchBadge(newCount: 0, paused: false))
        #expect(try await t.b.projects()[0].watchNews == false)
        await t.b.addWatchItem(taskId: t.a, keyword: "大阪城", summary: "闭馆", url: "https://example.com", source: "example.com")
        #expect(try await t.b.level(t.osaka).children.first?.watch?.newCount == 1)
        let top = try await t.b.level(t.root).children
        #expect(top.first { $0.id == t.osaka }?.watchBelow == true)
        #expect(top.first { $0.id == t.tokyo }?.watchBelow == false)
        #expect(try await t.b.projects()[0].watchNews == true)
        #expect(try await t.b.runTree(t.run.id).tasks.first { $0.id == t.osaka }?.watchBelow == true)
        #expect(try await t.b.runs(t.run.projectId).active.first?.watchNews == true)
        // A finished run collects nothing more: no news dot on it (the server's rule).
        _ = try await t.b.updateRun(t.run.id, name: nil, startsAt: nil, finished: true)
        #expect(try await t.b.runs(t.run.projectId).finished.first?.watchNews == false)
        _ = try await t.b.updateRun(t.run.id, name: nil, startsAt: nil, finished: false)
        let seen = try await t.b.seenWatch(t.a)
        #expect(seen.watch?.items.map(\.isNew) == [false])
        #expect(try await t.b.level(t.osaka).children.first?.watch?.newCount == 0)
        #expect(try await t.b.projects()[0].watchNews == false)
        #expect(try await t.b.deleteWatch(t.a).watch == nil)
        #expect(try await t.b.level(t.osaka).children.first?.watch == nil)
    }

    // MARK: Runs

    @Test func startCopiesTheTree() async throws {
        let t = try await tree()
        let p = try await t.b.projects()[0]
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let run = try await t.b.startRun(p.id, startsAt: at, name: nil)
        #expect(run.projectId == p.id && run.startsAt == at && run.finishedAt == nil)
        #expect(run.name == "日本 \(Self.monthDay(at, p.timeZone))")
        #expect(run.done == 0 && run.total == 3)
        let template = try await t.b.tree(p.id)
        let copy = try await t.b.runTree(run.id)
        #expect(template.runId == nil && copy.runId == run.id)
        #expect(copy.tasks.map(\.name) == template.tasks.map(\.name))
        #expect(Set(copy.tasks.map(\.id)).isDisjoint(with: template.tasks.map(\.id)))
        #expect(copy.tasks[0].id == run.rootTaskId && copy.tasks[0].startsAt == at)
        #expect(copy.tasks.dropFirst().allSatisfy { $0.startsAt == nil })
        #expect(try await t.b.level(run.rootTaskId).runId == run.id)
        #expect(try await t.b.level(t.root).runId == nil)
        #expect(try await t.b.projects()[0].activeRuns == 1)
        let named = try await t.b.startRun(p.id, startsAt: at, name: "第二次")
        #expect(named.name == "第二次")
        #expect(try await t.b.runs(p.id).active.map(\.id) == [run.id, named.id])
    }

    @Test func emptyProjectCannotStart() async throws {
        let b = InMemoryBackend()
        let p = try await b.createProject(name: "空")
        await expectError(409, "empty_project") { _ = try await b.startRun(p.id, startsAt: Date(), name: nil) }
        await expectError(404, "not_found") { _ = try await b.startRun("nope", startsAt: Date(), name: nil) }
    }

    @Test func runsAreIndependent() async throws {
        let t = try await tree()
        let p = try await t.b.projects()[0]
        let a = try await t.b.startRun(p.id, startsAt: Date(), name: nil)
        let b = try await t.b.startRun(p.id, startsAt: Date(), name: nil)
        let templateBefore = try await t.b.tree(p.id)
        let bBefore = try await t.b.runTree(b.id)
        let osaka = try #require(await t.b.copyOf(t.osaka, in: a.id))
        let tokyo = try #require(await t.b.copyOf(t.tokyo, in: a.id))
        let castle = try #require(await t.b.copyOf(t.a, in: a.id))
        let top = try await t.b.level(a.rootTaskId)
        _ = try await t.b.reorder(a.rootTaskId, ids: [tokyo, osaka], version: top.version)
        _ = try await t.b.skip(castle)
        _ = try await t.b.updateTask(osaka, UpdateTaskBody(name: "大阪 2"))
        _ = try await t.b.createTask(in: tokyo, CreateTaskBody(name: "浅草寺"))
        #expect(try await t.b.tree(p.id) == templateBefore)
        #expect(try await t.b.runTree(b.id) == bBefore)
        // Template edits reach only later runs.
        _ = try await t.b.updateTask(t.osaka, UpdateTaskBody(name: "大阪府"))
        #expect(try await t.b.runTree(b.id).tasks.contains { $0.name == "大阪府" } == false)
        let c = try await t.b.startRun(p.id, startsAt: Date(), name: nil)
        #expect(try await t.b.runTree(c.id).tasks.contains { $0.name == "大阪府" })
        await expectError(400, "cross_tree") { _ = try await t.b.moveTask(castle, to: t.tokyo, before: nil) }
    }

    @Test func templateRejectsRunOnlyWrites() async throws {
        let t = try await tree()
        let pre = await t.b.add(parent: t.tokyo, name: "浅草寺", prerequisites: [("买票", .before)])
        let preId = try #require(try await t.b.level(t.tokyo).children.first { $0.id == pre }?.prerequisites.first?.id)
        let code = "template_only_in_run"
        await expectError(409, code) { _ = try await t.b.updateTask(t.a, UpdateTaskBody(startsAt: Date())) }
        await expectError(409, code) { _ = try await t.b.createTask(in: t.osaka, CreateTaskBody(name: "x", startsAt: Date())) }
        await expectError(409, code) { _ = try await t.b.complete(t.a) }
        await expectError(409, code) { _ = try await t.b.reopen(t.a) }
        await expectError(409, code) { _ = try await t.b.skip(t.a) }
        await expectError(409, code) { _ = try await t.b.unskip(t.a) }
        await expectError(409, code) { _ = try await t.b.setPrerequisite(preId, done: true) }
        await expectError(409, code) { _ = try await t.b.putWatch(t.a, lead: ._1d, keywords: []) }
        // A clear is a no-op on a template, as on the server.
        _ = try await t.b.updateTask(t.a, UpdateTaskBody(), clearing: [.startsAt])
    }

    @Test func completeAndSkipDriveTheCurrentStep() async throws {
        let t = try await runTree()
        let tokyoLeaf = try await t.b.createTask(in: t.tokyo, CreateTaskBody(name: "浅草寺")).id
        var d = try await t.b.run(t.run.id)
        #expect(d.state.current?.task.id == t.a && d.state.next?.step.task.id == t.c)
        #expect(d.state.current?.path.map(\.id) == [t.osaka])
        d = try await t.b.complete(t.a)
        #expect(d.state.current?.task.id == t.c && d.state.previousTaskId == t.a)
        #expect(d.state.next?.stage?.from?.id == t.osaka && d.state.next?.stage?.to?.id == t.tokyo)
        d = try await t.b.skip(t.c)
        #expect(d.state.current?.task.id == tokyoLeaf && d.state.total == 2 && d.state.index == 1)
        #expect(d.run.done == 2 && d.run.total == 3)
        #expect(try await t.b.level(t.osaka).children.allSatisfy { $0.completed || $0.skipped })
        #expect(try await t.b.level(t.run.rootTaskId).children.first { $0.id == t.osaka }?.completed == true)
        await expectError(409, "not_a_leaf") { _ = try await t.b.complete(t.osaka) }
        await expectError(409, "root_task") { _ = try await t.b.complete(t.run.rootTaskId) }
        // Skipping a stage skips everything below it.
        d = try await t.b.unskip(t.c)
        d = try await t.b.skip(t.osaka)
        #expect(try await t.b.level(t.osaka).children.allSatisfy(\.skipped))
        #expect(d.state.current?.task.id == tokyoLeaf)
    }

    @Test func autoFinishAndReopen() async throws {
        let t = try await runTree()
        let tokyoLeaf = try await t.b.createTask(in: t.tokyo, CreateTaskBody(name: "浅草寺")).id
        _ = try await t.b.complete(t.a)
        _ = try await t.b.skip(t.c)
        var d = try await t.b.complete(tokyoLeaf)
        #expect(d.run.finishedAt != nil && d.state.finished && d.state.current == nil)
        #expect(try await t.b.runs(t.run.projectId).finished.map(\.id) == [t.run.id])
        #expect(try await t.b.projects()[0].activeRuns == 0)
        d = try await t.b.reopen(tokyoLeaf)
        #expect(d.run.finishedAt == nil && d.state.current?.task.id == tokyoLeaf)
        _ = try await t.b.complete(tokyoLeaf)
        d = try await t.b.unskip(t.c)
        #expect(d.run.finishedAt == nil && d.state.current?.task.id == t.c)
    }

    @Test func finishedRunIsReadOnly() async throws {
        let t = try await runTree()
        _ = try await t.b.updateRun(t.run.id, name: nil, startsAt: nil, finished: true)
        let code = "run_finished"
        await expectError(409, code) { _ = try await t.b.createTask(in: t.tokyo, CreateTaskBody(name: "x")) }
        await expectError(409, code) { _ = try await t.b.updateTask(t.a, UpdateTaskBody(name: "x")) }
        let top = try await t.b.level(t.root)
        await expectError(409, code) { _ = try await t.b.reorder(t.root, ids: top.children.map(\.id).reversed(), version: top.version) }
        await expectError(409, code) { _ = try await t.b.moveTask(t.a, to: t.tokyo, before: nil) }
        await expectError(409, code) { _ = try await t.b.deleteTask(t.a) }
        // Progress can still change; finishing by hand is not undone by completing.
        var d = try await t.b.complete(t.a)
        #expect(d.run.finishedAt != nil)
        d = try await t.b.updateRun(t.run.id, name: nil, startsAt: nil, finished: false)
        #expect(d.run.finishedAt == nil)
        _ = try await t.b.createTask(in: t.tokyo, CreateTaskBody(name: "x"))
    }

    @Test func deleteOnlyAddedSteps() async throws {
        let t = try await runTree()
        await expectError(409, "template_step") { _ = try await t.b.deleteTask(t.a) }
        await expectError(409, "template_step") { _ = try await t.b.deleteTask(t.osaka) }
        let added = try await t.b.createTask(in: t.tokyo, CreateTaskBody(name: "临时")).id
        #expect(try await t.b.deleteTask(added).children.isEmpty)
        // Dropping the last open step finishes the run.
        let last = try await t.b.createTask(in: t.osaka, CreateTaskBody(name: "临时")).id
        _ = try await t.b.skip(t.tokyo)
        _ = try await t.b.complete(t.a)
        _ = try await t.b.complete(t.c)
        #expect(try await t.b.run(t.run.id).run.finishedAt == nil)
        _ = try await t.b.deleteTask(last)
        #expect(try await t.b.run(t.run.id).run.finishedAt != nil)
    }

    @Test func retimeShiftsFixedTimes() async throws {
        let t = try await runTree()
        let start = t.run.startsAt
        _ = try await t.b.updateTask(t.c, UpdateTaskBody(startsAt: start.addingTimeInterval(3 * 3600)))
        let d = try await t.b.updateRun(t.run.id, name: "改名", startsAt: start.addingTimeInterval(86_400), finished: nil)
        #expect(d.run.name == "改名" && d.run.startsAt == start.addingTimeInterval(86_400))
        let tasks = try await t.b.runTree(t.run.id).tasks
        #expect(tasks.first { $0.id == t.c }?.startsAt == start.addingTimeInterval(86_400 + 3 * 3600))
        #expect(tasks.first { $0.id == t.a }?.startsAt == nil)
        await expectError(400, "validation") { _ = try await t.b.updateRun(t.run.id, name: nil, startsAt: nil, finished: nil) }
    }

    @Test func retimeRefusesFinishedRun() async throws {
        let t = try await runTree()
        let later = t.run.startsAt.addingTimeInterval(86_400)
        _ = try await t.b.updateRun(t.run.id, name: nil, startsAt: nil, finished: true)
        await expectError(409, "run_finished") { _ = try await t.b.updateRun(t.run.id, name: nil, startsAt: later, finished: nil) }
        // Judged after the call's own finish / reopen; a refused call changes nothing.
        let d = try await t.b.updateRun(t.run.id, name: nil, startsAt: later, finished: false)
        #expect(d.run.finishedAt == nil && d.run.startsAt == later)
        await expectError(409, "run_finished") {
            _ = try await t.b.updateRun(t.run.id, name: "改", startsAt: t.run.startsAt, finished: true)
        }
        let after = try await t.b.run(t.run.id).run
        #expect(after.finishedAt == nil && after.startsAt == later && after.name == d.run.name)
    }

    @Test func deleteRunAndProject() async throws {
        let t = try await runTree()
        let p = try await t.b.projects()[0]
        let template = try await t.b.tree(p.id)
        try await t.b.deleteRun(t.run.id)
        await expectError(404, "not_found") { _ = try await t.b.run(t.run.id) }
        await expectError(404, "not_found") { _ = try await t.b.level(t.a) }
        #expect(try await t.b.tree(p.id).tasks == template.tasks)
        let again = try await t.b.startRun(p.id, startsAt: Date(), name: nil)
        try await t.b.deleteProject(p.id)
        await expectError(404, "not_found") { _ = try await t.b.run(again.id) }
        await expectError(404, "not_found") { _ = try await t.b.level(again.rootTaskId) }
    }

    static func monthDay(_ d: Date, _ tz: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tz)!
        let c = cal.dateComponents([.month, .day], from: d)
        return "\(c.month!)/\(c.day!)"
    }
}
