import Foundation
import SwiftUI
import Observation
import os
import TaktAPI

private let log = Logger(subsystem: "dev.takt.app", category: "app")

/// Navigation through the task tree (任意一级都是同一套界面) of one project's template, or of one of its runs.
@MainActor
@Observable
public final class PlanModel {
    public enum Direction: Sendable { case forward, back }

    public let project: Project
    /// The run being shown; nil = the project template.
    public let run: Run?
    private let backend: any TaktBackend
    /// Times and costs for the whole project; refreshed after every change on any level.
    public let schedule: ScheduleModel
    /// 进行中: the project's runs (the template only; nil when showing a run).
    public let runs: RunsModel?
    /// Level models by task id, kept so selection survives going back and forth.
    private var models: [String: LevelModel] = [:]

    /// Task ids from the tree's root to the current level.
    public private(set) var path: [String]
    public private(set) var direction: Direction = .forward

    /// 地图 on/off — shared by all levels, closes when moving between levels.
    public var mapOn = false
    private let pause: @MainActor (Duration) async -> Void

    /// A search hit's row stays outlined this long (prototype 1600 ms).
    public static let hitFlashTime: Duration = .milliseconds(1600)

    public init(
        project: Project, run: Run? = nil, backend: any TaktBackend, travel: TravelTimes? = nil,
        pause: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.project = project
        self.run = run
        self.backend = backend
        self.pause = pause
        self.schedule = ScheduleModel(
            project: project, run: run, backend: backend,
            travel: travel ?? TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil)
        )
        self.path = [run?.rootTaskId ?? project.rootTaskId]
        self.runs = run == nil ? RunsModel(projectId: project.id, backend: backend) : nil
    }

    /// The root of the tree shown: the run's, else the project template's.
    public var rootTaskId: String { run?.rootTaskId ?? project.rootTaskId }
    /// Showing a run: tasks carry start times, progress and watches (a template has none of these).
    public var isRun: Bool { run != nil }

    public var current: LevelModel { model(for: path.last ?? rootTaskId) }
    public var isRoot: Bool { path.count <= 1 }
    /// Small line above the title: "Project" at the root (a run: the project's name), otherwise the parent's name
    /// (the run's name for its first level).
    public var overline: String {
        if isRoot { return isRun ? project.name : "Project" }
        guard let up = current.breadcrumb.dropLast().last else { return project.name }
        if let run, up.id == run.rootTaskId { return run.name }
        return up.name
    }

    /// The level's title: the run's name at a run's root, else the level's task (the project's name until loaded).
    public var title: String {
        if let run, isRoot { return run.name }
        return current.name.isEmpty ? project.name : current.name
    }

    public func model(for taskId: String) -> LevelModel {
        if let m = models[taskId] { return m }
        let m = LevelModel(taskId: taskId, backend: backend, pause: pause)
        let schedule = schedule
        m.onChange = { await schedule.refresh() }
        // A move changes two levels; the other one may be cached here (the parent after 移到上一级, the row
        // a task was put into).
        // A level's own 「N 项」 sits on the level above it.
        m.onMoved = { [weak self] from, to in
            guard let self else { return }
            self.models[to.task.id]?.show(to)
            for l in [from, to] {
                if let up = l.breadcrumb.dropLast().last { self.models[up.id]?.setChildCount(l.task.id, l.children.count) }
            }
        }
        models[taskId] = m
        return m
    }

    /// Opens `taskId`'s level straight away (from 查找), with `flash` outlined. Back then walks up through
    /// every level above it, which are known once the level has loaded.
    /// The level shows at once (loading); the returned task finishes once it has loaded and the row is flashed.
    @discardableResult
    public func reveal(level taskId: String, flash: String?) -> Task<Void, Never> {
        direction = .forward
        path = taskId == rootTaskId ? [taskId] : [rootTaskId, taskId]
        let m = model(for: taskId)
        return Task { [weak self] in
            if m.level == nil { await m.load() }
            guard let self, self.path.last == taskId else { return }
            let ids = m.breadcrumb.map(\.id)
            if ids.first == self.rootTaskId, ids.last == taskId { self.path = ids }
            if let flash { m.flash(flash, for: Self.hitFlashTime) }
        }
    }

    /// Where this project's photos can go.
    func stepTargets() -> StepTargets { StepTargets(projectId: project.id, backend: backend) }

    /// 监测 for a task on the current level (编辑任务, 消息).
    public func watchModel(for task: TaskSummary) -> WatchModel {
        WatchModel(backend: backend, taskId: task.id, startsAt: task.startsAt)
    }

    /// A watch changed on the current level: the levels above show 「下面有新消息」 dots, so they load again.
    public func watchChanged() async {
        for id in path.dropLast() { await models[id]?.refresh() }
    }

    /// Enter a child task's level ("N 项 ›"). Unsaved drags on the level being left are dropped.
    public func open(_ taskId: String) {
        current.cancel()
        mapOn = false
        direction = .forward
        path.append(taskId)
    }

    public func back() {
        guard !isRoot else { return }
        current.cancel()
        mapOn = false
        direction = .back
        path.removeLast()
    }
}

/// Project 列表 and the project that is open on top of it.
/// Mutations take the animation to run them in, so the list never changes in a single frame.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable {
        case loading
        case failed(String)
        case ready
    }

    public private(set) var phase: Phase = .loading
    /// Newest first (the server's order).
    public private(set) var projects: [Project] = [] {
        didSet { if projects != oldValue { keep() } }
    }
    /// The project being planned, pushed over the list; nil = the list is showing.
    public private(set) var open: PlanModel?
    /// Short failure message for the list's toast.
    public var notice: String?
    private let backend: any TaktBackend
    /// One cache of travel times for every project.
    private let travel: TravelTimes
    /// The projects' files areas (文件).
    public let files: FilesHub
    /// The last list, so a cold start without a network still opens (its files are on the phone). nil = not kept.
    private let cacheURL: URL?
    /// The list shown is the kept one: the server hasn't answered yet.
    private(set) var stale = false

    public init(backend: any TaktBackend, travel: TravelTimes? = nil, files: FilesHub? = nil, cacheURL: URL? = nil) {
        self.backend = backend
        self.files = files ?? FilesHub(
            backend: backend, store: FileStore(root: FileManager.default.temporaryDirectory.appending(path: "files-\(UUID().uuidString)")))
        self.cacheURL = cacheURL
        self.travel = travel ?? TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil)
    }

    public func start(animation: Animation? = nil) async {
        if case .ready = phase {} else { phase = .loading }
        do {
            let list = try await backend.projects()
            withAnimation(animation) {
                projects = list
                phase = .ready
                stale = false
            }
        } catch {
            log.error("start failed: \(String(describing: error), privacy: .public)")
            let kept = cached()
            withAnimation(animation) {
                if let kept {
                    projects = kept
                    phase = .ready
                    stale = true
                } else {
                    phase = .failed("连不上服务器")
                }
            }
        }
    }

    public static var defaultCacheURL: URL { URL.applicationSupportDirectory.appending(path: "projects.json") }

    private func cached() -> [Project]? {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let list = try? JSONDecoder().decode([Project].self, from: data), !list.isEmpty else { return nil }
        return list
    }

    private func keep() {
        guard let cacheURL, let data = try? JSONEncoder().encode(projects) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }

    /// 执行 for one run of a project.
    public func runModel(_ runId: String) -> RunModel { RunModel(runId: runId, backend: backend, travel: travel) }

    /// A run's own task list (执行 › 编辑).
    public func plan(for project: Project, run: Run) -> PlanModel {
        PlanModel(project: project, run: run, backend: backend, travel: travel)
    }

    public func openProject(_ project: Project, animation: Animation? = nil) {
        withAnimation(animation) { open = PlanModel(project: project, backend: backend, travel: travel) }
    }

    /// A plan for a project on the list, opened from 查找 (pushed over the search, not over the list).
    public func plan(for projectId: String) -> PlanModel? {
        projects.first { $0.id == projectId }.map { PlanModel(project: $0, backend: backend, travel: travel) }
    }

    public func closeProject(animation: Animation? = nil) {
        open?.current.cancel()
        withAnimation(animation) { open = nil }
        Task { await refreshNews(animation: animation) }
    }

    /// The list again, quietly: a project's 「有新消息」 dot may have changed while it was open.
    public func refreshNews(animation: Animation? = nil) async {
        guard let list = try? await backend.projects() else { return }
        withAnimation(animation) { projects = list }
    }

    /// Creates at the top of the list. Returns the project, or nil (with a notice) on failure.
    @discardableResult
    public func createProject(name: String, animation: Animation? = nil) async -> Project? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        do {
            let p = try await backend.createProject(name: name)
            withAnimation(animation) { projects.insert(p, at: 0) }
            return p
        } catch {
            log.error("create project failed: \(String(describing: error), privacy: .public)")
            withAnimation(animation) { notice = "新建失败" }
            return nil
        }
    }

    /// Optimistic: the name changes at once and rolls back if the server refuses.
    @discardableResult
    public func renameProject(_ id: String, to name: String, animation: Animation? = nil) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = projects.firstIndex(where: { $0.id == id }) else { return false }
        let before = projects[i]
        guard before.name != name else { return true }
        withAnimation(animation) { projects[i].name = name }
        do {
            let saved = try await backend.renameProject(id, name: name)
            if let j = projects.firstIndex(where: { $0.id == id }) { projects[j] = saved }
            return true
        } catch {
            log.error("rename project failed: \(String(describing: error), privacy: .public)")
            withAnimation(animation) {
                if let j = projects.firstIndex(where: { $0.id == id }) { projects[j] = before }
                notice = "重命名失败"
            }
            return false
        }
    }

    /// Optimistic: the card collapses at once and comes back if the server refuses.
    public func deleteProject(_ id: String, animation: Animation? = nil) async {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        let removed = projects[i]
        withAnimation(animation) { _ = projects.remove(at: i) }
        do {
            await files.projectDeleting(id)
            try await backend.deleteProject(id)
            files.projectDeleted(id)
        } catch {
            log.error("delete project failed: \(String(describing: error), privacy: .public)")
            files.projectKept(id)
            withAnimation(animation) {
                projects.insert(removed, at: min(i, projects.count))
                notice = "删除失败"
            }
        }
    }
}
