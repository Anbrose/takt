import Foundation
import SwiftUI
import TaktAPI
import TaktNotes

/// Files for `-demo`: kept in a temporary folder that starts empty on every launch, uploads go nowhere.
/// `-demoFiles` adds a run of 日本旅行 and four drawn tickets, the newest on its first step.
@MainActor
enum DemoFiles {
    private struct Nowhere: SegmentUploading { func upload(_ file: URL, to sessionURL: URL) async throws {} }

    static func hub(backend: InMemoryBackend) -> FilesHub {
        let root = FileManager.default.temporaryDirectory.appending(path: "takt-demo-files")
        try? FileManager.default.removeItem(at: root)
        return FilesHub(backend: backend, store: FileStore(root: root), uploader: Nowhere()) { _ in throw URLError(.fileDoesNotExist) }
    }

    static func seed(_ hub: FilesHub, _ backend: InMemoryBackend) async {
        guard let p = try? await backend.projects().first,
              let start = Calendar(identifier: .gregorian).date(from: DateComponents(
                timeZone: TimeZone(identifier: p.timeZone), year: 2026, month: 12, day: 20, hour: 9)),
              let run = try? await backend.startRun(p.id, startsAt: start, name: nil),
              let first = try? await backend.run(run.id).state.current?.task
        else { return }
        let files = hub.model(p.id)
        let cards: [(String, String, Color)] = [
            ("东京塔", "12/22 16:00", .red), ("富士急乐园", "12/24 09:10", .green), ("酒店", "12/20 – 12/22", .brown), ("大阪城", "12/20 10:00", .blue),
        ]
        var last: String?
        for c in cards {
            let r = ImageRenderer(content: Ticket(title: c.0, sub: c.1, tint: c.2))
            r.scale = 3
            if let image = r.cgImage, let jpeg = FileImage.encode(image)?.jpeg { last = await files.add(jpeg) }
        }
        if let last { await files.setStep(last, run: run.id, to: (first.id, first.name)) }
    }

    private struct Ticket: View {
        let title: String
        let sub: String
        let tint: Color

        var body: some View {
            VStack(spacing: 14) {
                Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 64).background(tint)
                Text(sub).font(.system(size: 18, weight: .semibold)).foregroundStyle(.black)
                Image(systemName: "qrcode").resizable().frame(width: 120, height: 120).foregroundStyle(.black)
                Spacer(minLength: 0)
            }
            .background(.white)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(20)
            .frame(width: 300, height: 400)
            .background(tint.opacity(0.2))
            .background(.white)
        }
    }
}
