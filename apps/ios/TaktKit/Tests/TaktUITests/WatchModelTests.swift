import Foundation
import Testing
import TaktAPI
@testable import TaktUI

/// 大阪 (place 大阪府) with 大阪城 (大阪城公园), 道顿堀 (大阪城公园 again) and 海游馆 (no place), started as a run
/// (watches live on run tasks); `osaka` is the run's copy. `startsAt` nil = no start time on 大阪.
private func fixture(startsAt: Date? = Date().addingTimeInterval(3 * 86_400)) async throws
    -> (b: InMemoryBackend, osaka: String) {
    let b = InMemoryBackend()
    let p = try await b.createProject(name: "日本")
    let osaka = await b.add(parent: p.rootTaskId, name: "大阪", place: "大阪府")
    await b.add(parent: osaka, name: "大阪城", place: "大阪城公园")
    await b.add(parent: osaka, name: "道顿堀", place: " 大阪城公园 ")
    await b.add(parent: osaka, name: "海游馆")
    let run = try await b.startRun(p.id, startsAt: Date(), name: nil)
    let copy = try #require(await b.copyOf(osaka, in: run.id))
    if let startsAt { _ = try await b.updateTask(copy, UpdateTaskBody(startsAt: startsAt)) }
    return (b, copy)
}

@MainActor
private func loaded(startsAt: Date? = Date().addingTimeInterval(3 * 86_400)) async throws
    -> (WatchModel, InMemoryBackend, String) {
    let (b, osaka) = try await fixture(startsAt: startsAt)
    let m = WatchModel(backend: b, taskId: osaka, startsAt: startsAt)
    await m.load()
    return (m, b, osaka)
}

@MainActor
@Suite struct WatchModelTests {
    @Test func loadWithoutWatchDraftsThePresets() async throws {
        let (m, _, _) = try await loaded()
        #expect(m.view?.watch == nil)
        #expect(m.view?.presetKeywords == ["大阪府", "大阪城公园", "天气"])
        #expect(m.draftKeywords == ["大阪府", "大阪城公园", "天气"])
        #expect(m.canEnable)
        #expect(m.notice == nil)
    }

    @Test func noStartTimeCannotEnable() async throws {
        let (m, _, _) = try await loaded(startsAt: nil)
        #expect(!m.canEnable)
    }

    @Test func saveWithoutStartsAtSurfacesTheErrorAndKeepsTheView() async throws {
        let (m, _, _) = try await loaded(startsAt: nil)
        let before = m.view
        m.addKeyword("大阪")
        await m.save()
        #expect(m.view == before)
        #expect(m.error?.code == "no_starts_at")
        #expect(m.notice != nil)
        #expect(!m.canEnable)
        // Every failure keeps what the user typed in the open sheet.
        #expect(m.draftKeywords == ["大阪府", "大阪城公园", "天气", "大阪"])
    }

    @Test func settingStartsAtUnlocksWithoutABackendCall() async throws {
        let (m, b, _) = try await loaded(startsAt: nil)
        let calls = await b.calls.count
        #expect(!m.canEnable)
        m.startsAt = Date().addingTimeInterval(86_400)
        #expect(m.canEnable)
        m.startsAt = nil
        #expect(!m.canEnable)
        #expect(await b.calls.count == calls)
    }

    @Test func saveStartsTheWatch() async throws {
        let (m, b, osaka) = try await loaded()
        m.draftLead = ._1m
        m.removeKeyword("天气")
        await m.save()
        #expect(m.notice == nil)
        #expect(m.view?.watch?.lead == ._1m)
        #expect(m.view?.watch?.keywords == ["大阪府", "大阪城公园"])
        // Three days out, inside the 1m window: active.
        #expect(m.view?.watch?.active == true)
        #expect(try await b.watch(osaka).watch?.keywords == ["大阪府", "大阪城公园"])
        // A reload drafts what is saved, not the presets.
        let again = WatchModel(backend: b, taskId: osaka, startsAt: m.startsAt)
        await again.load()
        #expect(again.draftKeywords == ["大阪府", "大阪城公园"])
        #expect(again.draftLead == ._1m)
    }

    @Test func addKeywordTrimsAndDedupes() async throws {
        let (m, _, _) = try await loaded()
        m.draftKeywords = []
        m.addKeyword(" 大阪 ")
        m.addKeyword(" 大阪 ")
        m.addKeyword("大阪")
        m.addKeyword("   ")
        m.addKeyword(String(repeating: "长", count: 41))
        #expect(m.draftKeywords == ["大阪"])
        m.addKeyword(String(repeating: "长", count: 40))
        #expect(m.draftKeywords.count == 2)
    }

    @Test func eleventhKeywordIsIgnored() async throws {
        let (m, _, _) = try await loaded()
        m.draftKeywords = []
        for i in 1...11 { m.addKeyword("k\(i)") }
        #expect(m.draftKeywords == (1...10).map { "k\($0)" })
        m.removeKeyword("k3")
        m.addKeyword("k11")
        #expect(m.draftKeywords.count == 10 && m.draftKeywords.last == "k11")
    }

    @Test func markSeenClearsNewCount() async throws {
        let (m, b, osaka) = try await loaded()
        await m.save()
        await b.addWatchItem(taskId: osaka, keyword: "大阪府", summary: "大阪地铁停运", url: "https://example.com/a", source: "example.com")
        await m.load()
        #expect(m.newCount == 1)
        #expect(m.view?.watch?.items.first?.isNew == true)
        await m.markSeen()
        #expect(m.newCount == 0)
        #expect(m.view?.watch?.items.allSatisfy { !$0.isNew } == true)
        let up = try #require(try await b.level(osaka).breadcrumb.dropLast().last)
        let parent = try await b.level(up.id)
        #expect(parent.children.first { $0.id == osaka }?.watch?.newCount == 0)
    }

    @Test func ruleErrorKeepsTheDraft() async throws {
        let (m, b, _) = try await loaded()
        m.draftLead = ._1m
        await m.save()
        m.draftLead = ._1h
        m.addKeyword("环球影城")
        await b.failNextCall(with: BackendError.api(status: 409, code: "watch_limit", message: "cap"), on: "putWatch")
        await m.save()
        #expect(m.notice == "已达上限")
        #expect(m.error?.code == "watch_limit")
        #expect(m.draftLead == ._1h)
        #expect(m.draftKeywords == ["大阪府", "大阪城公园", "天气", "环球影城"])
        #expect(m.view?.watch?.lead == ._1m)
    }

    @Test func serverOrTransportFailureKeepsTheDraft() async throws {
        let (m, b, _) = try await loaded()
        m.draftLead = ._1m
        await m.save()
        m.draftLead = ._1h
        m.addKeyword("环球影城")
        await b.failNextCall(with: BackendError.unexpected(status: 500), on: "putWatch")
        await m.save()
        #expect(m.notice == "保存失败")
        #expect(m.draftLead == ._1h)
        #expect(m.draftKeywords == ["大阪府", "大阪城公园", "天气", "环球影城"])
        #expect(m.view?.watch?.lead == ._1m)
        await b.failNextCall(with: URLError(.notConnectedToInternet), on: "putWatch")
        await m.save()
        #expect(m.notice == "保存失败")
        #expect(m.draftKeywords.last == "环球影城")
        // Retrying saves what the user typed.
        await m.save()
        #expect(m.view?.watch?.keywords.last == "环球影城")
    }

    @Test func disableStopsTheWatch() async throws {
        let (m, b, osaka) = try await loaded()
        await m.save()
        m.draftKeywords = ["x"]
        await m.disable()
        #expect(m.view?.watch == nil)
        #expect(m.draftKeywords == ["大阪府", "大阪城公园", "天气"])
        #expect(try await b.watch(osaka).watch == nil)
    }

    @Test func loadFailureSurfaces() async throws {
        let (b, osaka) = try await fixture()
        await b.failNextCall(with: BackendError.unexpected(status: 500), on: "watch")
        let m = WatchModel(backend: b, taskId: osaka, startsAt: nil)
        await m.load()
        #expect(m.view == nil)
        #expect(m.notice != nil)
    }

    @Test func badgeFollowsTheWatch() async throws {
        let (m, b, osaka) = try await loaded()
        #expect(m.badge == nil)
        await m.save()
        #expect(m.badge == WatchBadge(newCount: 0, paused: false))
        await b.addWatchItem(taskId: osaka, keyword: "大阪府", summary: "s", url: "https://a.example/", source: "a.example")
        await m.load()
        #expect(m.badge?.newCount == 1)
        await m.markSeen()
        #expect(m.badge?.newCount == 0)
    }

    @Test func commitActionDecides() {
        typealias M = WatchModel
        #expect(M.commitAction(loaded: false, switchOn: true, canEnable: true, isWatching: true) == .none)
        #expect(M.commitAction(loaded: true, switchOn: false, canEnable: true, isWatching: true) == .disable)
        #expect(M.commitAction(loaded: true, switchOn: false, canEnable: false, isWatching: false) == .none)
        #expect(M.commitAction(loaded: true, switchOn: true, canEnable: true, isWatching: false) == .save)
        // Start time cleared: the watch stays (the server makes it inactive).
        #expect(M.commitAction(loaded: true, switchOn: true, canEnable: false, isWatching: true) == .none)
    }

    @Test func clearingTheStartTimeKeepsTheWatchAndItsNews() async throws {
        let (m, b, osaka) = try await loaded()
        await m.save()
        await b.addWatchItem(taskId: osaka, keyword: "大阪府", summary: "s", url: "https://a.example/", source: "a.example")
        _ = try await b.updateTask(osaka, UpdateTaskBody(), clearing: [.startsAt])
        m.startsAt = nil
        #expect(await m.commit(switchOn: true))
        #expect(await !b.calls.contains { $0.hasPrefix("deleteWatch") })
        #expect(try await b.watch(osaka).watch?.items.count == 1)
    }

    @Test func switchOffStopsTheWatch() async throws {
        let (m, b, osaka) = try await loaded()
        await m.save()
        #expect(await m.commit(switchOn: false))
        #expect(try await b.watch(osaka).watch == nil)
    }

    @Test func failedLoadMakesCommitANoOp() async throws {
        let (b, osaka) = try await fixture()
        _ = try await b.putWatch(osaka, lead: ._1m, keywords: ["自定"])
        await b.failNextCall(with: BackendError.unexpected(status: 500), on: "watch")
        let m = WatchModel(backend: b, taskId: osaka, startsAt: Date().addingTimeInterval(86_400))
        await m.load()
        #expect(m.notice != nil)
        let calls = await b.calls.count
        #expect(await m.commit(switchOn: true), "a stale load notice is not a save failure")
        #expect(await b.calls.count == calls, "no PUT over the saved keywords")
        #expect(try await b.watch(osaka).watch?.keywords == ["自定"])
    }

    @Test func commitReportsAFailedSave() async throws {
        let (m, b, _) = try await loaded()
        await b.failNextCall(with: URLError(.notConnectedToInternet), on: "putWatch")
        #expect(await !m.commit(switchOn: true))
        #expect(m.notice == "保存失败")
    }
}
