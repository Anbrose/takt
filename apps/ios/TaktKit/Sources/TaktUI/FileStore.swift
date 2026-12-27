import Foundation
import TaktAPI

/// A photo of the files area as this phone knows it.
public struct FileItem: Codable, Equatable, Identifiable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public var runId: String
        public var taskId: String
        public var taskName: String
    }

    public var id: String
    public var width: Int
    public var height: Int
    public var createdAt: Date
    public var steps: [Step] = []
    /// The server knows the file.
    public var created = false
    /// The server has its photo.
    public var uploaded = false

    init(id: String, width: Int, height: Int, createdAt: Date) {
        self.id = id
        self.width = width
        self.height = height
        self.createdAt = createdAt
    }

    init(_ f: ProjectFile) {
        self.init(id: f.id, width: f.width, height: f.height, createdAt: f.createdAt)
        steps = f.steps.map { Step(runId: $0.runId, taskId: $0.taskId, taskName: $0.taskName) }
        created = true
        uploaded = f.uploaded
    }

    public func step(in run: String) -> Step? { steps.first { $0.runId == run } }
}

/// The files area on disk, so photos open without a network: `<root>/<project>/index.json` and `<file>.jpg`.
/// Writes are atomic; every project is written by its one `FilesModel` only.
public struct FileStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public static var defaultRoot: URL { URL.applicationSupportDirectory.appending(path: "files") }

    public func photo(_ id: String, in project: String) -> URL { folder(project).appending(path: "\(id).jpg") }

    public func hasPhoto(_ id: String, in project: String) -> Bool {
        FileManager.default.fileExists(atPath: photo(id, in: project).path)
    }

    func items(_ project: String) -> [FileItem] {
        guard let data = try? Data(contentsOf: index(project)) else { return [] }
        return (try? JSONDecoder().decode([FileItem].self, from: data)) ?? []
    }

    func save(_ items: [FileItem], in project: String) throws {
        try makeFolder(project)
        try JSONEncoder().encode(items).write(to: index(project), options: .atomic)
    }

    /// Photos deleted here that the server may still list.
    func dropped(_ project: String) -> Set<String> {
        guard let data = try? Data(contentsOf: droppedIndex(project)) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    func saveDropped(_ ids: Set<String>, in project: String) throws {
        try makeFolder(project)
        try JSONEncoder().encode(ids).write(to: droppedIndex(project), options: .atomic)
    }

    func savePhoto(_ data: Data, _ id: String, in project: String) throws {
        try makeFolder(project)
        try data.write(to: photo(id, in: project), options: .atomic)
    }

    func deletePhoto(_ id: String, in project: String) {
        try? FileManager.default.removeItem(at: photo(id, in: project))
    }

    func deleteProject(_ project: String) {
        try? FileManager.default.removeItem(at: folder(project))
    }

    /// Projects with something kept here.
    func projects() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    private func folder(_ project: String) -> URL { root.appending(path: project) }
    private func index(_ project: String) -> URL { folder(project).appending(path: "index.json") }
    private func droppedIndex(_ project: String) -> URL { folder(project).appending(path: "deleted.json") }
    private func makeFolder(_ project: String) throws {
        try FileManager.default.createDirectory(at: folder(project), withIntermediateDirectories: true)
    }
}
