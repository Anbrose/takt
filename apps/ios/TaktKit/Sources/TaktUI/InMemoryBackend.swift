import Foundation
import TaktAPI
import TaktCore

/// Offline backend with the same rules as the server (append on create, versioned reorder, runs).
/// Used by tests, SwiftUI previews and the app's demo mode (`-demo` launch argument).
public actor InMemoryBackend: TaktBackend {
    struct Node {
        var summary: TaskSummary
        var parent: String?
        var children: [String] = []
        var version = 0
        /// The template task a run task was copied from (nil = template task, or added in the run).
        var source: String?
    }

    /// A run (执行) of a project: its own copy of the task tree under `rootTaskId`.
    struct RunRow {
        var id: String
        var projectId: String
        var name: String
        var rootTaskId: String
        var createdAt: Date
        var finishedAt: Date?
    }

    private var projectList: [Project] = []
    private var nodes: [String: Node] = [:]
    /// Oldest first.
    private var runRows: [RunRow] = []
    private var nextId = 0
    private var noteRows: [String: NoteRow] = [:]
    /// Watched tasks by task id.
    private var watches: [String: WatchRow] = [:]
    /// Project files, oldest first, and the ones given an upload ticket (only those can be completed).
    private var fileRows: [ProjectFile] = []
    private var fileTickets: Set<String> = []
    /// Calls made, for tests.
    public private(set) var calls: [String] = []
    /// When set, the next call (whose name starts with `failOn`, if given) throws this error.
    private var failNext: Error?
    private var failOn: String?

    /// Fixed rates relative to CNY (1 CNY = 20 JPY = 0.14 USD).
    public static let cnyRates: [String: Double] = ["CNY": 1, "JPY": 20, "USD": 0.14]
    static let ratesDate = "2026-11-21"

    /// Calls (by name prefix) whose answer is computed at once but returned after a delay.
    private var delays: [String: Duration] = [:]

    /// A stored note: what the server keeps, minus the audio itself.
    struct NoteRow {
        var id: String
        var title: String
        var locale: String
        var createdAt: Date
        var durationMs = 0
        var transcript: [TranscriptLine] = []
        var speakers: [Speaker] = []
        /// Uploaded segments: index -> duration.
        var segments: [Int: Int] = [:]
        var chains: [Chain] = []
        var extractionVersion = 0
        var imported: [ImportedStep] = []
        /// The transcript the current draft was extracted from (nil = never extracted).
        var extractedFrom: [TranscriptLine]?
    }

    /// A task's watch as the server keeps it. Weather and checks come from the backend's tick, which this
    /// fake doesn't run; items arrive through `addWatchItem`.
    struct WatchRow {
        var lead: WatchLead
        var keywords: [String]
        /// Newest first.
        var items: [WatchItem] = []
        var weather: WatchWeather?
    }

    /// Segments that were given an upload ticket (the server only completes uploaded audio).
    private var ticketed: Set<String> = []

    public init() {}

    /// The next `call` (e.g. "tree") answers with the data as it is now, but only after `delay`,
    /// so a later call can overtake it.
    public func delayNextCall(on call: String, by delay: Duration) { delays[call] = delay }

    private func delayIfAsked(_ call: String) async {
        guard let key = delays.keys.first(where: { call.hasPrefix($0) }), let d = delays.removeValue(forKey: key)
        else { return }
        try? await Task.sleep(for: d)
    }

    /// `call`: only fail the next call with this name (e.g. "rates"); nil = whatever comes next.
    public func failNextCall(with error: Error, on call: String? = nil) {
        failNext = error
        failOn = call
    }

    /// Test hook: the next `extract` throws an API error with this status and code (the call is still recorded).
    public func failNextExtract(with code: String, status: Int) {
        failNextExtractError = .api(status: status, code: code, message: code)
    }
    private var failNextExtractError: BackendError?

    /// Test / demo hook: every `extract` waits for this before answering (the language model's latency).
    public func delayExtract(_ wait: (@Sendable () async -> Void)?) { extractDelay = wait }
    private var extractDelay: (@Sendable () async -> Void)?

    /// Bumps a level's version as if another device had changed it.
    public func touch(_ taskId: String) { nodes[taskId]?.version += 1 }

    // MARK: TaktBackend

    public func projects() async throws -> [Project] {
        try check("projects")
        return projectList.map(withNews)
    }

    public func createProject(name: String) async throws -> Project {
        try check("createProject")
        let root = add(parent: nil, name: name)
        let p = Project(id: newId(), name: name, rootTaskId: root, currency: "CNY", timeZone: "Asia/Shanghai", createdAt: Date(), watchNews: false, activeRuns: 0)
        projectList.insert(p, at: 0)
        return p
    }

    public func renameProject(_ id: String, name: String) async throws -> Project {
        try check("renameProject \(id)")
        guard let i = projectList.firstIndex(where: { $0.id == id }) else { throw notFound }
        projectList[i].name = name
        let root = projectList[i].rootTaskId
        nodes[root]?.summary.name = name
        nodes[root]?.summary.short = name
        return withNews(projectList[i])
    }

    public func deleteProject(_ id: String) async throws {
        try check("deleteProject \(id)")
        guard let i = projectList.firstIndex(where: { $0.id == id }) else { throw notFound }
        // Its runs go with it.
        for r in runRows where r.projectId == id { drop(r.rootTaskId) }
        runRows.removeAll { $0.projectId == id }
        fileRows.removeAll { $0.projectId == id }
        drop(projectList[i].rootTaskId)
        projectList.remove(at: i)
    }

    public func level(_ taskId: String) async throws -> Level {
        try check("level \(taskId)")
        return try levelOf(taskId)
    }

    public func createTask(in parentId: String, _ body: CreateTaskBody) async throws -> TaskSummary {
        try check("createTask \(parentId)")
        guard nodes[parentId] != nil else { throw notFound }
        try assertWritable(parentId, .edit)
        if body.startsAt != nil { try assertWritable(parentId, .state) }
        // Completion is derived once it has a child.
        nodes[parentId]!.summary.completed = false
        let id = add(
            parent: parentId, name: body.name, short: body.short, place: body.place ?? "",
            address: body.address ?? "", lat: body.lat, lng: body.lng,
            prerequisites: (body.prerequisites ?? []).map { ($0.action, $0.urgency ?? .before) },
            durationMinutes: body.durationMinutes, cost: body.cost, startsAt: body.startsAt
        )
        return decorated(id)!
    }

    public func reorder(_ parentId: String, ids: [String], version: Int) async throws -> Level {
        try check("reorder \(parentId) \(ids.joined(separator: ","))")
        guard let node = nodes[parentId] else { throw notFound }
        try assertWritable(parentId, .edit)
        guard node.version == version else {
            throw BackendError.api(status: 409, code: "version_conflict", message: "changed")
        }
        guard Set(ids) == Set(node.children), ids.count == node.children.count else {
            throw BackendError.api(status: 400, code: "not_a_permutation", message: "bad ids")
        }
        nodes[parentId]!.children = ids
        nodes[parentId]!.version += 1
        return try levelOf(parentId)
    }

    public func deleteTask(_ id: String) async throws -> Level {
        try check("deleteTask \(id)")
        guard let node = nodes[id] else { throw notFound }
        try assertWritable(id, .edit)
        // A run keeps every step it was started with (they can only be skipped).
        let run = runIndex(of: id)
        if run != nil, node.parent != nil, copied(id) {
            throw BackendError.api(status: 409, code: "template_step", message: "Copied steps can be skipped, not deleted")
        }
        guard let parent = node.parent else {
            throw BackendError.api(status: 400, code: "cannot_delete_root", message: "root")
        }
        drop(id)
        nodes[parent]!.children.removeAll { $0 == id }
        nodes[parent]!.version += 1
        // Dropping the last open step finishes the run.
        if let run { syncFinished(run, undone: false) }
        return try levelOf(parent)
    }

    public func setPrerequisite(_ id: String, done: Bool) async throws -> Prerequisite {
        try check("setPrerequisite \(id)")
        for (key, n) in nodes {
            if let i = n.summary.prerequisites.firstIndex(where: { $0.id == id }) {
                try assertWritable(key, .edit)
                try assertWritable(key, .state)
                nodes[key]!.summary.prerequisites[i].done = done
                return nodes[key]!.summary.prerequisites[i]
            }
        }
        throw notFound
    }

    public func moveTask(_ id: String, to parent: String, before: String?) async throws -> (from: Level, to: Level) {
        try check("moveTask \(id) \(parent) \(before ?? "-")")
        guard let node = nodes[id], nodes[parent] != nil else { throw notFound }
        if let before, nodes[before] == nil { throw notFound }
        try assertWritable(id, .edit)
        guard rootOf(id) == rootOf(parent) else {
            throw BackendError.api(status: 400, code: "cross_tree", message: "Tasks can only move within their own tree")
        }
        guard let from = node.parent else {
            throw BackendError.api(status: 400, code: "root_task", message: "root")
        }
        var cur: String? = parent
        while let c = cur {
            if c == id { throw BackendError.api(status: 400, code: "move_into_self", message: "into itself") }
            cur = nodes[c]?.parent
        }
        var target = nodes[parent]!.children.filter { $0 != id }
        if let before {
            guard before != id, let at = target.firstIndex(of: before) else {
                throw BackendError.api(status: 400, code: "bad_before", message: "not a sibling")
            }
            target.insert(id, at: at)
        } else {
            target.append(id)
        }
        if from == parent {
            nodes[parent]!.children = target
            nodes[parent]!.version += 1
        } else {
            nodes[from]!.children.removeAll { $0 == id }
            nodes[from]!.version += 1
            nodes[parent]!.children = target
            nodes[parent]!.version += 1
            nodes[id]!.parent = parent
        }
        return (try levelOf(from), try levelOf(parent))
    }

    public func search(_ q: String) async throws -> SearchResult {
        try check("search \(q)")
        let hit: (String) -> Bool = { $0.range(of: q, options: [.caseInsensitive, .literal]) != nil }
        let cap = 20
        let projects = projectList.filter { hit($0.name) }
            .sorted { $0.name < $1.name }.prefix(cap)
            .map { SearchResult.ProjectsPayloadPayload(id: $0.id, name: $0.name) }
        var tasks: [(name: String, hit: SearchResult.TasksPayloadPayload)] = []
        for p in projectList {
            var stack: [(id: String, path: [String])] = [(p.rootTaskId, [p.name])]
            while let (id, path) = stack.popLast() {
                guard let n = nodes[id] else { continue }
                if let parent = n.parent, hit(n.summary.name) {
                    tasks.append((n.summary.name, .init(
                        id: id, name: n.summary.name, projectId: p.id, parentTaskId: parent, path: path)))
                }
                let below = n.parent == nil ? path : path + [n.summary.name]
                stack += n.children.reversed().map { ($0, below) }
            }
        }
        var notes: [SearchResult.NotesPayloadPayload] = []
        let rows = noteRows.values.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
        for r in rows.prefix(cap) {
            if hit(r.title) {
                notes.append(.init(noteId: r.id, title: r.title, lineIndex: nil, startMs: nil, text: r.title))
            }
            for (i, l) in r.transcript.enumerated().filter({ hit($0.element.text) }).prefix(2) {
                notes.append(.init(noteId: r.id, title: r.title, lineIndex: i, startMs: l.startMs, text: l.text))
            }
        }
        return SearchResult(
            projects: Array(projects),
            tasks: tasks.sorted { $0.name < $1.name }.prefix(cap).map(\.hit),
            notes: Array(notes.prefix(cap)))
    }

    // MARK: Notes

    public func notes() async throws -> [NoteSummary] {
        try check("notes")
        return noteRows.values
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            .map(summary)
    }

    public func createNote(id: String, title: String?, locale: String, createdAt: Date) async throws -> Note {
        try check("createNote \(id)")
        let id = Self.key(id)
        if let existing = noteRows[id] { return note(existing) }
        noteRows[id] = NoteRow(id: id, title: title ?? Self.defaultTitle(createdAt), locale: locale, createdAt: createdAt)
        return note(noteRows[id]!)
    }

    public func note(_ id: String) async throws -> Note {
        try check("note \(id)")
        let id = Self.key(id)
        return note(try row(id))
    }

    public func updateNote(
        _ id: String, title: String?, durationMs: Int?, transcript: [TranscriptLine]?, speakers: [Speaker]?
    ) async throws -> Note {
        try check("updateNote \(id)")
        let id = Self.key(id)
        var r = try row(id)
        if let title { r.title = title }
        if let durationMs { r.durationMs = durationMs }
        if let speakers { r.speakers = speakers }
        if let transcript { r.transcript = transcript }
        noteRows[id] = r
        return note(r)
    }

    public func deleteNote(_ id: String) async throws {
        try check("deleteNote \(id)")
        let id = Self.key(id)
        _ = try row(id)
        noteRows[id] = nil
        ticketed = ticketed.filter { !$0.hasPrefix("\(id)/") }
    }

    public func uploadTicket(note id: String, segment: Int) async throws -> UploadTicket {
        try check("uploadTicket \(id) \(segment)")
        let id = Self.key(id)
        _ = try row(id)
        ticketed.insert("\(id)/\(segment)")
        let now = Date()
        return UploadTicket(uploadUrl: Self.audioURL(id, segment), expiresAt: now.addingTimeInterval(900))
    }

    public func completeSegment(note id: String, segment: Int, durationMs: Int) async throws -> Note {
        try check("completeSegment \(id) \(segment)")
        let id = Self.key(id)
        var r = try row(id)
        guard ticketed.contains("\(id)/\(segment)") else {
            throw BackendError.api(status: 409, code: "segment_missing", message: "not uploaded")
        }
        r.segments[segment] = durationMs
        r.durationMs = r.segments.values.reduce(0, +)
        noteRows[id] = r
        return note(r)
    }

    public func noteAudio(_ id: String) async throws -> AudioUrls {
        try check("noteAudio \(id)")
        let id = Self.key(id)
        let r = try row(id)
        let expires = Date().addingTimeInterval(3600)
        return AudioUrls(segments: r.segments.sorted { $0.key < $1.key }.map {
            AudioSegmentURL(index: $0.key, durationMs: $0.value, url: Self.audioURL(id, $0.key), expiresAt: expires)
        })
    }

    /// Deterministic stand-in for the language model: one chain per line that mentions
    /// 去 / 订 / 买, with that line as its only step.
    public func extract(note id: String) async throws -> Note {
        try check("extract \(id)")
        let id = Self.key(id)
        if let extractDelay { await extractDelay() }
        if let e = failNextExtractError {
            failNextExtractError = nil
            throw e
        }
        var r = try row(id)
        guard !r.transcript.isEmpty else {
            throw BackendError.api(status: 400, code: "empty_transcript", message: "empty")
        }
        if r.extractedFrom == r.transcript { return note(r) }
        let last = r.transcript.map(\.endMs).max() ?? 0
        if r.transcript.map(\.text) == Self.kyotoLines.map(\.2) {
            r.chains = kyotoChains(r.transcript)
            r.extractionVersion += 1
            r.extractedFrom = r.transcript
            noteRows[id] = r
            return note(r)
        }
        r.chains = r.transcript.filter { l in ["去", "订", "买"].contains { l.text.contains($0) } }.map { l in
            let text = String(l.text.trimmingCharacters(in: .whitespaces).prefix(200))
            let clause = text.split(whereSeparator: { "，。！？,.!?".contains($0) }).first.map(String.init) ?? text
            return Chain(
                id: newId(), name: clause,
                steps: [ChainStep(
                    id: newId(), name: text,
                    quote: Quote(startMs: min(l.startMs, last), endMs: min(max(l.endMs, l.startMs), last)))])
        }
        r.extractionVersion += 1
        r.extractedFrom = r.transcript
        noteRows[id] = r
        return note(r)
    }

    public func updateExtraction(note id: String, version: Int, chains: [Chain]) async throws -> Note {
        try check("updateExtraction \(id)")
        let id = Self.key(id)
        var r = try row(id)
        guard version == r.extractionVersion else {
            throw BackendError.api(status: 409, code: "version_conflict", message: "changed")
        }
        let done = Set(r.imported.map(\.stepId))
        guard !chains.contains(where: { $0.steps.contains { done.contains($0.id) } }) else {
            throw BackendError.api(status: 400, code: "already_imported", message: "imported")
        }
        r.chains = chains
        r.extractionVersion += 1
        noteRows[id] = r
        return note(r)
    }

    public func importNote(
        _ id: String, parent: String, picks: [ImportPick], before: String?
    ) async throws -> (level: Level, note: Note) {
        try check("importNote \(id)")
        let id = Self.key(id)
        var r = try row(id)
        guard nodes[parent] != nil else { throw notFound }
        try assertWritable(parent, .edit)
        if let before, nodes[parent]!.children.contains(before) == false {
            throw BackendError.api(status: 400, code: "bad_before", message: "not a child of the parent")
        }

        // Validate every pick against the current draft before writing anything.
        let draft = Dictionary(r.chains.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var used = Set<String>()
        var plan: [(chain: Chain, steps: [ChainStep], places: [String: PickedPlace])] = []
        for pick in picks {
            let wanted = Set(pick.stepIds)
            let steps = draft[pick.chainId]?.steps.filter { wanted.contains($0.id) } ?? []
            guard let chain = draft[pick.chainId], steps.count == wanted.count, pick.stepIds.count == wanted.count else {
                throw BackendError.api(status: 409, code: "stale_draft", message: "reload the draft")
            }
            for s in steps where !used.insert(s.id).inserted {
                throw BackendError.api(status: 400, code: "duplicate_pick", message: "picked twice")
            }
            plan.append((chain, steps, pick.placesByStep))
        }

        let now = Date()
        for (chain, steps, places) in plan {
            // One step is a plain task; a chain of two or more becomes a parent with ordered children.
            let group = steps.count >= 2 ? add(parent: parent, before: before, name: chain.name) : parent
            for s in steps {
                let task: String
                if let p = places[s.id] {
                    task = add(
                        parent: group, before: group == parent ? before : nil, name: s.name, place: p.place,
                        address: p.address, lat: p.lat, lng: p.lng)
                } else {
                    task = add(parent: group, before: group == parent ? before : nil, name: s.name, place: s.place ?? "")
                }
                r.imported.append(ImportedStep(
                    stepId: s.id, chainName: chain.name, stepName: s.name, taskId: task, parentTaskId: group,
                    importedAt: now))
            }
        }
        r.chains = r.chains
            .map { Chain(id: $0.id, name: $0.name, steps: $0.steps.filter { !used.contains($0.id) }) }
            .filter { !$0.steps.isEmpty }
        r.extractionVersion += 1
        noteRows[id] = r
        return (try levelOf(parent), note(r))
    }

    /// Stores a ready-made note (demo data, tests).
    public func seed(_ n: Note) {
        noteRows[Self.key(n.id)] = NoteRow(
            id: Self.key(n.id), title: n.title, locale: n.locale, createdAt: n.createdAt, durationMs: n.durationMs,
            transcript: n.transcript, speakers: n.speakers,
            segments: Dictionary(n.segments.filter(\.uploaded).map { ($0.index, $0.durationMs) }, uniquingKeysWith: { a, _ in a }),
            chains: n.extraction.chains, extractionVersion: n.extraction.version, imported: n.imported)
    }

    private func row(_ id: String) throws -> NoteRow {
        guard let r = noteRows[Self.key(id)] else { throw notFound }
        return r
    }

    private func summary(_ r: NoteRow) -> NoteSummary {
        NoteSummary(
            id: r.id, title: r.title, locale: r.locale, durationMs: r.durationMs, createdAt: r.createdAt,
            hasTranscript: !r.transcript.isEmpty, chainCount: r.chains.count, importedCount: r.imported.count)
    }

    private func note(_ r: NoteRow) -> Note {
        Note(
            id: r.id, title: r.title, locale: r.locale, durationMs: r.durationMs, createdAt: r.createdAt,
            hasTranscript: !r.transcript.isEmpty, chainCount: r.chains.count, importedCount: r.imported.count,
            transcript: r.transcript, speakers: r.speakers,
            segments: r.segments.sorted { $0.key < $1.key }.map {
                NoteSegment(index: $0.key, durationMs: $0.value, uploaded: true)
            },
            extraction: .init(version: r.extractionVersion, chains: r.chains), imported: r.imported)
    }

    /// Postgres stores note ids as uuid and hands them back in lower case, whatever case the phone sent.
    private static func key(_ id: String) -> String { id.lowercased() }

    private static func audioURL(_ note: String, _ segment: Int) -> String { "memory://notes/\(note)/\(segment).m4a" }

    /// `YYYY-MM-DD HH:mm` in UTC, like the server.
    private static func defaultTitle(_ at: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: at)
    }

    // MARK: Schedule, cost

    public func tree(_ projectId: String) async throws -> ProjectTree {
        try check("tree \(projectId)")
        guard let project = projectList.first(where: { $0.id == projectId }) else { throw notFound }
        let tree = treeOut(project: project, root: project.rootTaskId, runId: nil)
        await delayIfAsked("tree \(projectId)")
        return tree
    }

    /// Every task under `root` (root included), parent-first.
    private func treeOut(project: Project, root: String, runId: String?) -> ProjectTree {
        var tasks: [TreeTask] = []
        // Pre-order: every parent comes before its children, siblings by position.
        func walk(_ id: String, position: Int) {
            guard let n = nodes[id], let s = decorated(id) else { return }
            tasks.append(TreeTask(
                id: s.id, name: s.name, short: s.short, place: s.place, address: s.address, lat: s.lat, lng: s.lng,
                completed: s.completed, skipped: s.skipped, prerequisites: s.prerequisites, childCount: n.children.count,
                durationMinutes: s.durationMinutes, cost: s.cost, startsAt: s.startsAt, watch: s.watch, watchBelow: s.watchBelow,
                parentId: n.parent, position: position
            ))
            for (i, c) in n.children.enumerated() { walk(c, position: i) }
        }
        walk(root, position: 0)
        return ProjectTree(project: withNews(project), runId: runId, tasks: tasks)
    }

    public func updateTask(
        _ id: String, _ body: UpdateTaskBody, clearing: Set<ClearableField>
    ) async throws -> TaskSummary {
        try check("updateTask \(id)")
        guard let node = nodes[id] else { throw notFound }
        try assertWritable(id, .edit)
        // A clear (null) is a no-op on a template, as on the server.
        if body.startsAt != nil, !clearing.contains(.startsAt) { try assertWritable(id, .state) }
        guard node.parent != nil else {
            throw BackendError.api(status: 409, code: "root_task", message: "root")
        }
        if body.durationMinutes != nil, !clearing.contains(.durationMinutes), !node.children.isEmpty {
            throw BackendError.api(status: 409, code: "derived_duration", message: "derived")
        }
        var s = node.summary
        if let v = body.name { s.name = v }
        if let v = body.short { s.short = v }
        if let v = body.place { s.place = v }
        if let v = body.address { s.address = v }
        if let lat = body.lat, let lng = body.lng { (s.lat, s.lng) = (lat, lng) }
        if let v = body.durationMinutes { s.durationMinutes = v }
        if let v = body.cost { s.cost = v }
        if let v = body.startsAt { s.startsAt = v }
        // A clear wins over a value for the same field, as on the wire.
        for field in clearing {
            switch field {
            case .location: (s.lat, s.lng) = (nil, nil)
            case .durationMinutes: s.durationMinutes = nil
            case .cost: s.cost = nil
            case .startsAt: s.startsAt = nil
            }
        }
        nodes[id]!.summary = s
        return decorated(id)!
    }

    public func updateProject(_ id: String, _ body: UpdateProjectBody) async throws -> Project {
        try check("updateProject \(id)")
        guard let i = projectList.firstIndex(where: { $0.id == id }) else { throw notFound }
        if let name = body.name {
            projectList[i].name = name
            let root = projectList[i].rootTaskId
            nodes[root]?.summary.name = name
            nodes[root]?.summary.short = name
        }
        if let v = body.currency { projectList[i].currency = v }
        if let v = body.timeZone { projectList[i].timeZone = v }
        return withNews(projectList[i])
    }

    public func rates(base: String) async throws -> RatesBody {
        try check("rates \(base)")
        guard let perCNY = Self.cnyRates[base] else {
            throw BackendError.api(status: 400, code: "validation", message: "unsupported currency")
        }
        let rates = Self.cnyRates.mapValues { $0 / perCNY }
        return RatesBody(base: base, date: Self.ratesDate, rates: .init(additionalProperties: rates))
    }

    // MARK: Watch

    public func watch(_ taskId: String) async throws -> WatchView {
        try check("watch \(taskId)")
        return try watchView(taskId)
    }

    public func putWatch(_ taskId: String, lead: WatchLead, keywords: [String]) async throws -> WatchView {
        try check("putWatch \(taskId)")
        // Body validation first, as on the server (trimmed, 1...40 each, at most 10).
        let trimmed = keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard trimmed.count <= 10, trimmed.allSatisfy({ (1...40).contains($0.count) }) else {
            throw BackendError.api(status: 400, code: "validation", message: "bad keywords")
        }
        guard let node = nodes[taskId] else { throw notFound }
        try assertWritable(taskId, .edit)
        try assertWritable(taskId, .state)
        guard node.parent != nil else {
            throw BackendError.api(status: 409, code: "root_task", message: "The project root cannot be watched")
        }
        // A start in the past is as good as none, as on the server.
        guard let startsAt = node.summary.startsAt, startsAt > Date() else {
            throw BackendError.api(status: 409, code: "no_starts_at", message: "Set a future start time before watching")
        }
        var unique: [String] = []
        for k in trimmed where !unique.contains(k) { unique.append(k) }
        if watches[taskId] == nil {
            watches[taskId] = WatchRow(lead: lead, keywords: unique)
        } else {
            watches[taskId]!.lead = lead
            watches[taskId]!.keywords = unique
        }
        return try watchView(taskId)
    }

    public func deleteWatch(_ taskId: String) async throws -> WatchView {
        try check("deleteWatch \(taskId)")
        guard nodes[taskId] != nil else { throw notFound }
        watches[taskId] = nil
        return try watchView(taskId)
    }

    public func seenWatch(_ taskId: String) async throws -> WatchView {
        try check("seenWatch \(taskId)")
        guard nodes[taskId] != nil else { throw notFound }
        if let w = watches[taskId] {
            watches[taskId]!.items = w.items.map { var i = $0; i.isNew = false; return i }
        }
        return try watchView(taskId)
    }

    public func watches() async throws -> [WatchListItem] {
        try check("watches")
        let now = Date()
        var out: [WatchListItem] = []
        for id in watches.keys {
            guard let task = decorated(id) else { continue }
            var chain: [String] = []
            var cur = nodes[id]?.parent
            while let c = cur, let n = nodes[c] { chain.insert(c, at: 0); cur = n.parent }
            guard let root = chain.first, let run = runRows.first(where: { $0.rootTaskId == root }),
                let project = projectList.first(where: { $0.id == run.projectId })
            else { continue }
            out.append(WatchListItem(
                projectId: project.id, projectName: project.name, runId: run.id, runName: run.name,
                timeZone: project.timeZone,
                path: chain.dropFirst().compactMap { nodes[$0]?.summary.name }, task: task,
                ended: run.finishedAt != nil || ((task.startsAt.map { $0 <= now }) ?? true)))
        }
        return out.sorted { a, b in
            if a.ended != b.ended { return !a.ended }
            let x = a.task.startsAt ?? .distantPast, y = b.task.startsAt ?? .distantPast
            return a.ended ? x > y : x < y
        }
    }

    /// Test / demo hook: the tick found this news for a watched task (unseen, newest). No-op without a watch.
    public func addWatchItem(
        taskId: String, keyword: String, summary: String, url: String, source: String, publishedAt: Date? = nil
    ) {
        guard watches[taskId] != nil else { return }
        let item = WatchItem(
            id: newId(), keyword: keyword, summary: summary, url: url, source: source, publishedAt: publishedAt,
            foundAt: Date(), isNew: true)
        watches[taskId]!.items.insert(item, at: 0)
    }

    /// Test / demo hook: the tick's latest forecast for a watched task. No-op without a watch.
    public func setWatchWeather(taskId: String, _ weather: WatchWeather?) {
        guard watches[taskId] != nil else { return }
        watches[taskId]!.weather = weather
    }

    private func watchView(_ taskId: String) throws -> WatchView {
        guard let node = nodes[taskId] else { throw notFound }
        let presets = presetKeywords(taskId)
        guard let w = watches[taskId] else { return WatchView(watch: nil, presetKeywords: presets) }
        let now = Date()
        // Skipped counts as done; a finished run is no longer checked.
        let done = isCompleted(taskId) || isSkipped(taskId)
        let finished = runIndex(of: taskId).map { runRows[$0].finishedAt != nil } ?? false
        let next = finished ? nil : Self.nextCheckAt(now, startsAt: node.summary.startsAt, lead: w.lead, completed: done)
        // Active, as on the server: the lead window is open and a check is scheduled.
        let open = node.summary.startsAt.map { now >= $0.addingTimeInterval(-Self.leadTime(w.lead)) } ?? false
        return WatchView(
            watch: TaskWatch(
                lead: w.lead, keywords: w.keywords, active: next != nil && open, paused: false, nextCheckAt: next,
                lastCheckedAt: nil, weather: w.weather, items: w.items),
            presetKeywords: presets)
    }

    /// Places of the task then its descendants (depth-first, position order), plus 天气 when any.
    private func presetKeywords(_ taskId: String) -> [String] {
        var out: [String] = []
        func walk(_ id: String) {
            guard let n = nodes[id] else { return }
            let p = n.summary.place.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty, !out.contains(p) { out.append(p) }
            n.children.forEach(walk)
        }
        walk(taskId)
        return out.isEmpty ? out : out + ["天气"]
    }

    /// The server's schedule: nil once started or completed, else the window's start or the next poll.
    static func leadTime(_ lead: WatchLead) -> TimeInterval {
        switch lead {
        case ._1h: 3600
        case ._1d: 86_400
        case ._1m: 30 * 86_400
        }
    }

    static func nextCheckAt(_ now: Date, startsAt: Date?, lead: WatchLead, completed: Bool) -> Date? {
        guard let startsAt, !completed, startsAt > now else { return nil }
        let hour: TimeInterval = 3600, day = 24 * hour
        let opens = startsAt.addingTimeInterval(-leadTime(lead))
        if now < opens { return opens }
        let left = startsAt.timeIntervalSince(now)
        let interval = left > 7 * day ? day : left > day ? 6 * hour : left > hour ? hour : 15 * 60
        return min(now.addingTimeInterval(interval), startsAt)
    }

    private func newCount(_ taskId: String) -> Int {
        watches[taskId]?.items.count(where: \.isNew) ?? 0
    }

    /// Some strict descendant has unseen news.
    private func newsBelow(_ taskId: String) -> Bool {
        (nodes[taskId]?.children ?? []).contains { newCount($0) > 0 || newsBelow($0) }
    }

    /// A stored task as the API returns it: child count and watch badges filled in.
    private func decorated(_ id: String) -> TaskSummary? {
        guard let n = nodes[id] else { return nil }
        var s = n.summary
        s.childCount = n.children.count
        s.completed = isCompleted(id)
        s.skipped = isSkipped(id)
        s.watch = watches[id] == nil ? nil : WatchBadge(newCount: newCount(id), paused: false)
        s.watchBelow = newsBelow(id)
        s.added = runIndex(of: id) != nil && n.parent != nil && !copied(id)
        return s
    }

    /// A run task that is, or holds, a step copied from the project.
    private func copied(_ id: String) -> Bool {
        nodes[id]?.source != nil || (nodes[id]?.children ?? []).contains(where: copied)
    }

    /// A project as the API returns it: news and the count of its active runs (only their tasks are watched).
    private func withNews(_ p: Project) -> Project {
        var p = p
        let active = runRows.filter { $0.projectId == p.id && $0.finishedAt == nil }
        p.watchNews = active.contains { hasNews($0.rootTaskId) }
        p.activeRuns = active.count
        return p
    }

    private func hasNews(_ taskId: String) -> Bool { newCount(taskId) > 0 || newsBelow(taskId) }

    /// Skipped itself or below a skipped stage.
    private func isSkipped(_ id: String) -> Bool {
        var cur: String? = id
        while let c = cur, let n = nodes[c] {
            if n.summary.skipped { return true }
            cur = n.parent
        }
        return false
    }

    /// Leaf: its own flag. Parent: every child done or skipped.
    private func isCompleted(_ id: String) -> Bool {
        guard let n = nodes[id] else { return false }
        if n.children.isEmpty { return n.summary.completed }
        return n.children.allSatisfy { isCompleted($0) || isSkipped($0) }
    }

    // MARK: Runs

    public func runs(_ projectId: String) async throws -> RunList {
        try check("runs \(projectId)")
        guard projectList.contains(where: { $0.id == projectId }) else { throw notFound }
        let all = runRows.filter { $0.projectId == projectId }.map(runOut)
        return RunList(
            active: all.filter { $0.finishedAt == nil }.sorted { $0.startsAt < $1.startsAt },
            finished: all.filter { $0.finishedAt != nil }.sorted { $0.finishedAt! > $1.finishedAt! })
    }

    public func startRun(_ projectId: String, startsAt: Date, name: String?) async throws -> Run {
        try check("startRun \(projectId)")
        guard let p = projectList.first(where: { $0.id == projectId }) else { throw notFound }
        // A root with any child has a leaf.
        guard nodes[p.rootTaskId]?.children.isEmpty == false else {
            throw BackendError.api(status: 409, code: "empty_project", message: "Add a step before starting the project")
        }
        func copy(_ id: String, parent: String?) -> String {
            let n = nodes[id]!
            let new = newId()
            var s = n.summary
            s.id = new
            s.completed = false
            s.skipped = false
            s.startsAt = parent == nil ? startsAt : nil
            s.prerequisites = s.prerequisites.map { Prerequisite(id: newId(), action: $0.action, urgency: $0.urgency, done: false) }
            nodes[new] = Node(summary: s, parent: parent, source: id)
            nodes[new]!.children = n.children.map { copy($0, parent: new) }
            return new
        }
        let run = RunRow(
            id: newId(), projectId: p.id, name: name ?? "\(p.name) \(Self.monthDay(startsAt, p.timeZone))",
            rootTaskId: copy(p.rootTaskId, parent: nil), createdAt: Date())
        runRows.append(run)
        return runOut(run)
    }

    public func run(_ runId: String) async throws -> RunDetail {
        try check("run \(runId)")
        return detail(try runIndex(runId))
    }

    public func updateRun(_ runId: String, name: String?, startsAt: Date?, finished: Bool?) async throws -> RunDetail {
        try check("updateRun \(runId)")
        // Body validation first, as on the server.
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != nil || startsAt != nil || finished != nil, name.map({ (1...80).contains($0.count) }) ?? true else {
            throw BackendError.api(status: 400, code: "validation", message: "Give at least one field")
        }
        let i = try runIndex(runId)
        // A retime is an edit: refused (before any change) when the run ends up finished.
        if startsAt != nil, finished ?? (runRows[i].finishedAt != nil) {
            throw BackendError.api(status: 409, code: "run_finished", message: "This run is finished; reopen it to change it")
        }
        if let name { runRows[i].name = name }
        if let finished { runRows[i].finishedAt = finished ? runRows[i].finishedAt ?? Date() : nil }
        if let startsAt {
            let root = runRows[i].rootTaskId
            let delta = startsAt.timeIntervalSince(nodes[root]?.summary.startsAt ?? runRows[i].createdAt)
            // Every fixed time moves with the start (the root's included), keeping their spacing.
            for id in subtree(root) where nodes[id]?.summary.startsAt != nil {
                nodes[id]!.summary.startsAt = nodes[id]!.summary.startsAt!.addingTimeInterval(delta)
            }
        }
        return detail(i)
    }

    public func deleteRun(_ runId: String) async throws {
        try check("deleteRun \(runId)")
        let i = try runIndex(runId)
        drop(runRows[i].rootTaskId)
        runRows.remove(at: i)
    }

    public func runTree(_ runId: String) async throws -> ProjectTree {
        try check("runTree \(runId)")
        let r = runRows[try runIndex(runId)]
        guard let project = projectList.first(where: { $0.id == r.projectId }) else { throw notFound }
        let tree = treeOut(project: project, root: r.rootTaskId, runId: r.id)
        await delayIfAsked("runTree \(runId)")
        return tree
    }

    public func complete(_ taskId: String) async throws -> RunDetail {
        try check("complete \(taskId)")
        return try setState(taskId, completed: true)
    }

    public func reopen(_ taskId: String) async throws -> RunDetail {
        try check("reopen \(taskId)")
        return try setState(taskId, completed: false)
    }

    public func skip(_ taskId: String) async throws -> RunDetail {
        try check("skip \(taskId)")
        return try setState(taskId, skipped: true)
    }

    public func unskip(_ taskId: String) async throws -> RunDetail {
        try check("unskip \(taskId)")
        return try setState(taskId, skipped: false)
    }

    /// Test / demo hook: the copy of template task `templateId` in run `runId`.
    public func copyOf(_ templateId: String, in runId: String) -> String? {
        guard let r = runRows.first(where: { $0.id == runId }) else { return nil }
        return subtree(r.rootTaskId).first { nodes[$0]?.source == templateId }
    }

    /// Completion or skip of a run task; un-doing either reopens a finished run.
    private func setState(_ taskId: String, completed: Bool? = nil, skipped: Bool? = nil) throws -> RunDetail {
        guard let node = nodes[taskId] else { throw notFound }
        try assertWritable(taskId, .state)
        guard node.parent != nil else {
            throw BackendError.api(status: 409, code: "root_task", message: "The run root is not a step")
        }
        if let completed {
            guard node.children.isEmpty else {
                throw BackendError.api(status: 409, code: "not_a_leaf", message: "Only leaf tasks are run steps")
            }
            nodes[taskId]!.summary.completed = completed
        }
        if let skipped { nodes[taskId]!.summary.skipped = skipped }
        let i = runIndex(of: taskId)!
        syncFinished(i, undone: completed == false || skipped == false)
        return detail(i)
    }

    private enum Write { case edit, state }

    /// `state` = a run-only write (completion, skip, start time, prerequisite tick, watch): 409
    /// template_only_in_run on a template. `edit` = any change to a run's content: 409 run_finished on a
    /// finished run.
    private func assertWritable(_ taskId: String, _ op: Write) throws {
        guard let i = runIndex(of: taskId) else {
            if op == .state {
                throw BackendError.api(
                    status: 409, code: "template_only_in_run", message: "Only tasks of a run carry times, progress and watches")
            }
            return
        }
        if op == .edit, runRows[i].finishedAt != nil {
            throw BackendError.api(status: 409, code: "run_finished", message: "This run is finished; reopen it to change it")
        }
    }

    /// A run whose every leaf is completed or skipped is finished. Undoing a step reopens it; completing one never
    /// reopens a run finished by hand.
    private func syncFinished(_ i: Int, undone: Bool) {
        if state(runRows[i]).finished {
            runRows[i].finishedAt = runRows[i].finishedAt ?? Date()
        } else if undone {
            runRows[i].finishedAt = nil
        }
    }

    /// The run a task belongs to (nil = a template task).
    private func runIndex(of taskId: String) -> Int? {
        let root = rootOf(taskId)
        return runRows.firstIndex { $0.rootTaskId == root }
    }

    private func runIndex(_ runId: String) throws -> Int {
        guard let i = runRows.firstIndex(where: { $0.id == runId }) else { throw notFound }
        return i
    }

    private func detail(_ i: Int) -> RunDetail { RunDetail(run: runOut(runRows[i]), state: state(runRows[i])) }

    /// Leaves under `root` in run order, with the stages above each (root excluded).
    private func leaves(_ root: String) -> [(id: String, path: [String])] {
        var out: [(String, [String])] = []
        func walk(_ id: String, _ path: [String]) {
            for c in nodes[id]?.children ?? [] {
                if nodes[c]?.children.isEmpty ?? true { out.append((c, path)) } else { walk(c, path + [c]) }
            }
        }
        walk(root, [])
        return out
    }

    private func runOut(_ r: RunRow) -> Run {
        let all = leaves(r.rootTaskId)
        return Run(
            id: r.id, projectId: r.projectId, name: r.name, rootTaskId: r.rootTaskId,
            startsAt: nodes[r.rootTaskId]?.summary.startsAt ?? r.createdAt, finishedAt: r.finishedAt,
            createdAt: r.createdAt, done: all.count { isCompleted($0.id) || isSkipped($0.id) }, total: all.count,
            // A finished run collects nothing more, so it shows no news.
            watchNews: r.finishedAt == nil && hasNews(r.rootTaskId))
    }

    /// 进行中, as packages/core `runView`: the current step is the first leaf neither completed nor skipped.
    private func state(_ r: RunRow) -> RunState {
        let steps = leaves(r.rootTaskId).filter { !isSkipped($0.id) }
        let index = steps.firstIndex { !isCompleted($0.id) } ?? steps.count
        let crumb = { (id: String) in Crumb(id: id, name: self.nodes[id]?.summary.name ?? "") }
        func step(_ s: (id: String, path: [String])) -> RunStep {
            let t = nodes[s.id]!.summary
            return RunStep(
                task: RunTask(
                    id: t.id, name: t.name, place: t.place, address: t.address, lat: t.lat, lng: t.lng,
                    prerequisites: t.prerequisites),
                path: s.path.map(crumb))
        }
        func own(_ id: String) -> [TaskPrerequisite] {
            let t = nodes[id]!.summary
            return t.prerequisites.map { TaskPrerequisite(taskId: t.id, taskName: t.name, prerequisite: $0) }
        }
        var next: NextStep?
        if index + 1 < steps.count {
            let cur = steps[index], nxt = steps[index + 1]
            var k = 0
            while k < cur.path.count, k < nxt.path.count, cur.path[k] == nxt.path[k] { k += 1 }
            let same = k == cur.path.count && k == nxt.path.count
            let a = nodes[cur.id]!.summary, b = nodes[nxt.id]!.summary
            var km: Double?
            if let la = a.lat, let ga = a.lng, let lb = b.lat, let gb = b.lng {
                km = Geo.haversineKm(GeoPoint(lat: la, lng: ga), GeoPoint(lat: lb, lng: gb))
            }
            next = NextStep(
                step: step(nxt), km: km,
                stage: same ? nil : .init(
                    from: cur.path.indices.contains(k) ? crumb(cur.path[k]) : nil,
                    to: nxt.path.indices.contains(k) ? crumb(nxt.path[k]) : nil),
                prerequisites: nxt.path[k...].flatMap(own) + own(nxt.id))
        }
        return RunState(
            projectId: r.projectId, runId: r.id, total: steps.count, index: index, finished: index == steps.count,
            current: index < steps.count ? step(steps[index]) : nil, next: next,
            later: Array(steps.dropFirst(index + 2).prefix(3)).map(step),
            previousTaskId: index > 0 ? steps[index - 1].id : nil)
    }

    /// `M/D` of `at` in `timeZone`, no leading zeros (the server's default run name).
    static func monthDay(_ at: Date, _ timeZone: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZone) ?? .current
        let c = cal.dateComponents([.month, .day], from: at)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    /// `root` and every task below it.
    private func subtree(_ root: String) -> [String] {
        var out: [String] = []
        var stack = [root]
        while let t = stack.popLast() {
            out.append(t)
            stack += nodes[t]?.children ?? []
        }
        return out
    }

    /// Removes `root`, everything below it and their watches (the parent's child list is the caller's).
    private func drop(_ root: String) {
        for t in subtree(root) {
            nodes[t] = nil
            watches[t] = nil
            for i in fileRows.indices { fileRows[i].steps.removeAll { $0.taskId == t } }
        }
    }

    // MARK: Files

    public func files(_ projectId: String) async throws -> [ProjectFile] {
        try check("files \(projectId)")
        guard projectList.contains(where: { $0.id == projectId }) else { throw notFound }
        let out = Array(fileRows.filter { $0.projectId == projectId }.map(named).reversed())
        await delayIfAsked("files \(projectId)")
        return out
    }

    public func createFile(_ projectId: String, id: String, width: Int, height: Int) async throws -> ProjectFile {
        try check("createFile \(id)")
        guard projectList.contains(where: { $0.id == projectId }) else { throw notFound }
        if let old = fileRows.first(where: { $0.id == id }) {
            guard old.projectId == projectId else {
                throw BackendError.api(status: 409, code: "file_id_taken", message: "File id is already in use")
            }
            return named(old)
        }
        let f = ProjectFile(
            id: id, projectId: projectId, width: width, height: height, uploaded: false, createdAt: Date(), steps: [])
        fileRows.append(f)
        return f
    }

    public func uploadTicket(file id: String) async throws -> UploadTicket {
        try check("uploadTicket \(id)")
        _ = try fileIndex(id)
        fileTickets.insert(id)
        return UploadTicket(uploadUrl: "memory://files/\(id).jpg", expiresAt: Date().addingTimeInterval(900))
    }

    public func completeFile(_ id: String) async throws -> ProjectFile {
        try check("completeFile \(id)")
        let i = try fileIndex(id)
        guard fileTickets.contains(id) else {
            throw BackendError.api(status: 409, code: "file_missing", message: "not uploaded")
        }
        fileRows[i].uploaded = true
        return named(fileRows[i])
    }

    public func fileURL(_ id: String) async throws -> FileUrl {
        try check("fileURL \(id)")
        guard fileRows[try fileIndex(id)].uploaded else {
            throw BackendError.api(status: 409, code: "file_missing", message: "not uploaded")
        }
        return FileUrl(url: "memory://files/\(id).jpg", expiresAt: Date().addingTimeInterval(3600))
    }

    public func attachFile(_ id: String, run: String, task: String) async throws -> ProjectFile {
        try check("attachFile \(id)")
        let i = try fileIndex(id), r = runRows[try runIndex(run)]
        guard r.projectId == fileRows[i].projectId else { throw crossTree }
        try assertWritable(r.rootTaskId, .edit)
        guard let node = nodes[task], rootOf(task) == r.rootTaskId else { throw crossTree }
        guard node.parent != nil else {
            throw BackendError.api(status: 409, code: "root_task", message: "The run root is not a step")
        }
        guard node.children.isEmpty else {
            throw BackendError.api(status: 409, code: "not_a_leaf", message: "Files go on steps, not on stages")
        }
        fileRows[i].steps.removeAll { $0.runId == run }
        fileRows[i].steps.append(FileStep(runId: run, taskId: task, taskName: node.summary.name))
        return named(fileRows[i])
    }

    public func detachFile(_ id: String, run: String) async throws -> ProjectFile {
        try check("detachFile \(id)")
        let i = try fileIndex(id), r = runRows[try runIndex(run)]
        guard r.projectId == fileRows[i].projectId else { throw crossTree }
        try assertWritable(r.rootTaskId, .edit)
        fileRows[i].steps.removeAll { $0.runId == run }
        return named(fileRows[i])
    }

    public func deleteFile(_ id: String) async throws {
        try check("deleteFile \(id)")
        fileRows.remove(at: try fileIndex(id))
        fileTickets.remove(id)
    }

    private var crossTree: BackendError { .api(status: 400, code: "cross_tree", message: "Another tree") }

    private func fileIndex(_ id: String) throws -> Int {
        guard let i = fileRows.firstIndex(where: { $0.id == id }) else { throw notFound }
        return i
    }

    /// With the steps' names as they are now.
    private func named(_ f: ProjectFile) -> ProjectFile {
        var f = f
        for i in f.steps.indices { f.steps[i].taskName = nodes[f.steps[i].taskId]?.summary.name ?? f.steps[i].taskName }
        return f
    }

    // MARK: Building

    /// Adds a task (or a root when `parent` is nil); returns its id.
    @discardableResult
    public func add(
        parent: String?, before: String? = nil, name: String, short: String? = nil, place: String = "",
        address: String = "", lat: Double? = nil, lng: Double? = nil, prerequisites: [(String, Urgency)] = [],
        durationMinutes: Int? = nil, cost: MoneyBody? = nil, startsAt: Date? = nil
    ) -> String {
        let id = newId()
        let pres = prerequisites.map { Prerequisite(id: newId(), action: $0.0, urgency: $0.1, done: false) }
        nodes[id] = Node(
            summary: TaskSummary(
                id: id, name: name, short: short ?? name, place: place, address: address, lat: lat, lng: lng,
                completed: false, skipped: false, prerequisites: pres, childCount: 0,
                durationMinutes: durationMinutes, cost: cost, startsAt: startsAt, watch: nil, watchBelow: false
            ),
            parent: parent
        )
        if let parent {
            if let before, let at = nodes[parent]?.children.firstIndex(of: before) {
                nodes[parent]?.children.insert(id, at: at)
            } else {
                nodes[parent]?.children.append(id)
            }
            nodes[parent]?.version += 1
        }
        return id
    }

    private func levelOf(_ taskId: String) throws -> Level {
        guard let node = nodes[taskId] else { throw notFound }
        var crumbs: [Crumb] = []
        var cur: String? = taskId
        while let c = cur, let n = nodes[c] {
            crumbs.insert(Crumb(id: c, name: n.summary.name), at: 0)
            cur = n.parent
        }
        let run = runRows.first { $0.rootTaskId == crumbs.first?.id }
        let project = run?.projectId ?? projectList.first { p in crumbs.first?.id == p.rootTaskId }?.id
        return Level(
            projectId: project ?? "",
            runId: run?.id,
            task: Crumb(id: taskId, name: node.summary.name),
            breadcrumb: crumbs,
            version: node.version,
            children: node.children.compactMap(decorated)
        )
    }

    /// The project root a task hangs under.
    private func rootOf(_ id: String) -> String {
        var cur = id
        while let p = nodes[cur]?.parent { cur = p }
        return cur
    }

    private func newId() -> String {
        nextId += 1
        return String(format: "00000000-0000-4000-8000-%012d", nextId)
    }

    private func check(_ call: String) throws {
        calls.append(call)
        if let e = failNext, failOn.map({ call.hasPrefix($0) }) ?? true {
            failNext = nil
            failOn = nil
            throw e
        }
    }

    private var notFound: BackendError { .api(status: 404, code: "not_found", message: "not found") }
}

extension InMemoryBackend {
    /// The 日本旅行 sample (a subset of packages/fixtures/data/japan-trip.json).
    public static func sample() async -> InMemoryBackend {
        let b = InMemoryBackend()
        let p = try! await b.createProject(name: "日本旅行")
        let osaka = await b.add(
            parent: p.rootTaskId, name: "大阪", place: "大阪府 · 关西", address: "大阪府大阪市北区梅田3丁目1-1",
                    lat: 34.6937, lng: 135.5023,
            prerequisites: [("预订去程机票", .before), ("预订大阪住宿", .before)])
        await b.add(parent: osaka, name: "大阪城天守阁", short: "大阪城", place: "中央区 · 大阪城公园",
                    address: "大阪府大阪市中央区大阪城1-1",
                    lat: 34.6873, lng: 135.5262, prerequisites: [("购买天守阁门票", .onsite)])
        await b.add(parent: osaka, name: "日本环球影城", short: "环球影城", place: "此花区 · 樱岛",
                    address: "大阪府大阪市此花区桜島2丁目1-33",
                    lat: 34.6654, lng: 135.4323,
                    prerequisites: [("购买指定日期入园门票", .before), ("抢购快速通关券", .early)])
        await b.add(parent: osaka, name: "道顿堀", place: "中央区 · 难波", address: "大阪府大阪市中央区道頓堀1丁目",
                    lat: 34.6687, lng: 135.5013)
        await b.add(parent: osaka, name: "海游馆", place: "港区 · 天保山", address: "大阪府大阪市港区海岸通1丁目1-10",
                    lat: 34.6545, lng: 135.4290,
                    prerequisites: [("网上预约入场时段", .before)])
        await b.add(parent: osaka, name: "梅田蓝天大厦空中庭园", short: "梅田空中庭园", place: "北区 · 梅田",
                    address: "大阪府大阪市北区大淀中1丁目1-88",
                    lat: 34.7053, lng: 135.4903, prerequisites: [("购买展望台门票", .onsite)])
        await b.add(parent: osaka, name: "通天阁", place: "浪速区 · 新世界", address: "大阪府大阪市浪速区恵美須東1丁目18-6",
                    lat: 34.6525, lng: 135.5063,
                    prerequisites: [("购买展望台门票", .onsite)])
        let tokyo = await b.add(
            parent: p.rootTaskId, name: "东京", place: "东京都 · 关东", address: "東京都千代田区丸の内1丁目",
                    lat: 35.6812, lng: 139.7671,
            prerequisites: [("预订东京住宿", .before), ("购买大阪→东京新干线车票", .onsite)])
        await b.add(parent: tokyo, name: "三鹰之森吉卜力美术馆", short: "吉卜力", place: "三鹰市 · 井之头公园",
                    address: "東京都三鷹市下連雀1丁目1-83",
                    lat: 35.6962, lng: 139.5704, prerequisites: [("抢购指定日期时段门票", .early)])
        await b.add(parent: tokyo, name: "涩谷 SKY", place: "涩谷区 · 涩谷站", address: "東京都渋谷区渋谷2丁目24-12",
                    lat: 35.6585, lng: 139.7022,
                    prerequisites: [("预约指定时段门票", .before)])
        await b.add(parent: tokyo, name: "teamLab Planets", short: "teamLab", place: "江东区 · 丰洲",
                    address: "東京都江東区豊洲6丁目1-16",
                    lat: 35.6491, lng: 139.7898, prerequisites: [("预约指定时段门票", .before)])
        await b.add(parent: tokyo, name: "浅草寺", place: "台东区 · 浅草", address: "東京都台東区浅草2丁目3-1",
                    lat: 35.7148, lng: 139.7967)
        await b.add(parent: tokyo, name: "东京塔", place: "港区 · 芝公园", address: "東京都港区芝公園4丁目2-8",
                    lat: 35.6586, lng: 139.7454,
                    prerequisites: [("购买展望台门票", .onsite)])
        let hokkaido = await b.add(
            parent: p.rootTaskId, name: "北海道", place: "札幌 · 北海道", address: "北海道札幌市北区北6条西4丁目",
                    lat: 43.0618, lng: 141.3545,
            prerequisites: [("预订东京→札幌机票", .before), ("预订回程机票", .before)])
        await b.add(parent: hokkaido, name: "大通公园", place: "札幌市 · 中央区", address: "北海道札幌市中央区大通西7丁目",
                    lat: 43.0600, lng: 141.3478)
        await b.add(parent: hokkaido, name: "小樽运河", short: "小樽", place: "小樽市", address: "北海道小樽市港町5",
                    lat: 43.1984, lng: 141.0020)
        await b.add(parent: hokkaido, name: "函馆山夜景", short: "函馆山", place: "函馆市", address: "北海道函館市元町19-7",
                    lat: 41.7590,
                    lng: 140.7044, prerequisites: [("购买缆车票", .onsite)])
        await b.seedKyotoNote()
        return b
    }

    /// Demo (`-demoWatchItem`): a run of 日本旅行 on 12月20日 whose 大阪 › 道顿堀 starts 19:00 and is watched; the
    /// tick found a forecast and one unseen item.
    public func seedDemoWatch() async {
        // Watches live on run steps: a run of the project starting that morning, with 道顿堀 fixed at 19:00.
        guard let p = projectList.first,
              let template = subtree(p.rootTaskId).first(where: { nodes[$0]?.summary.name == "道顿堀" })
        else { return }
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: tz, year: 2026, month: 12, day: 20)
        let startsAt = day.date!.addingTimeInterval(19 * 3600)
        guard let run = try? await startRun(p.id, startsAt: day.date!.addingTimeInterval(9 * 3600), name: nil),
              let id = copyOf(template, in: run.id)
        else { return }
        nodes[id]!.summary.startsAt = startsAt
        _ = try? await putWatch(id, lead: ._1m, keywords: ["道顿堀", "天气"])
        setWatchWeather(taskId: id, WatchWeather(
            asOf: Date(), at: startsAt, temperatureC: 4, precipitationChance: 0.7, conditionCode: "Rain",
            attributionUrl: "https://developer.apple.com/weatherkit/data-source-attribution/"))
        addWatchItem(
            taskId: id, keyword: "道顿堀", summary: "道顿堀戎桥周边 12 月 20 日晚举行跨年倒数活动，部分道路临时管制。",
            url: "https://www.nhk.or.jp/", source: "nhk.or.jp", publishedAt: Date().addingTimeInterval(-2 * 3600))
    }

    /// The spike's 京都 conversation: (start ms, speaker, text), about 6 s per line.
    static let kyotoLines: [(Int, String, String)] = [
        (0, "1", "下周去京都的行程我们定一下吧，我想第一天先去伏见稻荷大社。"),
        (6000, "2", "好啊，那我来订酒店，最好住在京都站附近，交通方便一点。"),
        (12000, "3", "伏见稻荷人很多，建议早上七点之前到，拍照比较清净。"),
        (19000, "1", "那就七点出发。之后去清水寺，中午在二年坂吃午饭。"),
        (25000, "2", "午饭要提前预约吗？我可以顺便查一下二年坂那家荞麦面店。"),
        (31000, "3", "要的，周末一般要排队。还有，岚山的小火车票也得提前在网上买。"),
        (38000, "1", "岚山放第二天吧。第二天上午小火车，下午去竹林和天龙寺。"),
        (44000, "2", "好，那小火车票我也一起买了，酒店和车票都交给我。"),
    ]

    /// What the language model makes of the 京都 conversation (the canvas's `ntExtract`): (chain, [(step, place,
    /// transcript line)]). Quotes point at those lines, wherever the recording put them.
    static let kyotoDraft: [(String, [(String, String, Int)])] = [
        ("京都第一天", [("伏见稻荷大社", "伏见稻荷大社", 0), ("清水寺", "清水寺", 3), ("二年坂吃午饭", "二年坂", 3)]),
        ("京都第二天", [("岚山小火车", "嵯峨野观光小火车", 6), ("竹林", "嵯峨野竹林", 6), ("天龙寺", "天龙寺", 6)]),
        ("订京都站附近的酒店", [("订京都站附近的酒店", "京都站", 1)]),
        ("预约二年坂荞麦面店", [("预约二年坂荞麦面店", "二年坂", 4)]),
    ]

    func kyotoChains(_ transcript: [TranscriptLine]) -> [Chain] {
        Self.kyotoDraft.map { name, steps in
            Chain(id: newId(), name: name, steps: steps.map { step, place, line in
                let l = transcript[line]
                return ChainStep(id: newId(), name: step, place: place, quote: Quote(startMs: l.startMs, endMs: l.endMs))
            })
        }
    }

    /// 京都讨论: the spike's 8-line, 3-speaker transcript (50.3 s), recorded in one segment.
    func seedKyotoNote() {
        let lines = Self.kyotoLines
        let created = DateComponents(
            calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "UTC"),
            year: 2026, month: 11, day: 20, hour: 9
        ).date!
        let transcript = lines.map { TranscriptLine(startMs: $0.0, endMs: $0.0 + 5800, text: $0.2, speaker: $0.1) }
        seed(Note(
            id: newId(), title: "京都讨论", locale: "zh-CN", durationMs: 50340, createdAt: created,
            hasTranscript: true, chainCount: 0, importedCount: 0, transcript: transcript,
            speakers: [Speaker(id: "1", name: "我"), Speaker(id: "2", name: "小林"), Speaker(id: "3", name: "3")],
            segments: [NoteSegment(index: 0, durationMs: 50340, uploaded: true)],
            extraction: .init(version: 0, chains: []), imported: []))
    }
}
