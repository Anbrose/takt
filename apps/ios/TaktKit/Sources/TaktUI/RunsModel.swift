import Foundation
import Observation
import os
import TaktAPI

private let log = Logger(subsystem: "dev.takt.app", category: "runs")

/// 进行中: a project's runs, active (by start) above finished (newest first).
@MainActor
@Observable
public final class RunsModel {
    public let projectId: String
    private let backend: any TaktBackend

    public private(set) var active: [Run] = []
    public private(set) var finished: [Run] = []
    /// The list has come back at least once.
    public private(set) var loaded = false
    /// Short, user-facing message for the last failure. Cleared on the next action.
    public var notice: String?
    /// The last failure as the server put it (e.g. code "empty_project").
    public private(set) var error: BackendError?

    public init(projectId: String, backend: any TaktBackend) {
        self.projectId = projectId
        self.backend = backend
    }

    public func load() async {
        notice = nil
        error = nil
        do {
            let list = try await backend.runs(projectId)
            active = list.active
            finished = list.finished
            loaded = true
        } catch {
            fail(error, "加载失败")
        }
    }

    /// 开始: a new run of the project from `startsAt`. Returns it, or nil (with a notice) on failure.
    @discardableResult
    public func start(at startsAt: Date, name: String? = nil) async -> Run? {
        notice = nil
        error = nil
        do {
            let run = try await backend.startRun(projectId, startsAt: startsAt, name: name)
            active.insert(run, at: active.firstIndex { $0.startsAt > run.startsAt } ?? active.endIndex)
            return run
        } catch {
            fail(error, "开始失败")
            return nil
        }
    }

    /// Optimistic: the run goes at once and comes back if the server refuses.
    public func delete(_ runId: String) async {
        notice = nil
        error = nil
        let before = (active, finished)
        active.removeAll { $0.id == runId }
        finished.removeAll { $0.id == runId }
        do {
            try await backend.deleteRun(runId)
        } catch let e as BackendError where e.code == "not_found" {
            return // already gone elsewhere
        } catch {
            (active, finished) = before
            fail(error, "删除失败")
        }
    }

    private func fail(_ e: Error, _ message: String) {
        log.error("runs: \(String(describing: e), privacy: .public)")
        error = e as? BackendError
        notice = message
    }
}
