import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import TaktAPI

/// Feeds LiveBackend canned responses shaped exactly like the Node server's output.
private struct StubTransport: ClientTransport {
    let status: HTTPResponse.Status
    let json: String
    var recorder: Recorder?

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws
        -> (HTTPResponse, HTTPBody?)
    {
        if let recorder {
            let data = if let body { try await Data(collecting: body, upTo: 1 << 20) } else { Data() }
            await recorder.record(request, data)
        }
        var fields = HTTPFields()
        fields[.contentType] = "application/json"
        return (HTTPResponse(status: status, headerFields: fields), HTTPBody(json))
    }
}

/// What the client sent, for asserting request bodies.
private actor Recorder {
    var request: HTTPRequest?
    var body = Data()
    func record(_ r: HTTPRequest, _ b: Data) {
        request = r
        body = b
    }
}

private func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

private func backend(_ json: String, status: HTTPResponse.Status = .ok, recorder: Recorder? = nil) -> LiveBackend {
    LiveBackend(
        baseURL: URL(string: "http://test")!,
        transport: StubTransport(status: status, json: json, recorder: recorder)
    )
}

private let task = #"{"id":"t","name":"大阪城","short":"大阪城","place":"","address":"","lat":34.6873,"lng":135.5262,"completed":false,"prerequisites":[],"childCount":0,"durationMinutes":90,"cost":{"amount":"12.5","currency":"JPY"},"startsAt":"2026-12-01T10:00:00+09:00"}"#

@Test func decodesServerTimestampsWithMilliseconds() async throws {
    let b = backend(#"{"projects":[{"id":"ecf50ca9-d99c-41a0-9582-aea2b8a8a276","name":"日本旅行","rootTaskId":"9b35bfdc-9632-4e98-ae66-f259dcb6b4d7","currency":"CNY","timeZone":"Asia/Shanghai","createdAt":"2026-11-13T13:01:24.800Z"}]}"#)
    let projects = try await b.projects()
    #expect(projects.first?.name == "日本旅行")
}

@Test func decodesNullCoordinatesAsNil() async throws {
    let b = backend(#"{"projectId":"p","task":{"id":"t","name":"大阪"},"breadcrumb":[{"id":"t","name":"大阪"}],"version":3,"children":[{"id":"c","name":"新","short":"新","place":"","address":"","lat":null,"lng":null,"completed":false,"prerequisites":[],"childCount":0}]}"#)
    let level = try await b.level("t")
    #expect(level.children.first?.lat == nil)
    #expect(level.version == 3)
}

@Test func mapsApiErrorsToBackendError() async throws {
    let b = backend(#"{"error":"version_conflict","message":"This level changed since it was loaded"}"#, status: .conflict)
    await #expect(throws: BackendError.api(status: 409, code: "version_conflict", message: "This level changed since it was loaded")) {
        _ = try await b.reorder("t", ids: [], version: 0)
    }
}

@Test func decodesProjectTreeWithCostAndOffsetStartsAt() async throws {
    let b = backend(#"{"project":{"id":"p","name":"日本旅行","rootTaskId":"r","currency":"CNY","timeZone":"Asia/Tokyo","createdAt":"2026-11-13T13:01:24.800Z"},"tasks":[{"id":"r","name":"日本旅行","short":"日本旅行","place":"","address":"","lat":null,"lng":null,"completed":false,"prerequisites":[],"childCount":1,"durationMinutes":null,"cost":null,"startsAt":null,"parentId":null,"position":0},{"id":"t","name":"大阪城","short":"大阪城","place":"","address":"","lat":34.6873,"lng":135.5262,"completed":false,"prerequisites":[],"childCount":0,"durationMinutes":90,"cost":{"amount":"12.5","currency":"JPY"},"startsAt":"2026-12-01T10:00:00+09:00","parentId":"r","position":0}]}"#)
    let tree = try await b.tree("p")
    #expect(tree.project.timeZone == "Asia/Tokyo")
    #expect(tree.tasks.count == 2)
    #expect(tree.tasks[0].cost == nil)
    let t = tree.tasks[1]
    #expect(t.parentId == "r")
    #expect(t.cost == MoneyBody(amount: "12.5", currency: "JPY"))
    #expect(t.startsAt == Date(timeIntervalSince1970: 1_796_086_800)) // 2026-12-01T01:00:00Z
}

@Test func updateTaskSendsExplicitNullForClearedFields() async throws {
    let rec = Recorder()
    let b = backend(task, recorder: rec)
    let saved = try await b.updateTask("t", UpdateTaskBody(durationMinutes: 90), clearing: [.cost, .startsAt])
    #expect(saved.cost?.amount == "12.5")
    #expect(saved.startsAt == Date(timeIntervalSince1970: 1_796_086_800))
    let body = String(decoding: await rec.body, as: UTF8.self)
    #expect(body.contains(#""cost":null"#))
    #expect(body.contains(#""startsAt":null"#))
    let json = object(await rec.body)
    #expect(Set(json.keys) == ["durationMinutes", "cost", "startsAt"]) // untouched fields omitted
    #expect(json["durationMinutes"] as? Int == 90)
    let req = await rec.request
    #expect(req?.method == .patch)
    #expect(req?.path == "/tasks/t")
    #expect(req?.headerFields[.contentLength] == String(await rec.body.count))
}

@Test func updateTaskClearingLocationNullsBothCoordinates() async throws {
    let rec = Recorder()
    let b = backend(task, recorder: rec)
    _ = try await b.updateTask("t", UpdateTaskBody(place: ""), clearing: [.location])
    let json = object(await rec.body)
    #expect(Set(json.keys) == ["place", "lat", "lng"])
    #expect(json["lat"] is NSNull)
    #expect(json["lng"] is NSNull)
}

@Test func updateTaskWithoutClearingOmitsNil() async throws {
    let rec = Recorder()
    let b = backend(task, recorder: rec)
    _ = try await b.updateTask("t", UpdateTaskBody(cost: MoneyBody(amount: "12.5", currency: "JPY")))
    let json = object(await rec.body)
    #expect(Set(json.keys) == ["cost"])
}

@Test func decodesRates() async throws {
    let rec = Recorder()
    let b = backend(#"{"base":"CNY","date":"2026-11-21","rates":{"CNY":1,"JPY":20.5,"USD":0.14}}"#, recorder: rec)
    let r = try await b.rates(base: "CNY")
    #expect(r.base == "CNY")
    #expect(r.rates.additionalProperties["JPY"] == 20.5)
    #expect(await rec.request?.path == "/fx?base=CNY")
}

@Test func ratesUnavailableIsAnApiError() async throws {
    let b = backend(#"{"error":"fx_unavailable","message":"Exchange rates are unavailable"}"#, status: .serviceUnavailable)
    await #expect(throws: BackendError.api(status: 503, code: "fx_unavailable", message: "Exchange rates are unavailable")) {
        _ = try await b.rates(base: "CNY")
    }
}
