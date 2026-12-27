import Foundation
import Observation
import TaktAPI

/// Where a photo can go: the project's active runs, each with its stages and their steps.
@MainActor
@Observable
public final class StepTargets {
    public struct Step: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var done: Bool
    }

    /// A first-level task with the steps under it; `id` nil collects first-level tasks that are steps themselves.
    public struct Stage: Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var steps: [Step]
    }

    public struct Target: Equatable, Identifiable, Sendable {
        public var id: String
        /// The run's start, M/D.
        public var name: String
        public var stages: [Stage]
    }

    static let loose = "loose"

    public let projectId: String
    private let backend: any TaktBackend
    public private(set) var runs: [Target] = []
    private var loaded = false
    public private(set) var runId: String?
    public private(set) var stageId: String?

    public init(projectId: String, backend: any TaktBackend) {
        self.projectId = projectId
        self.backend = backend
    }

    public var run: Target? { runs.first { $0.id == runId } }
    public var stage: Stage? { run?.stages.first { $0.id == stageId } }

    /// `preferred`: the run the files were opened from.
    public func load(preferred: String? = nil) async {
        guard let active = try? await backend.runs(projectId).active else { return }
        var out: [Target] = []
        for r in active {
            // Lost the network half-way: what is shown stays.
            guard let tree = try? await backend.runTree(r.id) else { return }
            let stages = Self.stages(tree)
            if !stages.isEmpty {
                out.append(Target(id: r.id, name: InMemoryBackend.monthDay(r.startsAt, tree.project.timeZone), stages: stages))
            }
        }
        runs = out
        loaded = true
        if run == nil { select(run: runs.first { $0.id == preferred }?.id ?? runs.first?.id) }
        if stage == nil { select(run: runId) }
    }

    /// Shows a run at the stage being worked on.
    public func select(run id: String?) {
        runId = id
        stageId = (run?.stages.first { $0.steps.contains { !$0.done } } ?? run?.stages.first)?.id
    }

    public func select(stage id: String) { stageId = id }

    /// The step to show on a photo: its one in the earliest active run (offline, its one in the newest run).
    public func label(_ file: FileItem) -> String? {
        guard loaded else { return file.steps.last?.taskName }
        return runs.lazy.compactMap { file.step(in: $0.id)?.taskName }.first
    }

    /// Shows where the photo is now (in the run shown, else in any other).
    public func reveal(_ file: FileItem?) {
        guard let file, let step = runId.flatMap({ file.step(in: $0) }) ?? file.steps.first(where: { s in runs.contains { $0.id == s.runId } })
        else { return }
        guard let stage = runs.first(where: { $0.id == step.runId })?.stages.first(where: { $0.steps.contains { $0.id == step.taskId } })
        else { return }
        runId = step.runId
        stageId = stage.id
    }

    /// Steps by first-level stage, in run order; skipped ones are left out.
    static func stages(_ tree: ProjectTree) -> [Stage] {
        var kids: [String: [TreeTask]] = [:]
        for t in tree.tasks where !t.skipped { if let p = t.parentId { kids[p, default: []].append(t) } }
        kids = kids.mapValues { $0.sorted { $0.position < $1.position } }
        func steps(_ t: TreeTask) -> [Step] {
            t.childCount == 0 ? [Step(id: t.id, name: t.name, done: t.completed)] : (kids[t.id] ?? []).flatMap(steps)
        }
        guard let root = tree.tasks.first(where: { $0.parentId == nil }) else { return [] }
        var out: [Stage] = [], single: [Step] = []
        for t in kids[root.id] ?? [] {
            if t.childCount == 0 { single += steps(t) } else { out.append(Stage(id: t.id, name: t.name, steps: steps(t))) }
        }
        if !single.isEmpty { out.append(Stage(id: loose, name: "其他", steps: single)) }
        return out.filter { !$0.steps.isEmpty }
    }
}
