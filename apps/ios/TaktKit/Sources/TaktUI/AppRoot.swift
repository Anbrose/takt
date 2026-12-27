import AVFoundation
import Foundation
import Network
import SwiftUI
import TaktAPI
import TaktNotes

/// Entry view for the app target. Picks the backend from the launch environment:
/// - `-demo` launch argument → in-memory 日本旅行 sample, no server needed (`-demoWatchItem` adds a watch with news)
/// - `TAKT_API_URL` environment variable → that server (Xcode scheme / simctl)
/// - `TaktAPIURL` in Info.plist, set at build time from the `TAKT_API_URL` build setting
///   (so a device build launched from the home screen still finds the Mac on the LAN)
/// - otherwise http://127.0.0.1:3000 (the simulator reaches the Mac's localhost)
/// `TAKT_API_TOKEN` / `TaktAPIToken` work the same way for the deployed server's bearer token.
/// On iOS 26 it also sets up note taking (in `-demo` with fake recording, transcription and diarization).
public struct AppRoot: View {
    @State private var backend: (any TaktBackend)?
    @State private var notes: NotesModel?
    @State private var files: FilesHub?
    @State private var splash = true
    /// First launch shows 重播 / 开始; afterwards the splash plays and hands over by itself.
    @AppStorage("splash.seen") private var splashSeen = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var scenePhase
    /// Transit times for every project: Apple Maps in the app, straight-line in `-demo`.
    @State private var travel: TravelTimes
    private let info: ProcessInfo

    public init(info: ProcessInfo = .processInfo) {
        self.info = info
        let demo = info.arguments.contains("-demo")
        _travel = State(initialValue: demo
            ? TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil)
            : TravelTimes(provider: MapKitTravelProvider(), cacheURL: TravelTimes.defaultCacheURL))
    }

    public static let defaultServer = URL(string: "http://127.0.0.1:3000")!

    private static func plist(_ key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    public var body: some View {
        ZStack {
            // Loads underneath while the splash plays.
            if let backend {
                RootView(
                    backend: backend, travel: travel, notes: notes, files: files,
                    projectsCache: demo ? nil : AppModel.defaultCacheURL, allowRecording: allowRecording)
            } else {
                Palette.bg.ignoresSafeArea()
            }
            if splash && !info.arguments.contains("-skip-splash") {
                SplashView(interactive: !splashSeen) {
                    splashSeen = true
                    Motion.with(Motion.nav, reduce: reduce) { splash = false }
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .task {
            guard backend == nil else { return }
            // -demo: offline sample data (deterministic for UI tests).
            if demo {
                let sample = await InMemoryBackend.sample()
                // -demoWatchItem: a watched task with news (监测 UI tests).
                if info.arguments.contains("-demoWatchItem") { await sample.seedDemoWatch() }
                // The 「长按拖到项目」 tip shows again on every demo launch.
                UserDefaults.standard.removeObject(forKey: "notes.dragTipDone")
                if #available(iOS 26, macOS 26, *) { notes = DemoNotes.model(backend: sample) }
                let hub = DemoFiles.hub(backend: sample)
                // -demoFiles: a run and four photos (文件 UI tests).
                if info.arguments.contains("-demoFiles") { await DemoFiles.seed(hub, sample) }
                files = hub
                backend = sample
            } else {
                let fromEnv = info.environment["TAKT_API_URL"].flatMap(URL.init(string:))
                let fromPlist = Self.plist("TaktAPIURL").flatMap(URL.init(string:))
                // Deployed server's API_TOKEN, same precedence as the URL.
                let token = info.environment["TAKT_API_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
                    ?? Self.plist("TaktAPIToken")
                let live = LiveBackend(baseURL: fromEnv ?? fromPlist ?? Self.defaultServer, token: token)
                if #available(iOS 26, macOS 26, *) { notes = Self.liveNotes(live) }
                files = FilesHub(backend: live, store: FileStore(root: FileStore.defaultRoot))
                backend = live
            }
        }
        // Back in the foreground: resume a recording an interruption left paused, retry model downloads.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, let notes else { return }
            Task { await notes.becameActive() }
        }
        // Launch work (recovery, sync) runs in NotesModel.load(); this picks it up again when the network returns.
        .task(id: notes == nil) {
            guard let notes else { return }
            var offline = false
            for await online in Self.network() {
                if online, offline { await notes.resume() }
                offline = !online
            }
        }
        // Photos an earlier session couldn't send, now and whenever the network returns.
        .task(id: files == nil) {
            guard let files else { return }
            for await online in Self.network() where online { await files.resume() }
        }
    }

    private var demo: Bool { info.arguments.contains("-demo") }

    private var allowRecording: @MainActor () async -> Bool {
        if demo { return { true } }
        return { await AVAudioApplication.requestRecordPermission() }
    }

    @available(iOS 26, macOS 26, *)
    @MainActor
    private static func liveNotes(_ backend: any TaktBackend) -> NotesModel {
        let store = NoteStore(root: NoteStore.defaultRoot)
        let transcriber = AppleTranscriber()
        return NotesModel(
            backend: backend, store: store,
            processor: NoteProcessor(store: store, transcriber: transcriber, diarizer: FluidDiarizer()),
            sync: NoteSync(store: store, backend: backend, uploader: GCSUploader()),
            capture: SegmentRecorder(), transcriber: transcriber)
    }

    /// Whether the device is online, on every change.
    private static func network() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "dev.takt.network"))
        }
    }
}
