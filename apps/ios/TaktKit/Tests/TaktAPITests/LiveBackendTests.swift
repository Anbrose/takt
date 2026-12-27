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

private let task = #"{"id":"t","name":"大阪城","short":"大阪城","place":"","address":"","lat":34.6873,"lng":135.5262,"completed":false,"skipped":false,"prerequisites":[],"childCount":0,"durationMinutes":90,"cost":{"amount":"12.5","currency":"JPY"},"startsAt":"2026-12-01T10:00:00+09:00","watch":null,"watchBelow":false}"#

@Test func decodesServerTimestampsWithMilliseconds() async throws {
    let b = backend(#"{"projects":[{"id":"ecf50ca9-d99c-41a0-9582-aea2b8a8a276","name":"日本旅行","rootTaskId":"9b35bfdc-9632-4e98-ae66-f259dcb6b4d7","currency":"CNY","timeZone":"Asia/Shanghai","activeRuns":0,"createdAt":"2026-11-13T13:01:24.800Z","watchNews":false}]}"#)
    let projects = try await b.projects()
    #expect(projects.first?.name == "日本旅行")
}

@Test func decodesNullCoordinatesAsNil() async throws {
    let b = backend(#"{"projectId":"p","task":{"id":"t","name":"大阪"},"breadcrumb":[{"id":"t","name":"大阪"}],"version":3,"children":[{"id":"c","name":"新","short":"新","place":"","address":"","lat":null,"lng":null,"completed":false,"skipped":false,"prerequisites":[],"childCount":0,"watchBelow":false}]}"#)
    let level = try await b.level("t")
    #expect(level.children.first?.lat == nil)
    #expect(level.version == 3)
}

/// An installed build must decode responses from a newer server (extra keys) and an older one (no watch keys).
@Test func toleratesUnknownAndMissingResponseKeys() async throws {
    let newer = backend(#"{"projects":[{"id":"p","name":"日本旅行","rootTaskId":"r","currency":"CNY","timeZone":"Asia/Shanghai","activeRuns":0,"createdAt":"2026-11-13T13:01:24.800Z","watchNews":true,"futureKey":{"x":1}}],"alsoNew":true}"#)
    #expect(try await newer.projects().first?.watchNews == true)

    let projects = backend(#"{"projects":[{"id":"p","name":"日本旅行","rootTaskId":"r","currency":"CNY","timeZone":"Asia/Shanghai","activeRuns":0,"createdAt":"2026-11-13T13:01:24.800Z","futureKey":{"x":1}}],"alsoNew":true}"#)
    let p = try await projects.projects()
    #expect(p.first?.name == "日本旅行")
    #expect(p.first?.watchNews == nil)

    let level = backend(#"{"projectId":"p","task":{"id":"t","name":"大阪","extra":1},"breadcrumb":[{"id":"t","name":"大阪"}],"version":3,"children":[{"id":"c","name":"新","short":"新","place":"","address":"","lat":null,"lng":null,"completed":false,"skipped":false,"prerequisites":[],"childCount":0,"futureKey":"x"}]}"#)
    let child = try #require(try await level.level("t").children.first)
    #expect(child.name == "新")
    #expect(child.watch == nil && child.watchBelow == nil)
}

@Test func mapsApiErrorsToBackendError() async throws {
    let b = backend(#"{"error":"version_conflict","message":"This level changed since it was loaded"}"#, status: .conflict)
    await #expect(throws: BackendError.api(status: 409, code: "version_conflict", message: "This level changed since it was loaded")) {
        _ = try await b.reorder("t", ids: [], version: 0)
    }
}

private let noteJSON = #"{"id":"5f1c7a0e-4e0b-4a3a-9d7e-0c6f2f8f1a11","title":"2026-11-24 09:00","locale":"zh-CN","durationMs":50340,"createdAt":"2026-11-24T09:00:00.000Z","hasTranscript":true,"chainCount":1,"importedCount":1,"transcript":[{"startMs":0,"endMs":5800,"text":"下周去京都","speaker":"1"},{"startMs":6000,"endMs":11800,"text":"好","speaker":null}],"speakers":[{"id":"1","name":"我"}],"segments":[{"index":0,"durationMs":50340,"uploaded":true}],"extraction":{"version":2,"chains":[{"id":"0b6c1f0e-1111-4222-8333-444455556666","name":"京都","steps":[{"id":"0b6c1f0e-1111-4222-8333-777788889999","name":"订酒店","place":null,"quote":{"startMs":6000,"endMs":11800}}]}]},"imported":[{"stepId":"0b6c1f0e-1111-4222-8333-aaaabbbbcccc","chainName":"京都","stepName":"买车票","taskId":"0b6c1f0e-1111-4222-8333-ddddeeeeffff","parentTaskId":"0b6c1f0e-1111-4222-8333-000011112222","importedAt":"2026-11-24T10:15:30.123Z"}]}"#

@Test func decodesANote() async throws {
    let n = try await backend(noteJSON).note("5f1c7a0e-4e0b-4a3a-9d7e-0c6f2f8f1a11")
    #expect(n.durationMs == 50340)
    #expect(n.transcript.map(\.speaker) == ["1", nil])
    #expect(n.extraction.version == 2)
    #expect(n.extraction.chains[0].steps[0].place == nil)
    #expect(n.imported[0].stepId == "0b6c1f0e-1111-4222-8333-aaaabbbbcccc")
}

@Test func decodesAnImportResult() async throws {
    let level = #"{"projectId":"p","task":{"id":"t","name":"京都"},"breadcrumb":[{"id":"t","name":"京都"}],"version":4,"children":[]}"#
    let b = backend(#"{"level":\#(level),"note":\#(noteJSON)}"#)
    let r = try await b.importNote("n", parent: "t", picks: [ImportPick(chainId: "c", stepIds: ["s"], places: [:])])
    #expect(r.level.version == 4)
    #expect(r.note.importedCount == 1)
}

@Test func decodesAudioUrls() async throws {
    let b = backend(#"{"segments":[{"index":0,"durationMs":1000,"url":"https://storage.example/a.m4a","expiresAt":"2026-11-24T10:00:00.000Z"}]}"#)
    let urls = try await b.noteAudio("n")
    #expect(urls.segments.first?.url == "https://storage.example/a.m4a")
}

@Test func mapsExtractLimitToItsCode() async throws {
    let b = backend(#"{"error":"extract_limit","message":"Extraction limit for this note reached"}"#, status: .tooManyRequests)
    await #expect(throws: BackendError.api(status: 429, code: "extract_limit", message: "Extraction limit for this note reached")) {
        _ = try await b.extract(note: "n")
    }
}

@Test func importPickWrapsPlacesAsADictionary() throws {
    let place = PickedPlace(place: "伏见稻荷大社", address: "京都", lat: 34.97, lng: 135.77)
    let pick = ImportPick(chainId: "c", stepIds: ["s"], places: ["s": place])
    #expect(pick.placesByStep["s"] == place)
    let json = String(decoding: try JSONEncoder().encode(pick), as: UTF8.self)
    #expect(json.contains(#""places":{"s":{"#))
    #expect(ImportPick(chainId: "c", stepIds: ["s"], places: [:]).places == nil)
}
@Test func decodesProjectTreeWithCostAndOffsetStartsAt() async throws {
    let b = backend(#"{"project":{"id":"p","name":"日本旅行","rootTaskId":"r","currency":"CNY","timeZone":"Asia/Tokyo","activeRuns":0,"createdAt":"2026-11-13T13:01:24.800Z","watchNews":false},"tasks":[{"id":"r","name":"日本旅行","short":"日本旅行","place":"","address":"","lat":null,"lng":null,"completed":false,"skipped":false,"prerequisites":[],"childCount":1,"durationMinutes":null,"cost":null,"startsAt":null,"watch":null,"watchBelow":false,"parentId":null,"position":0},{"id":"t","name":"大阪城","short":"大阪城","place":"","address":"","lat":34.6873,"lng":135.5262,"completed":false,"skipped":false,"prerequisites":[],"childCount":0,"durationMinutes":90,"cost":{"amount":"12.5","currency":"JPY"},"startsAt":"2026-12-01T10:00:00+09:00","watch":null,"watchBelow":false,"parentId":"r","position":0}]}"#)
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

@Test func sendsBearerTokenOnlyWhenGiven() async throws {
    let rec = Recorder()
    let json = #"{"projects":[]}"#
    _ = try await LiveBackend(
        baseURL: URL(string: "http://test")!, token: "s3cret",
        transport: StubTransport(status: .ok, json: json, recorder: rec)
    ).projects()
    #expect(await rec.request?.headerFields[.authorization] == "Bearer s3cret")
    _ = try await backend(json, recorder: rec).projects()
    #expect(await rec.request?.headerFields[.authorization] == nil)
}

// MARK: Runs

extension Recorder {
    /// "METHOD path" of the last request.
    func call() -> String { "\(request?.method.rawValue ?? "-") \(request?.path ?? "-")" }
}

private let runJSON = #"{"id":"run1","projectId":"p","name":"日本旅行 12/20","rootTaskId":"rr","startsAt":"2026-12-20T01:00:00.000Z","finishedAt":null,"createdAt":"2026-12-06T09:00:00.000Z","done":1,"total":3,"watchNews":false}"#
private let stepJSON = #"{"task":{"id":"s2","name":"道顿堀","place":"难波","address":"","lat":34.6687,"lng":135.5013,"prerequisites":[]},"path":[{"id":"o","name":"大阪"}]}"#
private let detailJSON = #"{"run":\#(runJSON),"state":{"projectId":"p","runId":"run1","total":3,"index":1,"finished":false,"current":\#(stepJSON),"next":{"step":{"task":{"id":"s3","name":"浅草寺","place":"","address":"","lat":null,"lng":null,"prerequisites":[{"id":"q","action":"买票","urgency":"before","done":false}]},"path":[{"id":"t","name":"东京"}]},"km":null,"stage":{"from":{"id":"o","name":"大阪"},"to":{"id":"t","name":"东京"}},"prerequisites":[{"taskId":"s3","taskName":"浅草寺","prerequisite":{"id":"q","action":"买票","urgency":"before","done":false}}]},"later":[],"previousTaskId":"s1"}}"#

@Test func startRunSendsTheStartAndDecodesTheRun() async throws {
    let rec = Recorder()
    let b = backend(#"{"run":\#(runJSON)}"#, status: .created, recorder: rec)
    let run = try await b.startRun("p", startsAt: Date(timeIntervalSince1970: 1_797_728_400), name: nil)
    #expect(run.id == "run1" && run.rootTaskId == "rr" && run.finishedAt == nil && run.done == 1)
    #expect(await rec.call() == "POST /projects/p/runs")
    let json = object(await rec.body)
    #expect(Set(json.keys) == ["startsAt"]) // no name = the server's default
    #expect(json["startsAt"] as? String == "2026-12-20T01:00:00.000Z")
}

@Test func emptyProjectIsAnApiError() async throws {
    let b = backend(#"{"error":"empty_project","message":"Add a step before starting the project"}"#, status: .conflict)
    await #expect(throws: BackendError.api(status: 409, code: "empty_project", message: "Add a step before starting the project")) {
        _ = try await b.startRun("p", startsAt: Date(), name: "x")
    }
}

@Test func decodesRunsAndDetail() async throws {
    let list = try await backend(#"{"active":[\#(runJSON)],"finished":[]}"#).runs("p")
    #expect(list.active.map(\.id) == ["run1"] && list.finished.isEmpty)
    let d = try await backend(detailJSON).run("run1")
    #expect(d.state.current?.task.id == "s2" && d.state.current?.path.map(\.name) == ["大阪"])
    #expect(d.state.next?.stage?.to?.id == "t" && d.state.next?.km == nil)
    #expect(d.state.next?.prerequisites.first?.taskName == "浅草寺")
    #expect(d.state.previousTaskId == "s1")
}

@Test func runStateCallsHitTheirRoutes() async throws {
    let rec = Recorder()
    let b = backend(detailJSON, recorder: rec)
    _ = try await b.complete("s2")
    #expect(await rec.call() == "POST /tasks/s2/complete")
    _ = try await b.reopen("s1")
    #expect(await rec.call() == "DELETE /tasks/s1/complete")
    _ = try await b.skip("s2")
    #expect(await rec.call() == "POST /tasks/s2/skip")
    _ = try await b.unskip("s2")
    #expect(await rec.call() == "DELETE /tasks/s2/skip")
}

@Test func updateRunSendsOnlyGivenFields() async throws {
    let rec = Recorder()
    let b = backend(detailJSON, recorder: rec)
    _ = try await b.updateRun("run1", name: nil, startsAt: nil, finished: true)
    #expect(await rec.call() == "PATCH /runs/run1")
    #expect(object(await rec.body) as NSDictionary == ["finished": true] as NSDictionary)
}

@Test func templateOnlyWritesMapToTheirCode() async throws {
    let b = backend(#"{"error":"template_only_in_run","message":"Only tasks of a run carry times, progress and watches"}"#, status: .conflict)
    await #expect(throws: BackendError.api(status: 409, code: "template_only_in_run", message: "Only tasks of a run carry times, progress and watches")) {
        _ = try await b.complete("t")
    }
    await #expect(throws: BackendError.api(status: 409, code: "template_only_in_run", message: "Only tasks of a run carry times, progress and watches")) {
        _ = try await b.setPrerequisite("q", done: true)
    }
    let finished = backend(#"{"error":"template_step","message":"copied"}"#, status: .conflict)
    await #expect(throws: BackendError.api(status: 409, code: "template_step", message: "copied")) {
        _ = try await finished.deleteTask("t")
    }
}

@Test func runTreeCarriesTheRunId() async throws {
    let rec = Recorder()
    let b = backend(#"{"project":{"id":"p","name":"日本旅行","rootTaskId":"r","currency":"CNY","timeZone":"Asia/Tokyo","createdAt":"2026-11-13T13:01:24.800Z","watchNews":false,"activeRuns":1},"runId":"run1","tasks":[{"id":"rr","name":"日本旅行","short":"日本旅行","place":"","address":"","lat":null,"lng":null,"completed":false,"skipped":false,"prerequisites":[],"childCount":0,"durationMinutes":null,"cost":null,"startsAt":"2026-12-20T01:00:00.000Z","watch":null,"watchBelow":false,"parentId":null,"position":0}]}"#, recorder: rec)
    let tree = try await b.runTree("run1")
    #expect(tree.runId == "run1" && tree.project.activeRuns == 1)
    #expect(await rec.request?.path == "/runs/run1/tree")
    _ = try await backend(#"{"id":"run1"}"#, recorder: rec).deleteRun("run1")
    #expect(await rec.call() == "DELETE /runs/run1")
}

@Test func attachingAFileHitsItsRouteAndDecodes() async throws {
    let id = "11111111-1111-4111-8111-111111111111", run = "22222222-2222-4222-8222-222222222222"
    let task = "33333333-3333-4333-8333-333333333333"
    let rec = Recorder()
    let json = """
    {"id":"\(id)","projectId":"\(run)","width":1200,"height":1600,"uploaded":true,
     "createdAt":"2026-12-27T01:02:03.004Z","steps":[{"runId":"\(run)","taskId":"\(task)","taskName":"东京塔"}]}
    """
    let f = try await backend(json, recorder: rec).attachFile(id, run: run, task: task)
    #expect(f.uploaded && f.steps.map(\.taskName) == ["东京塔"])
    let request = await rec.request
    #expect(request?.method == .put && request?.path == "/files/\(id)/steps/\(run)")
    #expect(object(await rec.body)["taskId"] as? String == task)
}

@Test func aMissingPhotoIsAnApiError() async throws {
    let b = backend(#"{"error":"file_missing","message":"x"}"#, status: .conflict)
    await #expect(throws: BackendError.api(status: 409, code: "file_missing", message: "x")) { try await b.fileURL("a") }
}
