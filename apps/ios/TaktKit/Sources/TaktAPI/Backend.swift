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
    /// Every task of the project (root included), parent-first then by position.
    func tree(_ projectId: String) async throws -> ProjectTree
    /// Fields set in `body` change; nil ones stay as they are; `clearing` ones are removed
    /// (a clear wins over a value for the same field).
    func updateTask(_ id: String, _ body: UpdateTaskBody, clearing: Set<ClearableField>) async throws -> TaskSummary
    func updateProject(_ id: String, _ body: UpdateProjectBody) async throws -> Project
    /// Units of each currency per 1 `base`. 503 `fx_unavailable` when there are none.
    func rates(base: String) async throws -> RatesBody
}

extension TaktBackend {
    public func updateTask(_ id: String, _ body: UpdateTaskBody) async throws -> TaskSummary {
        try await updateTask(id, body, clearing: [])
    }
}

public struct LiveBackend: TaktBackend {
    let client: Client

    public init(baseURL: URL, transport: any ClientTransport = URLSessionTransport()) {
        // The server sends `2026-11-13T13:01:24.800Z` (JS toISOString); startsAt may also carry an offset.
        client = Client(
            serverURL: baseURL,
            configuration: Configuration(dateTranscoder: FlexibleISO8601()),
            transport: transport,
            middlewares: [ClearFieldsMiddleware()]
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
