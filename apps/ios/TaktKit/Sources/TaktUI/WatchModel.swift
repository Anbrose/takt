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
    /// The task has a start time, so a watch can be started (the server answers 409 no_starts_at otherwise).
    public private(set) var canEnable = false
    /// Short, user-facing message for the last failure. Cleared on the next action.
    public var notice: String?
    /// The last failure as the server put it (e.g. code "no_starts_at", "watch_limit").
    public private(set) var error: BackendError?
    public private(set) var busy = false

    public init(backend: any TaktBackend, taskId: String) {
        self.backend = backend
        self.taskId = taskId
    }

    /// Collected news not seen yet.
    public var newCount: Int { view?.watch?.items.count(where: \.isNew) ?? 0 }

    public var isWatching: Bool { view?.watch != nil }

    public func load() async {
        notice = nil
        error = nil
        do {
            async let start = startsAt()
            let v = try await backend.watch(taskId)
            apply(v)
            canEnable = await start ?? (v.watch != nil)
        } catch {
            fail(error, "加载失败")
        }
    }

    /// Starts the watch, or saves the edited lead and keywords. On failure the draft goes back to what is saved.
    public func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        error = nil
        do {
            apply(try await backend.putWatch(taskId, lead: draftLead, keywords: draftKeywords))
            canEnable = true
        } catch {
            if (error as? BackendError)?.code == "no_starts_at" { canEnable = false }
            resetDraft()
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

    /// Whether the task has a start time, read from its row in the parent level. nil when that can't be told.
    private func startsAt() async -> Bool? {
        guard let level = try? await backend.level(taskId) else { return nil }
        let crumbs = level.breadcrumb
        guard crumbs.count >= 2 else { return false } // the project root
        guard let parent = try? await backend.level(crumbs[crumbs.count - 2].id),
              let row = parent.children.first(where: { $0.id == taskId }) else { return nil }
        return row.startsAt != nil
    }
}
