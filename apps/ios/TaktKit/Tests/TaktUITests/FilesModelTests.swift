import CoreGraphics
import Foundation
import ImageIO
import Testing
import TaktAPI
import TaktNotes
import UniformTypeIdentifiers
@testable import TaktUI

private struct Offline: Error {}

/// Counts uploads; fails while `down`.
private actor Uploads: SegmentUploading {
    private(set) var count = 0
    private(set) var cancelled = 0
    private(set) var started = 0
    var down = false
    var slow = false
    func set(down: Bool) { self.down = down }
    func set(slow: Bool) { self.slow = slow }
    func upload(_ file: URL, to sessionURL: URL) async throws {
        if down { throw Offline() }
        started += 1
        if slow {
            do { try await Task.sleep(for: .seconds(5)) } catch {
                cancelled += 1
                throw error
            }
        }
        count += 1
    }
}

private func photo(_ w: Int = 40, _ h: Int = 30, properties: [CFString: Any] = [:]) -> Data {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, properties as CFDictionary)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// 日本: 大阪 › (大阪城, 道顿堀), 浅草寺; one run.
@MainActor
private struct World {
    let b = InMemoryBackend()
    let uploads = Uploads()
    let store = FileStore(root: FileManager.default.temporaryDirectory.appending(path: "files-test-\(UUID().uuidString)"))
    let project: Project
    let run: Run
    let castle: String
    let asakusa: String
    let hub: FilesHub
    let m: FilesModel

    init() async throws {
        let p = try await b.createProject(name: "日本")
        let osaka = await b.add(parent: p.rootTaskId, name: "大阪")
        let c = await b.add(parent: osaka, name: "大阪城")
        await b.add(parent: osaka, name: "道顿堀")
        let a = await b.add(parent: p.rootTaskId, name: "浅草寺")
        project = p
        run = try await b.startRun(p.id, startsAt: Date(timeIntervalSince1970: 1_800_000_000), name: nil)
        castle = try #require(await b.copyOf(c, in: run.id))
        asakusa = try #require(await b.copyOf(a, in: run.id))
        hub = Self.hub(b, store, uploads)
        m = hub.model(p.id)
    }

    static func hub(_ b: InMemoryBackend, _ store: FileStore, _ uploads: Uploads) -> FilesHub {
        FilesHub(backend: b, store: store, uploader: uploads, download: { _ in photo(8, 8) })
    }

    /// The app launched again over the same disk and server.
    func relaunched() -> FilesModel { Self.hub(b, store, uploads).model(project.id) }
}

@MainActor
@Suite struct FilesModelTests {
    @Test func offlinePhotosShowAtOnceAndUploadOnceLater() async throws {
        let w = try await World()
        await w.uploads.set(down: true)
        let first = try #require(await w.m.add(photo()))
        let second = try #require(await w.m.add(photo(30, 40)))
        #expect(w.m.files.map(\.id) == [second, first])
        #expect(w.m.files[0].width == 30 && w.m.files[0].height == 40)
        await w.m.sync()
        #expect(w.m.pending)

        // The next launch still shows them, and sends each once.
        await w.uploads.set(down: false)
        let hub = World.hub(w.b, w.store, w.uploads)
        let again = hub.model(w.project.id)
        #expect(again.files.map(\.id) == [second, first] && again.local.count == 2)
        await hub.resume()
        await hub.resume()
        #expect(!again.pending)
        #expect(await w.uploads.count == 2)
        let server = try await w.b.files(w.project.id)
        #expect(server.map(\.id) == [second, first] && server.allSatisfy { $0.uploaded })
    }

    @Test func aFailedCreateKeepsThePhoto() async throws {
        let w = try await World()
        await w.b.failNextCall(with: Offline(), on: "createFile")
        let id = try #require(await w.m.add(photo()))
        await w.m.sync()
        await w.m.load()
        #expect(w.m.files.map(\.id) == [id] && !w.m.pending)
    }

    @Test func notAnImageIsRefused() async throws {
        let w = try await World()
        #expect(await w.m.add(Data("no".utf8)) == nil)
        #expect(w.m.files.isEmpty && w.m.notice == "添加失败")
    }

    @Test func attachesBeforeTheUploadAndMovesWithinTheRun() async throws {
        let w = try await World()
        await w.uploads.set(down: true)
        let id = try #require(await w.m.add(photo()))
        #expect(await w.m.setStep(id, run: w.run.id, to: (w.castle, "大阪城")))
        #expect(w.m.files(on: w.castle).map(\.id) == [id])
        #expect(try await w.b.files(w.project.id).first?.steps.map(\.taskId) == [w.castle])
        await w.m.setStep(id, run: w.run.id, to: (w.asakusa, "浅草寺"))
        #expect(w.m.files(on: w.castle).isEmpty && w.m.file(id)?.steps.map(\.taskName) == ["浅草寺"])
        await w.m.setStep(id, run: w.run.id, to: nil)
        #expect(w.m.file(id)?.steps == [])
        #expect(try await w.b.files(w.project.id).first?.steps == [])
    }

    @Test func aRefusedStepGoesBack() async throws {
        let w = try await World()
        let id = try #require(await w.m.add(photo()))
        await w.m.setStep(id, run: w.run.id, to: (w.castle, "大阪城"))
        await w.b.failNextCall(with: Offline(), on: "attachFile")
        #expect(await w.m.setStep(id, run: w.run.id, to: (w.asakusa, "浅草寺")) == false)
        #expect(w.m.file(id)?.steps.map(\.taskId) == [w.castle] && w.m.notice == "保存失败")
    }

    @Test func deleteGoesEverywhereOrComesBack() async throws {
        let w = try await World()
        let id = try #require(await w.m.add(photo()))
        await w.m.sync()
        await w.m.load()
        await w.b.failNextCall(with: Offline(), on: "deleteFile")
        await w.m.delete(id)
        #expect(w.m.files.map(\.id) == [id] && w.m.notice == "删除失败" && w.store.hasPhoto(id, in: w.project.id))
        await w.m.delete(id)
        #expect(w.m.files.isEmpty && !w.store.hasPhoto(id, in: w.project.id))
        #expect(try await w.b.files(w.project.id).isEmpty)
    }

    /// The server made the row but its reply was lost: deleting here deletes it there too, now or later.
    @Test func aPhotoWhoseCreateReplyWasLostStaysDeleted() async throws {
        let w = try await World()
        await w.b.failNextCall(with: Offline(), on: "createFile")
        let id = try #require(await w.m.add(photo()))
        await w.m.sync()
        await w.uploads.set(down: true)
        _ = try await w.b.createFile(w.project.id, id: id, width: 40, height: 30)
        #expect(w.m.file(id)?.created == false)
        await w.b.failNextCall(with: Offline(), on: "deleteFile")
        await w.m.delete(id)
        // Another launch, the server unreachable for the first try: it is not listed, and goes in the end.
        let again = w.relaunched()
        await again.load()
        await again.sync()
        #expect(again.files.isEmpty && !again.pending)
        #expect(try await w.b.files(w.project.id).isEmpty)
    }

    private func uploading(_ w: World) async throws -> String {
        await w.uploads.set(slow: true)
        let id = try #require(await w.m.add(photo()))
        for _ in 0..<200 where await w.uploads.started == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await w.uploads.started == 1)
        return id
    }

    @Test func deletingStopsTheUploadFirst() async throws {
        let w = try await World()
        let id = try await uploading(w)
        await w.m.delete(id)
        #expect(await w.uploads.cancelled == 1)
        #expect(await w.uploads.count == 0)
        #expect(try await w.b.files(w.project.id).isEmpty)
    }

    @Test func deletingTheProjectStopsTheUploadOrResumesIt() async throws {
        let w = try await World()
        let app = AppModel(backend: w.b, files: w.hub)
        await app.start()
        _ = try await uploading(w)
        await w.b.failNextCall(with: Offline(), on: "deleteProject")
        await w.uploads.set(slow: false)
        await app.deleteProject(w.project.id)
        await w.m.sync()
        #expect(await w.uploads.cancelled == 1)
        #expect(await w.uploads.count == 1)
        #expect(!w.m.pending && w.m.files.count == 1)
        await app.deleteProject(w.project.id)
        #expect(w.store.projects().isEmpty)
    }

    @Test func quickStepChangesEndWhereThePhoneDoes() async throws {
        let w = try await World()
        let id = try #require(await w.m.add(photo()))
        await w.m.sync()
        await w.m.setStep(id, run: w.run.id, to: (w.castle, "大阪城"))
        // Both refused: back to the step the server has, not the one in between.
        let run = w.run.id, asakusa = w.asakusa, m = w.m
        await w.b.failNextCall(with: Offline(), on: "attachFile")
        let a = Task { await m.setStep(id, run: run, to: (asakusa, "浅草寺")) }
        await Task.yield()
        let b = Task { await m.setStep(id, run: run, to: nil) }
        #expect(await a.value == false)
        #expect(await b.value)
        #expect(w.m.file(id)?.steps == [])
        #expect(try await w.b.files(w.project.id).first?.steps == [])
    }

    @Test func aStepThatGetsStepsKeepsItsPhotosOnThem() async throws {
        let w = try await World()
        let id = try #require(await w.m.add(photo()))
        await w.m.setStep(id, run: w.run.id, to: (w.castle, "大阪城"))
        let inner = await w.b.add(parent: w.castle, name: "天守阁")
        let steps = RunModel.steps(try await w.b.runTree(w.run.id), current: nil, travel: TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil))
        let step = try #require(steps.first { $0.id == inner })
        #expect(w.m.files(on: step.id, within: step.within).map(\.id) == [id])
        let other = try #require(steps.first { $0.name == "道顿堀" })
        #expect(w.m.files(on: other.id, within: other.within).isEmpty)
    }

    @Test func aSecondFingerDoesNotMoveTheLiftedPhoto() async throws {
        let w = try await World()
        let first = try #require(await w.m.add(photo())), second = try #require(await w.m.add(photo()))
        let t = StepTargets(projectId: w.project.id, backend: w.b)
        await t.load()
        let drag = FilesDrag(files: w.m, targets: t)
        drag.lift(first, at: .zero)
        drag.lift(second, at: CGPoint(x: 9, y: 9))
        drag.move(second, to: CGPoint(x: 50, y: 50))
        drag.end(second, released: true, home: nil)
        #expect(drag.id == first && drag.phase == .follow && drag.point == .zero)
    }

    @Test func downloadsWhatAnotherPhoneAddedAndDropsWhatItDeleted() async throws {
        let w = try await World()
        let id = "aaaaaaaa-0000-4000-8000-000000000001"
        _ = try await w.b.createFile(w.project.id, id: id, width: 8, height: 8)
        _ = try await w.b.uploadTicket(file: id)
        _ = try await w.b.completeFile(id)
        await w.m.load()
        #expect(w.m.local == [id] && w.store.hasPhoto(id, in: w.project.id))
        // Offline now: the next launch still has it.
        await w.b.failNextCall(with: Offline(), on: "files")
        let again = w.relaunched()
        await again.load()
        #expect(again.files.map(\.id) == [id] && again.local == [id])
        try await w.b.deleteFile(id)
        await again.load()
        #expect(again.files.isEmpty && !w.store.hasPhoto(id, in: w.project.id))
    }

    @Test func aStaleListDoesNotUndoAChange() async throws {
        let w = try await World()
        let id = try #require(await w.m.add(photo()))
        await w.m.sync()
        await w.b.delayNextCall(on: "files", by: .milliseconds(150))
        async let load: Void = w.m.load()
        try await Task.sleep(for: .milliseconds(50))
        await w.m.setStep(id, run: w.run.id, to: (w.castle, "大阪城"))
        await load
        #expect(w.m.file(id)?.steps.map(\.taskId) == [w.castle])
    }

    @Test func deletingTheProjectClearsItsPhotos() async throws {
        let w = try await World()
        let app = AppModel(backend: w.b, files: w.hub)
        await app.start()
        let id = try #require(await w.m.add(photo()))
        await w.m.sync()
        await app.deleteProject(w.project.id)
        #expect(!w.store.hasPhoto(id, in: w.project.id) && w.store.projects().isEmpty)
    }

    @Test func aColdStartOfflineShowsTheLastProjects() async throws {
        let w = try await World()
        let url = w.store.root.appending(path: "projects.json")
        await AppModel(backend: w.b, cacheURL: url).start()
        await w.b.failNextCall(with: Offline(), on: "projects")
        let app = AppModel(backend: w.b, cacheURL: url)
        await app.start()
        #expect(app.phase == .ready && app.projects.map(\.name) == ["日本"] && app.stale)
        await app.start()
        #expect(!app.stale)
        await w.b.failNextCall(with: Offline(), on: "projects")
        let bare = AppModel(backend: w.b)
        await bare.start()
        #expect(bare.phase == .failed("连不上服务器"))
    }

    @Test func photosAreScaledAndLoseTheirPlace() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.6, kCGImagePropertyGPSLatitudeRef: "N"]]
        let raw = photo(4000, 1000, properties: gps)
        let p = try #require(FileImage.prepare(raw))
        #expect(p.width == 2560 && p.height == 640)
        func hasGPS(_ d: Data) -> Bool {
            let s = CGImageSourceCreateWithData(d as CFData, nil)!
            return (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] != nil
        }
        #expect(hasGPS(raw) && !hasGPS(p.jpeg))
    }
}

@MainActor
@Suite struct StepTargetsTests {
    @Test func groupsStepsByStageAndFollowsThePhoto() async throws {
        let w = try await World()
        let t = StepTargets(projectId: w.project.id, backend: w.b)
        await t.load()
        #expect(t.runs.map(\.id) == [w.run.id])
        #expect(t.run?.stages.map(\.name) == ["大阪", "其他"])
        #expect(t.stage?.steps.map(\.name) == ["大阪城", "道顿堀"])
        let id = try #require(await w.m.add(photo()))
        await w.m.setStep(id, run: w.run.id, to: (w.asakusa, "浅草寺"))
        t.reveal(w.m.file(id))
        #expect(t.stage?.name == "其他")
    }

    @Test func skippedStepsAndFinishedRunsAreLeftOut() async throws {
        let w = try await World()
        _ = try await w.b.skip(w.castle)
        let t = StepTargets(projectId: w.project.id, backend: w.b)
        await t.load()
        #expect(t.stage?.steps.map(\.name) == ["道顿堀"])
        _ = try await w.b.updateRun(w.run.id, name: nil, startsAt: nil, finished: true)
        await t.load()
        #expect(t.runs.isEmpty && t.run == nil)
    }
}
