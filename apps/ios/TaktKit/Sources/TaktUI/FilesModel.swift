import Foundation
import Observation
import os
import TaktAPI
import TaktNotes

private let log = Logger(subsystem: "dev.takt.app", category: "files")

/// The files areas of every project: one `FilesModel` each, shared by all screens that show its photos.
@MainActor
public final class FilesHub {
    let backend: any TaktBackend
    let store: FileStore
    let uploader: any SegmentUploading
    let download: @Sendable (URL) async throws -> Data
    private var models: [String: FilesModel] = [:]

    public init(
        backend: any TaktBackend, store: FileStore, uploader: any SegmentUploading = GCSUploader(),
        download: @escaping @Sendable (URL) async throws -> Data = FilesHub.fetch
    ) {
        self.backend = backend
        self.store = store
        self.uploader = uploader
        self.download = download
    }

    public func model(_ projectId: String) -> FilesModel {
        if let m = models[projectId] { return m }
        let m = FilesModel(projectId: projectId, hub: self)
        models[projectId] = m
        return m
    }

    /// Launch, and back online: sends what an earlier session or a lost network left behind.
    public func resume() async {
        for id in Set(store.projects()).union(models.keys) {
            let m = model(id)
            if m.pending { await m.sync() }
        }
    }

    /// Before the server deletes a project: nothing of it may still be on its way there.
    func projectDeleting(_ id: String) async { await models[id]?.stop() }

    /// The server refused: its photos go on.
    func projectKept(_ id: String) { models[id]?.restart() }

    func projectDeleted(_ id: String) {
        models[id] = nil
        store.deleteProject(id)
    }

    public nonisolated static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// 文件区 of one project: the photos, newest first. Adding works offline: a photo is kept on the phone and shown
/// at once, and goes to the server when it can.
@MainActor
@Observable
public final class FilesModel {
    public let projectId: String
    @ObservationIgnored private let hub: FilesHub
    private var backend: any TaktBackend { hub.backend }
    private var store: FileStore { hub.store }

    public private(set) var files: [FileItem] = []
    /// Photos on this phone; the rest are on their way.
    public private(set) var local: Set<String> = []
    /// Short, user-facing message for the last failure.
    public var notice: String?

    /// Bumped by every local change: a list the server answered before it is out of date.
    private var revision = 0
    /// Step changes and deletions on their way: the server's list may not have them yet.
    @ObservationIgnored private var writing = 0
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    /// The photo being uploaded, to cancel when it is deleted.
    @ObservationIgnored private var sending: (id: String, task: Task<Void, any Error>)?
    /// Deleted here before the server confirmed it had them: it may have them all the same (a lost reply), so they
    /// are deleted there too and never listed again.
    @ObservationIgnored private var dropped: Set<String>
    @ObservationIgnored private var creating: Set<String> = []
    /// The project is being deleted.
    @ObservationIgnored private var stopped = false
    /// Step changes go one after another, so the server ends where the phone does.
    @ObservationIgnored private var lastStep: Task<Bool, Never>?
    /// What the server has for a photo in a run while changes to it are on their way.
    @ObservationIgnored private var saved: [String: (step: FileItem.Step?, waiting: Int)] = [:]

    init(projectId: String, hub: FilesHub) {
        self.projectId = projectId
        self.hub = hub
        dropped = hub.store.dropped(projectId)
        files = hub.store.items(projectId)
        local = Set(files.map(\.id).filter { hub.store.hasPhoto($0, in: projectId) })
    }

    public func file(_ id: String?) -> FileItem? { files.first { $0.id == id } }
    public func photoURL(_ id: String) -> URL { store.photo(id, in: projectId) }
    /// Photos on one step of a run. `within`: the stages it is in; a step that got steps of its own keeps its photos,
    /// and they show on each of those.
    public func files(on taskId: String, within: [String] = []) -> [FileItem] {
        files.filter { $0.steps.contains { $0.taskId == taskId || within.contains($0.taskId) } }
    }
    /// Something here hasn't reached the server.
    var pending: Bool { !dropped.isEmpty || files.contains { !$0.uploaded && local.contains($0.id) } }

    // MARK: Loading

    /// The server's list, then whatever is missing on either side. Offline, what the phone has stays.
    public func load() async {
        do {
            var list: [ProjectFile], seen: Int
            repeat {
                while writing > 0 { try await Task.sleep(for: .milliseconds(50)) }
                seen = revision
                list = try await backend.files(projectId)
            } while seen != revision
            let known = Set(list.map(\.id))
            let unsent = files.filter { !$0.created && !known.contains($0.id) }
            for gone in files where gone.created && !known.contains(gone.id) { forget(gone.id) }
            files = unsent + list.filter { !dropped.contains($0.id) }.map(FileItem.init)
            save()
        } catch {
            log.error("files failed: \(String(describing: error), privacy: .public)")
        }
        await sync()
    }

    // MARK: Adding

    /// Keeps the photo here and shows it; returns its id once it is on the phone (nil: not an image, or no room).
    @discardableResult
    public func add(_ data: Data) async -> String? {
        let id = UUID().uuidString.lowercased()
        let (store, project) = (store, projectId)
        let made = await Task.detached(priority: .userInitiated) { () -> FileImage.Prepared? in
            guard let p = FileImage.prepare(data) else { return nil }
            do { try store.savePhoto(p.jpeg, id, in: project) } catch { return nil }
            return p
        }.value
        guard let made else {
            notice = "添加失败"
            return nil
        }
        revision += 1
        local.insert(id)
        files.insert(FileItem(id: id, width: made.width, height: made.height, createdAt: Date()), at: 0)
        save()
        Task { await sync() }
        return id
    }

    /// Sends unsent photos (oldest first, so the server lists them in the same order) and fetches missing ones.
    /// One that fails waits for the next call; the rest go on. Returns when everything has been tried.
    public func sync() async {
        guard !stopped else { return }
        if let running {
            syncAgain = true
            return await running.value
        }
        let task = Task { await pass() }
        running = task
        await task.value
    }

    private func pass() async {
        defer { running = nil }
        repeat {
            syncAgain = false
            // One whose create is still running waits: that ends with another pass.
            for id in dropped where !creating.contains(id) && !stopped { await drop(id) }
            for f in files.reversed() where !f.uploaded && local.contains(f.id) && !stopped {
                do { try await send(f.id) } catch {
                    log.error("file upload failed: \(String(describing: error), privacy: .public)")
                }
            }
            for f in files where f.uploaded && !local.contains(f.id) && !stopped {
                do { try await fetch(f.id) } catch {
                    log.error("file download failed: \(String(describing: error), privacy: .public)")
                }
            }
        } while syncAgain && !stopped
    }

    /// Ends what is running; nothing starts until `restart`.
    fileprivate func stop() async {
        stopped = true
        sending?.task.cancel()
        running?.cancel()
        await running?.value
    }

    fileprivate func restart() {
        stopped = false
        Task { await sync() }
    }

    private func drop(_ id: String) async {
        do { try await backend.deleteFile(id) } catch let e as BackendError where e.code == "not_found" {
            // It never got there, or is gone.
        } catch {
            log.error("file drop failed: \(String(describing: error), privacy: .public)")
            return
        }
        dropped.remove(id)
        saveDropped()
    }

    private func send(_ id: String) async throws {
        try await create(id)
        guard file(id) != nil, !stopped else { return }
        let ticket = try await backend.uploadTicket(file: id)
        guard file(id) != nil, !stopped else { return }
        guard let url = URL(string: ticket.uploadUrl) else { throw URLError(.badURL) }
        let (uploader, photo) = (hub.uploader, photoURL(id))
        let upload = Task { try await uploader.upload(photo, to: url) }
        sending = (id, upload)
        defer { sending = nil }
        try await upload.value
        _ = try await backend.completeFile(id)
        update(id) { $0.uploaded = true }
    }

    /// The server's row for a photo added here (it is idempotent, so a repeat is harmless).
    private func create(_ id: String) async throws {
        guard let f = file(id), !f.created else { return }
        creating.insert(id)
        defer {
            creating.remove(id)
            if dropped.contains(id) { Task { await sync() } }
        }
        _ = try await backend.createFile(projectId, id: id, width: f.width, height: f.height)
        update(id) { $0.created = true }
    }

    private func fetch(_ id: String) async throws {
        guard let url = URL(string: try await backend.fileURL(id).url) else { throw URLError(.badURL) }
        let data = try await hub.download(url)
        guard file(id) != nil, !stopped else { return }
        try store.savePhoto(data, id, in: projectId)
        local.insert(id)
    }

    // MARK: Steps

    /// Puts the photo on a step of a run (off the step it had there); `step` nil takes it off. Shows at once and
    /// goes back if the server refuses.
    @discardableResult
    public func setStep(_ id: String, run: String, to step: (id: String, name: String)?) async -> Bool {
        guard let before = file(id) else { return false }
        guard before.step(in: run)?.taskId != step?.id else { return true }
        update(id) { f in
            f.steps.removeAll { $0.runId == run }
            if let step { f.steps.append(.init(runId: run, taskId: step.id, taskName: step.name)) }
        }
        let key = "\(id) \(run)"
        let kept = saved[key]
        saved[key] = (kept.map { $0.step } ?? before.step(in: run), (kept?.waiting ?? 0) + 1)
        writing += 1
        let previous = lastStep
        let task = Task {
            _ = await previous?.value
            return await saveStep(id, run: run, to: step, key: key)
        }
        lastStep = task
        return await task.value
    }

    private func saveStep(_ id: String, run: String, to step: (id: String, name: String)?, key: String) async -> Bool {
        defer {
            writing -= 1
            if let s = saved[key] { saved[key] = s.waiting > 1 ? (s.step, s.waiting - 1) : nil }
        }
        do {
            try await create(id)
            if let step {
                _ = try await backend.attachFile(id, run: run, task: step.id)
            } else {
                _ = try await backend.detachFile(id, run: run)
            }
            saved[key]?.step = step.map { .init(runId: run, taskId: $0.id, taskName: $0.name) }
            return true
        } catch {
            log.error("file step failed: \(String(describing: error), privacy: .public)")
            update(id) { f in
                // Back to what the server has; a later change stays.
                guard f.step(in: run)?.taskId == step?.id else { return }
                f.steps.removeAll { $0.runId == run }
                if let old = saved[key]?.step { f.steps.append(old) }
            }
            notice = "保存失败"
            return false
        }
    }

    // MARK: Deleting

    /// Goes at once and comes back if the server refuses.
    public func delete(_ id: String) async {
        guard let i = files.firstIndex(where: { $0.id == id }) else { return }
        let f = files.remove(at: i)
        revision += 1
        save()
        writing += 1
        defer { writing -= 1 }
        // An upload that ended after the server's delete would leave the photo there with nothing pointing to it.
        if let sending, sending.id == id {
            sending.task.cancel()
            _ = await sending.task.result
        }
        if f.created {
            do {
                try await backend.deleteFile(id)
            } catch let e as BackendError where e.code == "not_found" {
                // Already gone.
            } catch {
                log.error("file delete failed: \(String(describing: error), privacy: .public)")
                revision += 1
                files.insert(f, at: min(i, files.count))
                save()
                notice = "删除失败"
                Task { await sync() }
                return
            }
        } else {
            dropped.insert(id)
            saveDropped()
            Task { await sync() }
        }
        forget(id)
    }

    private func saveDropped() {
        guard !stopped else { return }
        do { try store.saveDropped(dropped, in: projectId) } catch {
            log.error("deleted files not kept: \(String(describing: error), privacy: .public)")
        }
    }

    private func forget(_ id: String) {
        local.remove(id)
        store.deletePhoto(id, in: projectId)
    }

    private func update(_ id: String, _ change: (inout FileItem) -> Void) {
        guard let i = files.firstIndex(where: { $0.id == id }) else { return }
        revision += 1
        change(&files[i])
        save()
    }

    private func save() {
        guard !stopped else { return }
        do { try store.save(files, in: projectId) } catch {
            log.error("file index failed: \(String(describing: error), privacy: .public)")
        }
    }
}
