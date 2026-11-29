import Foundation
import Observation
import TaktAPI

/// One task's watch (关注): the lead time and keywords being edited, and what the server collected.
@MainActor
@Observable
public final class WatchModel {
    public static let maxKeywords = 10
    public static let maxKeywordLength = 40
    /// The lead a new watch starts with.
    public static let defaultLead: WatchLead = ._1d

    public let taskId: String
    private let backend: any TaktBackend

    /// nil until loaded. `view.watch` nil = not watching.
    public private(set) var view: WatchView?
    public var draftLead: WatchLead = WatchModel.defaultLead
    public var draftKeywords: [String] = []
    /// The task's start time as the form has it now (saved or not). Set it as the user edits 开始时间.
    public var startsAt: Date?
    /// The task has a start time, so a watch can be started (the server answers 409 no_starts_at otherwise).
    public var canEnable: Bool { startsAt != nil }
    /// Short, user-facing message for the last failure. Cleared on the next action.
    public var notice: String?
    /// The last failure as the server put it (e.g. code "no_starts_at", "watch_limit").
    public private(set) var error: BackendError?
    public private(set) var busy = false

    public init(backend: any TaktBackend, taskId: String, startsAt: Date?) {
        self.backend = backend
        self.taskId = taskId
        self.startsAt = startsAt
    }

    /// Collected news not seen yet.
    public var newCount: Int { view?.watch?.items.count(where: \.isNew) ?? 0 }

    public var isWatching: Bool { view?.watch != nil }

    /// The row badge as the level would now send it (nil = not watching).
    public var badge: WatchBadge? { view?.watch.map { WatchBadge(newCount: newCount, paused: $0.paused) } }

    public func load() async {
        notice = nil
        error = nil
        do {
            apply(try await backend.watch(taskId))
        } catch {
            fail(error, "加载失败")
        }
    }

    /// Starts the watch, or saves the edited lead and keywords.
    /// The caller must persist `startsAt` (updateTask) first; otherwise the server answers 409 no_starts_at.
    /// A rule error (400/404/409) puts the draft back to what is saved; a 5xx or transport failure keeps it
    /// so the user can retry.
    public func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        error = nil
        do {
            apply(try await backend.putWatch(taskId, lead: draftLead, keywords: draftKeywords))
        } catch {
            if case .api(let status, _, _)? = error as? BackendError, [400, 404, 409].contains(status) {
                resetDraft()
            }
            fail(error, "保存失败")
        }
    }

    /// Stops watching; the collected news is dropped.
    public func disable() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        error = nil
        do {
            apply(try await backend.deleteWatch(taskId))
        } catch {
            fail(error, "关闭失败")
        }
    }

    /// What 编辑任务's 保存 does with the watch.
    public enum Commit: Equatable, Sendable { case none, save, disable }

    /// - Not loaded: nothing (the switch can't be trusted, and a PUT would overwrite the saved keywords).
    /// - Switch off: stop an existing watch.
    /// - Switch on: save, unless there is no start time — then the watch is left alone and the server marks it
    ///   inactive (clearing 开始时间 must not delete the collected news).
    public static func commitAction(loaded: Bool, switchOn: Bool, canEnable: Bool, isWatching: Bool) -> Commit {
        guard loaded else { return .none }
        if !switchOn { return isWatching ? .disable : .none }
        return canEnable ? .save : .none
    }

    /// 保存 in 编辑任务, after the task itself was saved. Returns false when a watch call failed (`notice` says why).
    /// A stale `notice` from an earlier load doesn't count.
    @discardableResult
    public func commit(switchOn: Bool) async -> Bool {
        let action = Self.commitAction(
            loaded: view != nil, switchOn: switchOn, canEnable: canEnable, isWatching: isWatching)
        switch action {
        case .none: return true
        case .save: await save()
        case .disable: await disable()
        }
        return notice == nil
    }

    /// Marks the collected news as seen. Quiet on failure: the badge just stays.
    public func markSeen() async {
        guard newCount > 0 else { return }
        do {
            apply(try await backend.seenWatch(taskId), keepDraft: true)
        } catch {
            self.error = error as? BackendError
        }
    }

    /// Adds a trimmed keyword unless it is empty, too long, already there, or the list is full.
    public func addKeyword(_ s: String) {
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, k.count <= Self.maxKeywordLength, draftKeywords.count < Self.maxKeywords,
              !draftKeywords.contains(k) else { return }
        draftKeywords.append(k)
    }

    public func removeKeyword(_ s: String) {
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        draftKeywords.removeAll { $0 == k }
    }

    // MARK: Private

    private func apply(_ v: WatchView, keepDraft: Bool = false) {
        view = v
        if !keepDraft { resetDraft() }
    }

    /// The draft as saved: the watch's lead and keywords, or the defaults and presets when not watching.
    private func resetDraft() {
        guard let v = view else { return }
        draftLead = v.watch?.lead ?? Self.defaultLead
        draftKeywords = v.watch?.keywords ?? v.presetKeywords
    }

    private func fail(_ error: Error, _ fallback: String) {
        let e = error as? BackendError
        self.error = e
        notice = switch e?.code {
        case "no_starts_at": "未设开始时间"
        case "watch_limit": "已达上限"
        case "root_task": "无法关注"
        case "not_found": "已删除"
        default: fallback
        }
    }
}
