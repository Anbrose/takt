import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
import HTTPTypes

// Generated types (from packages/contract) under friendlier names.
public typealias Project = Components.Schemas.Project
public typealias Level = Components.Schemas.Level
public typealias TaskSummary = Components.Schemas.TaskSummary
public typealias Prerequisite = Components.Schemas.Prerequisite
public typealias Urgency = Components.Schemas.Urgency
public typealias Crumb = Components.Schemas.Crumb
public typealias CreateTaskBody = Components.Schemas.CreateTask
public typealias NewPrerequisite = Components.Schemas.NewPrerequisite
public typealias ProjectTree = Components.Schemas.ProjectTree
public typealias TreeTask = Components.Schemas.TreeTask
public typealias UpdateTaskBody = Components.Schemas.UpdateTask
public typealias UpdateProjectBody = Components.Schemas.UpdateProject
public typealias MoneyBody = Components.Schemas.Money
public typealias RatesBody = Components.Schemas.Rates
public typealias WatchView = Components.Schemas.WatchView
public typealias TaskWatch = Components.Schemas.TaskWatch
public typealias WatchItem = Components.Schemas.WatchItem
public typealias WatchWeather = Components.Schemas.WatchWeather
public typealias WatchBadge = Components.Schemas.WatchBadge
public typealias WatchLead = Components.Schemas.WatchLead
public typealias Run = Components.Schemas.Run
public typealias RunList = Components.Schemas.RunList
public typealias RunDetail = Components.Schemas.RunDetail
public typealias RunState = Components.Schemas.RunState
public typealias RunStep = Components.Schemas.RunStep
public typealias RunTask = Components.Schemas.RunTask
public typealias NextStep = Components.Schemas.NextStep
public typealias TaskPrerequisite = Components.Schemas.TaskPrerequisite
public typealias WatchList = Components.Schemas.WatchList
public typealias WatchListItem = Components.Schemas.WatchListItem

public typealias ProjectFile = Components.Schemas.ProjectFile
public typealias FileStep = Components.Schemas.FileStep
public typealias FileUrl = Components.Schemas.FileUrl

/// Task fields an edit can remove. The generated encoder drops nil, so a cleared field is sent
/// as an explicit JSON `null` instead (see `ClearFieldsMiddleware`).
public enum ClearableField: String, CaseIterable, Sendable {
    /// Both `lat` and `lng` (未定位).
    case location
    case durationMinutes
    case cost
    case startsAt

    var keys: [String] { self == .location ? ["lat", "lng"] : [rawValue] }
}

public typealias SearchResult = Components.Schemas.SearchResult

public typealias NoteSummary = Components.Schemas.NoteSummary
public typealias Note = Components.Schemas.Note
public typealias TranscriptLine = Components.Schemas.TranscriptLine
public typealias Speaker = Components.Schemas.Speaker
public typealias Chain = Components.Schemas.Chain
public typealias ChainStep = Components.Schemas.ChainStep
public typealias Quote = Components.Schemas.Quote
public typealias ImportedStep = Components.Schemas.ImportedStep
public typealias NoteSegment = Components.Schemas.NoteSegment
public typealias ImportPick = Components.Schemas.ImportPick
public typealias PickedPlace = Components.Schemas.PickedPlace
public typealias UploadTicket = Components.Schemas.UploadTicket
public typealias AudioUrls = Components.Schemas.AudioUrls
public typealias AudioSegmentURL = Components.Schemas.AudioUrls.SegmentsPayloadPayload

extension ImportPick {
    /// `places` is keyed by step id. The generator wraps that map in `PlacesPayload`; callers pass a plain dictionary.
    public init(chainId: String, stepIds: [String], places: [String: PickedPlace]) {
        self.init(
            chainId: chainId, stepIds: stepIds,
            places: places.isEmpty ? nil : PlacesPayload(additionalProperties: places)
        )
    }

    /// The picked places keyed by step id (empty when none).
    public var placesByStep: [String: PickedPlace] { places?.additionalProperties ?? [:] }
}

public enum BackendError: Error, Equatable, Sendable {
    /// The server answered with an ApiError (`code` is e.g. "version_conflict", "validation").
    case api(status: Int, code: String, message: String)
    /// A status the contract doesn't document.
    case unexpected(status: Int)

    public var code: String? {
        if case .api(_, let code, _) = self { return code }
        return nil
    }

    public var isVersionConflict: Bool {
        if case .api(409, "version_conflict", _) = self { return true }
        return false
    }
}

/// What the UI needs from the server. `LiveBackend` talks HTTP; tests use a fake.
public protocol TaktBackend: Sendable {
    func projects() async throws -> [Project]
    func createProject(name: String) async throws -> Project
    func renameProject(_ id: String, name: String) async throws -> Project
    /// Deletes the project and its whole task tree.
    func deleteProject(_ id: String) async throws
    func level(_ taskId: String) async throws -> Level
    func createTask(in parentId: String, _ body: CreateTaskBody) async throws -> TaskSummary
    func reorder(_ parentId: String, ids: [String], version: Int) async throws -> Level
    /// 左滑删除: removes the task and everything under it; returns the parent level.
    func deleteTask(_ id: String) async throws -> Level
    func setPrerequisite(_ id: String, done: Bool) async throws -> Prerequisite
    /// Moves a task under `parent`, before sibling `before` (else last). `from` and `to` are the same level
    /// when the parent is unchanged. Errors: 404 not_found; 400 root_task, move_into_self, cross_project, bad_before.
    func moveTask(_ id: String, to parent: String, before: String?) async throws -> (from: Level, to: Level)
    /// Case-insensitive substring search over projects, tasks and notes.
    func search(_ q: String) async throws -> SearchResult

    // Notes (录音笔记). Errors carry codes such as empty_transcript, extract_limit, budget_exceeded,
    // llm_failed, stale_draft, version_conflict.
    /// Newest first.
    func notes() async throws -> [NoteSummary]
    /// Idempotent on `id`: a retried create returns the same note.
    func createNote(id: String, title: String?, locale: String, createdAt: Date) async throws -> Note
    func note(_ id: String) async throws -> Note
    func updateNote(
        _ id: String, title: String?, durationMs: Int?, transcript: [TranscriptLine]?, speakers: [Speaker]?
    ) async throws -> Note
    func deleteNote(_ id: String) async throws
    func uploadTicket(note: String, segment: Int) async throws -> UploadTicket
    func completeSegment(note: String, segment: Int, durationMs: Int) async throws -> Note
    func noteAudio(_ id: String) async throws -> AudioUrls
    /// AI draft from the transcript. Returns the stored draft when the transcript is unchanged.
    func extract(note: String) async throws -> Note
    /// Replaces the draft; `version` is the one the edit was based on.
    func updateExtraction(note: String, version: Int, chains: [Chain]) async throws -> Note
    /// Writes the picked steps into the level `parent` (before its child `before`, else at the end);
    /// returns that level and the updated note.
    func importNote(_ id: String, parent: String, picks: [ImportPick], before: String?) async throws -> (level: Level, note: Note)
    /// Every task of the project (root included), parent-first then by position.
    func tree(_ projectId: String) async throws -> ProjectTree
    /// Fields set in `body` change; nil ones stay as they are; `clearing` ones are removed
    /// (a clear wins over a value for the same field).
    func updateTask(_ id: String, _ body: UpdateTaskBody, clearing: Set<ClearableField>) async throws -> TaskSummary
    func updateProject(_ id: String, _ body: UpdateProjectBody) async throws -> Project
    /// Units of each currency per 1 `base`. 503 `fx_unavailable` when there are none.
    func rates(base: String) async throws -> RatesBody

    // Watch (关注): news and weather collected before a task's start time.
    /// `watch` nil = not watching; `presetKeywords` are suggestions either way.
    func watch(_ taskId: String) async throws -> WatchView
    /// Starts or changes the watch. Keywords are deduped by the server.
    /// Errors: 409 no_starts_at, root_task, watch_limit; 400 validation; 404 not_found.
    func putWatch(_ taskId: String, lead: WatchLead, keywords: [String]) async throws -> WatchView
    /// Stops watching and drops the collected news.
    func deleteWatch(_ taskId: String) async throws -> WatchView
    /// Marks the collected news as seen (badge newCount back to 0).
    func seenWatch(_ taskId: String) async throws -> WatchView

    // Runs (执行): a project is a template; a run is a snapshot copy of its task tree.
    // Template tasks reject run-only writes (start time, completion, skip, prerequisite tick, watch) with
    // 409 template_only_in_run; a finished run rejects edits with 409 run_finished.
    /// Active (by start, ascending) and finished (by finish, newest first).
    func runs(_ projectId: String) async throws -> RunList
    /// 开始: copies the project's tree into a new run starting at `startsAt`. `name` nil = project name + M/D.
    /// Errors: 409 empty_project; 404 not_found.
    func startRun(_ projectId: String, startsAt: Date, name: String?) async throws -> Run
    func run(_ runId: String) async throws -> RunDetail
    /// Fields set change. `startsAt` shifts every fixed start in the run by the same amount; `finished`
    /// true ends the run, false reopens it. Errors: 409 run_finished (`startsAt` on a run finished
    /// after this call's own `finished`; nothing changes).
    func updateRun(_ runId: String, name: String?, startsAt: Date?, finished: Bool?) async throws -> RunDetail
    /// Deletes the run and its task tree; the project is untouched.
    func deleteRun(_ runId: String) async throws
    /// Every task of the run (root included), parent-first then by position.
    func runTree(_ runId: String) async throws -> ProjectTree
    /// 完成 a run leaf. Errors: 409 template_only_in_run, root_task, not_a_leaf.
    func complete(_ taskId: String) async throws -> RunDetail
    /// 上一项: a run leaf not done again (reopens a finished run).
    func reopen(_ taskId: String) async throws -> RunDetail
    /// 跳过 a run task (a stage skips everything below it).
    func skip(_ taskId: String) async throws -> RunDetail
    /// 恢复 a skipped run task (reopens a finished run).
    func unskip(_ taskId: String) async throws -> RunDetail
    /// Every watched task: upcoming soonest first, then ended (latest first).
    func watches() async throws -> [WatchListItem]

    // Files (文件区): photos kept with a project, each on at most one step per run.
    /// Newest first.
    func files(_ projectId: String) async throws -> [ProjectFile]
    /// Idempotent on `id`. The photo itself follows: `uploadTicket(file:)`, PUT, `completeFile`.
    func createFile(_ projectId: String, id: String, width: Int, height: Int) async throws -> ProjectFile
    func uploadTicket(file id: String) async throws -> UploadTicket
    /// 409 file_missing when storage doesn't have the photo.
    func completeFile(_ id: String) async throws -> ProjectFile
    /// A URL to read the photo for an hour. 409 file_missing before it is uploaded.
    func fileURL(_ id: String) async throws -> FileUrl
    /// Puts the file on a step of `run`, replacing its step there.
    /// Errors: 400 cross_tree; 409 root_task, not_a_leaf, run_finished; 404 not_found.
    func attachFile(_ id: String, run: String, task: String) async throws -> ProjectFile
    func detachFile(_ id: String, run: String) async throws -> ProjectFile
    func deleteFile(_ id: String) async throws
}

extension TaktBackend {
    public func importNote(_ id: String, parent: String, picks: [ImportPick]) async throws -> (level: Level, note: Note) {
        try await importNote(id, parent: parent, picks: picks, before: nil)
    }

    public func updateTask(_ id: String, _ body: UpdateTaskBody) async throws -> TaskSummary {
        try await updateTask(id, body, clearing: [])
    }
}

public struct LiveBackend: TaktBackend {
    let client: Client

    /// `token`: the deployed server's API_TOKEN, sent as `Authorization: Bearer …`. Nil for a local dev server.
    public init(baseURL: URL, token: String? = nil, transport: any ClientTransport = URLSessionTransport()) {
        // The server sends `2026-11-13T13:01:24.800Z` (JS toISOString); startsAt may also carry an offset.
        client = Client(
            serverURL: baseURL,
            configuration: Configuration(dateTranscoder: FlexibleISO8601()),
            transport: transport,
            middlewares: [ClearFieldsMiddleware()] + (token.map { [BearerToken(token: $0)] } ?? [])
        )
    }

    public func projects() async throws -> [Project] {
        switch try await client.listProjects() {
        case .ok(let r): return try r.body.json.projects
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func createProject(name: String) async throws -> Project {
        switch try await client.createProject(body: .json(.init(name: name))) {
        case .created(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func renameProject(_ id: String, name: String) async throws -> Project {
        switch try await client.updateProject(path: .init(projectId: id), body: .json(.init(name: name))) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func deleteProject(_ id: String) async throws {
        switch try await client.deleteProject(path: .init(projectId: id)) {
        case .ok: return
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func level(_ taskId: String) async throws -> Level {
        switch try await client.getLevel(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func createTask(in parentId: String, _ body: CreateTaskBody) async throws -> TaskSummary {
        switch try await client.createTask(path: .init(taskId: parentId), body: .json(body)) {
        case .created(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func reorder(_ parentId: String, ids: [String], version: Int) async throws -> Level {
        switch try await client.reorderLevel(
            path: .init(taskId: parentId), body: .json(.init(ids: ids, version: version))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func deleteTask(_ id: String) async throws -> Level {
        switch try await client.deleteTask(path: .init(taskId: id)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func setPrerequisite(_ id: String, done: Bool) async throws -> Prerequisite {
        switch try await client.updatePrerequisite(
            path: .init(prerequisiteId: id), body: .json(.init(done: done))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func moveTask(_ id: String, to parent: String, before: String?) async throws -> (from: Level, to: Level) {
        switch try await client.moveTask(
            path: .init(taskId: id), body: .json(.init(parentTaskId: parent, beforeTaskId: before))
        ) {
        case .ok(let r):
            let result = try r.body.json
            return (result.from, result.to)
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func search(_ q: String) async throws -> SearchResult {
        switch try await client.search(query: .init(q: q)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    // MARK: Notes

    public func notes() async throws -> [NoteSummary] {
        switch try await client.listNotes() {
        case .ok(let r): return try r.body.json.notes
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func createNote(id: String, title: String?, locale: String, createdAt: Date) async throws -> Note {
        switch try await client.createNote(
            body: .json(.init(id: id, title: title, locale: locale, createdAt: createdAt))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func note(_ id: String) async throws -> Note {
        switch try await client.getNote(path: .init(noteId: id)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func updateNote(
        _ id: String, title: String?, durationMs: Int?, transcript: [TranscriptLine]?, speakers: [Speaker]?
    ) async throws -> Note {
        let body = Components.Schemas.UpdateNote(
            title: title, durationMs: durationMs, transcript: transcript, speakers: speakers)
        switch try await client.updateNote(path: .init(noteId: id), body: .json(body)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func deleteNote(_ id: String) async throws {
        switch try await client.deleteNote(path: .init(noteId: id)) {
        case .ok: return
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func uploadTicket(note: String, segment: Int) async throws -> UploadTicket {
        switch try await client.uploadSegment(path: .init(noteId: note, index: segment)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func completeSegment(note: String, segment: Int, durationMs: Int) async throws -> Note {
        switch try await client.completeSegment(
            path: .init(noteId: note, index: segment), body: .json(.init(durationMs: durationMs))
        ) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func noteAudio(_ id: String) async throws -> AudioUrls {
        switch try await client.noteAudio(path: .init(noteId: id)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func extract(note: String) async throws -> Note {
        switch try await client.extractNote(path: .init(noteId: note)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .tooManyRequests(let r): throw err(429, try r.body.json)
        case .badGateway(let r): throw err(502, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func updateExtraction(note: String, version: Int, chains: [Chain]) async throws -> Note {
        switch try await client.updateExtraction(
            path: .init(noteId: note), body: .json(.init(version: version, chains: chains))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func importNote(
        _ id: String, parent: String, picks: [ImportPick], before: String?
    ) async throws -> (level: Level, note: Note) {
        switch try await client.importNote(
            path: .init(noteId: id), body: .json(.init(parentTaskId: parent, beforeTaskId: before, picks: picks))
        ) {
        case .ok(let r):
            let result = try r.body.json
            return (result.level, result.note)
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func tree(_ projectId: String) async throws -> ProjectTree {
        switch try await client.getProjectTree(path: .init(projectId: projectId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func updateTask(
        _ id: String, _ body: UpdateTaskBody, clearing: Set<ClearableField>
    ) async throws -> TaskSummary {
        let nulls = clearing.flatMap(\.keys)
        let output = try await ClearFieldsMiddleware.$nulls.withValue(nulls) {
            try await client.updateTask(path: .init(taskId: id), body: .json(body))
        }
        switch output {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func updateProject(_ id: String, _ body: UpdateProjectBody) async throws -> Project {
        switch try await client.updateProject(path: .init(projectId: id), body: .json(body)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func rates(base: String) async throws -> RatesBody {
        switch try await client.getRates(query: .init(base: base)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .serviceUnavailable(let r): throw err(503, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    // MARK: Watch

    public func watch(_ taskId: String) async throws -> WatchView {
        switch try await client.getWatch(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func putWatch(_ taskId: String, lead: WatchLead, keywords: [String]) async throws -> WatchView {
        switch try await client.putWatch(
            path: .init(taskId: taskId), body: .json(.init(lead: lead, keywords: keywords))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func deleteWatch(_ taskId: String) async throws -> WatchView {
        switch try await client.deleteWatch(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func seenWatch(_ taskId: String) async throws -> WatchView {
        switch try await client.seenWatch(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    // MARK: Runs

    public func runs(_ projectId: String) async throws -> RunList {
        switch try await client.listRuns(path: .init(projectId: projectId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func startRun(_ projectId: String, startsAt: Date, name: String?) async throws -> Run {
        switch try await client.startRun(
            path: .init(projectId: projectId), body: .json(.init(startsAt: startsAt, name: name))
        ) {
        case .created(let r): return try r.body.json.run
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func run(_ runId: String) async throws -> RunDetail {
        switch try await client.getRun(path: .init(runId: runId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func updateRun(_ runId: String, name: String?, startsAt: Date?, finished: Bool?) async throws -> RunDetail {
        switch try await client.updateRun(
            path: .init(runId: runId), body: .json(.init(name: name, startsAt: startsAt, finished: finished))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func deleteRun(_ runId: String) async throws {
        switch try await client.deleteRun(path: .init(runId: runId)) {
        case .ok: return
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func runTree(_ runId: String) async throws -> ProjectTree {
        switch try await client.getRunTree(path: .init(runId: runId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func complete(_ taskId: String) async throws -> RunDetail {
        switch try await client.completeTask(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func reopen(_ taskId: String) async throws -> RunDetail {
        switch try await client.reopenTask(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func skip(_ taskId: String) async throws -> RunDetail {
        switch try await client.skipTask(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func unskip(_ taskId: String) async throws -> RunDetail {
        switch try await client.unskipTask(path: .init(taskId: taskId)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func watches() async throws -> [WatchListItem] {
        switch try await client.listWatches() {
        case .ok(let r): return try r.body.json.items
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    // MARK: Files

    public func files(_ projectId: String) async throws -> [ProjectFile] {
        switch try await client.listFiles(path: .init(projectId: projectId)) {
        case .ok(let r): return try r.body.json.files
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func createFile(_ projectId: String, id: String, width: Int, height: Int) async throws -> ProjectFile {
        switch try await client.createFile(
            path: .init(projectId: projectId), body: .json(.init(id: id, width: width, height: height))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func uploadTicket(file id: String) async throws -> UploadTicket {
        switch try await client.uploadFile(path: .init(fileId: id)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func completeFile(_ id: String) async throws -> ProjectFile {
        switch try await client.completeFile(path: .init(fileId: id)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func fileURL(_ id: String) async throws -> FileUrl {
        switch try await client.fileUrl(path: .init(fileId: id)) {
        case .ok(let r): return try r.body.json
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func attachFile(_ id: String, run: String, task: String) async throws -> ProjectFile {
        switch try await client.attachFile(
            path: .init(fileId: id, runId: run), body: .json(.init(taskId: task))
        ) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func detachFile(_ id: String, run: String) async throws -> ProjectFile {
        switch try await client.detachFile(path: .init(fileId: id, runId: run)) {
        case .ok(let r): return try r.body.json
        case .badRequest(let r): throw err(400, try r.body.json)
        case .notFound(let r): throw err(404, try r.body.json)
        case .conflict(let r): throw err(409, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    public func deleteFile(_ id: String) async throws {
        switch try await client.deleteFile(path: .init(fileId: id)) {
        case .ok: return
        case .notFound(let r): throw err(404, try r.body.json)
        case .undocumented(let s, _): throw BackendError.unexpected(status: s)
        }
    }

    private func err(_ status: Int, _ e: Components.Schemas.ApiError) -> BackendError {
        .api(status: status, code: e.error, message: e.message)
    }
}

/// Accepts `…T13:01:24.800Z` and `…T10:00:00+09:00`; writes the server's form (UTC, milliseconds).
struct FlexibleISO8601: DateTranscoder {
    func encode(_ date: Date) throws -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    func decode(_ string: String) throws -> Date {
        if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return d }
        return try Date.ISO8601FormatStyle().parse(string)
    }
}

/// Adds `"field": null` to the updateTask body for the fields `LiveBackend.updateTask` clears.
/// Scoped with a task-local so no other request is touched.
struct BearerToken: ClientMiddleware {
    let token: String

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[.authorization] = "Bearer \(token)"
        return try await next(request, body, baseURL)
    }
}

struct ClearFieldsMiddleware: ClientMiddleware {
    @TaskLocal static var nulls: [String] = []

    func intercept(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let nulls = Self.nulls
        guard operationID == "updateTask", !nulls.isEmpty else { return try await next(request, body, baseURL) }
        let data = if let body { try await Data(collecting: body, upTo: 1 << 20) } else { Data() }
        var object = (data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        for key in nulls { object[key] = NSNull() }
        let patched = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        var request = request
        request.headerFields[.contentLength] = String(patched.count)
        return try await next(request, HTTPBody(patched), baseURL)
    }
}
