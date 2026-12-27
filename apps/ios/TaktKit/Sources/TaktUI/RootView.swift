import SwiftUI
import TaktAPI

/// App root: Project 列表, with the open project pushed over it (规划页 slides in from the right,
/// the list drifts left and dims; back reverses it). Loading / error states cross-fade.
public struct RootView: View {
    @State private var app: AppModel
    private let backend: any TaktBackend
    /// Note taking; nil where it isn't available (before iOS 26).
    private let notes: NotesModel?
    /// Asks for the microphone before the first recording.
    private let allowRecording: @MainActor () async -> Bool
    @AppStorage("theme") private var themeRaw = ThemeChoice.system.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The list is taken out of the hierarchy once a screen fully covers it (so VoiceOver and
    /// UI tests only see one screen), and put back under it just before popping.
    @State private var listMounted = true
    /// Screens pushed over the list from the 悬浮按钮 menu (笔记 › note, 查找 › Project / level / note).
    @State private var routes: [Route] = []
    @State private var introOn = false
    /// A 录音 tap or note open is being handled; repeated taps meanwhile are ignored.
    @State private var recordBusy = false

    struct Route: Identifiable {
        enum Kind {
            case notes
            case search(SearchModel)
            /// A project opened from 查找, or a run's own task list (执行 › 编辑).
            case plan(PlanModel)
            /// 执行: one run of `project`.
            case run(RunModel, Project)
            /// `cue`: opened from a 查找 transcript hit, the player waits paused at this time.
            case note(NoteDetailModel, ImportDockModel, cue: Int?)
            /// 订阅: every watched task.
            case subscriptions(SubscriptionsModel)
            /// 文件 of a project; `run`: the one it was opened from.
            case files(FilesModel, StepTargets, Project, run: String?)
            /// One task's 消息, opened from 订阅.
            case watch(WatchListItem, WatchModel, SubscriptionsModel)
        }
        let id = UUID()
        let kind: Kind

        var isNotes: Bool { if case .notes = kind { true } else { false } }
    }

    /// `travel` is shared by every project; the straight-line one suits previews and tests.
    public init(
        backend: any TaktBackend,
        travel: TravelTimes = TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil),
        notes: NotesModel? = nil,
        files: FilesHub? = nil,
        projectsCache: URL? = nil,
        allowRecording: @escaping @MainActor () async -> Bool = { true }
    ) {
        _app = State(initialValue: AppModel(backend: backend, travel: travel, files: files, cacheURL: projectsCache))
        self.backend = backend
        self.notes = notes
        self.allowRecording = allowRecording
    }

    private var theme: Binding<ThemeChoice> {
        Binding { ThemeChoice(rawValue: themeRaw) ?? .system } set: { themeRaw = $0.rawValue }
    }

    /// 笔记 / 录音 exist only from iOS 26 (SpeechTranscriber).
    private var notesOn: Bool {
        guard notes != nil else { return false }
        if #available(iOS 26, macOS 26, *) { return true }
        return false
    }

    public var body: some View {
        ZStack {
            switch app.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .failed(let message):
                status(icon: "wifi.exclamationmark", text: message) {
                    WideButton(title: "重试", kind: .primary) { Task { await app.start(animation: Motion.fade) } }
                        .frame(width: 160)
                }
                .transition(.opacity)
            case .ready:
                stack.transition(.opacity)
            }
        }
        // The recording view covers everything; VoiceOver shouldn't find the screens under it.
        .accessibilityHidden(notes?.recording != nil)
        .overlay { recordingLayers }
        .background(Palette.bg.ignoresSafeArea())
        .preferredColorScheme(theme.wrappedValue.colorScheme)
        .task { await app.start(animation: Motion.fade) }
        // Started without a network: the real list as soon as there is one.
        .task { for await online in AppRoot.network() where online && app.stale { await app.start(animation: Motion.fade) } }
        .task { if notesOn { await notes?.load() } }
    }

    private var covered: Bool { app.open != nil || !routes.isEmpty }
    private var pushAnimation: Animation { reduce ? Motion.fade : Motion.push }

    private var stack: some View {
        GeometryReader { geo in
            ZStack {
                listLayer(geo.size.width)
                planLayer(geo.size.width)
                routeLayers(geo.size.width)
            }
            .onChange(of: covered) { _, now in
                guard now else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(480))
                    if covered { listMounted = false }
                }
            }
        }
    }

    @ViewBuilder
    private func listLayer(_ width: CGFloat) -> some View {
        if listMounted || !covered {
            ProjectListScreen(
                app: app, theme: theme,
                onSearch: { push(.search(SearchModel(backend: backend))) },
                onSubscriptions: { push(.subscriptions(SubscriptionsModel(backend: backend))) },
                onNotes: notesOn ? { push(.notes) } : nil,
                onRecord: notesOn ? { record() } : nil
            )
            .modifier(Covered(on: covered, width: width, reduce: reduce))
        }
    }

    @ViewBuilder
    private func planLayer(_ width: CGFloat) -> some View {
        if let plan = app.open {
            PlanScreen(plan: plan, theme: theme, onExit: {
                listMounted = true
                // Next runloop: the list is laid out (drifted left, dimmed) before it slides back.
                DispatchQueue.main.async {
                    app.closeProject(animation: pushAnimation)
                }
            }, onOpenRun: { openRun($0, of: plan.project) },
               files: app.files.model(plan.project.id), onFiles: { openFiles(plan.project) })
            .id(plan.project.id)
            .modifier(Covered(on: !routes.isEmpty, width: width, reduce: reduce))
            .modifier(Pushed(reduce: reduce))
            .zIndex(1)
        }
    }

    private func routeLayers(_ width: CGFloat) -> some View {
        let top = routes.count - 1
        return ForEach(Array(routes.enumerated()), id: \.element.id) { (i: Int, route: Route) in
            screen(route)
                .modifier(Covered(on: i < top, width: width, reduce: reduce))
                .modifier(Pushed(reduce: reduce))
                .zIndex(Double(2 + i))
        }
    }

    @ViewBuilder
    private func screen(_ route: Route) -> some View {
        switch route.kind {
        case .search(let search):
            SearchScreen(model: search, onBack: pop, onOpen: openHit)
        case .plan(let plan):
            PlanScreen(
                plan: plan, theme: theme, onExit: pop, onOpenRun: { openRun($0, of: plan.project) },
                files: app.files.model(plan.project.id), onFiles: { openFiles(plan.project) })
        case .run(let run, let project):
            RunScreen(
                model: run, projectName: project.name, files: app.files.model(project.id),
                targets: StepTargets(projectId: project.id, backend: backend), onBack: pop,
                onFiles: { openFiles(project, run: run.runId) }
            ) { r in
                push(.plan(app.plan(for: project, run: r)))
            }
        case .files(let files, let targets, let project, let run):
            FilesScreen(files: files, targets: targets, projectName: project.name, run: run, onBack: pop)
        case .subscriptions(let subs):
            SubscriptionsScreen(model: subs, onBack: pop) { item in
                push(.watch(item, subs.watchModel(for: item), subs))
            }
        case .watch(let item, let watch, _):
            WatchScreen(
                task: item.task, watch: watch, timeZone: TimeZone(identifier: item.timeZone) ?? .current, onBack: pop)
        case .notes:
            if #available(iOS 26, macOS 26, *), let notes {
                NotesListScreen(notes: notes, onBack: pop, onOpen: openNote, onRecord: record)
            }
        case .note(let detail, let dock, let cue):
            if #available(iOS 26, macOS 26, *), let notes {
                NoteDetailScreen(
                    detail: detail, dock: dock, item: notes.items.first { $0.id == detail.id }, cue: cue,
                    autoExtracting: notes.autoExtracting.contains(detail.id),
                    processing: notes.items.first { $0.id == detail.id }?.processing ?? false,
                    isRecording: { notes.recording != nil }, onBack: pop)
            }
        }
    }

    // MARK: Navigation

    private func push(_ kind: Route.Kind) {
        withAnimation(pushAnimation) { routes.append(Route(kind: kind)) }
    }

    private func pop() {
        guard !routes.isEmpty else { return }
        if routes.count == 1 && app.open == nil { listMounted = true }
        // A project opened from 查找 may have had its news read.
        if case .plan = routes.last?.kind { Task { await app.refreshNews(animation: Motion.fade) } }
        // 消息 opened from 订阅 marks its news seen: the row's count and the project's dot go.
        if case .watch(_, _, let subs) = routes.last?.kind {
            Task {
                await subs.load()
                await app.refreshNews(animation: Motion.fade)
            }
        }
        // What was done on top shows on the screen underneath: a run's progress on its timeline and on 进行中.
        switch routes.dropLast().last?.kind {
        case .run(let run, _): Task { await run.load() }
        case .plan(let plan): Task { await plan.runs?.load() }
        case nil: Task { await app.open?.runs?.load() }
        default: break
        }
        // Next runloop: the screen below is laid out (drifted left, dimmed) before it slides back.
        DispatchQueue.main.async {
            withAnimation(pushAnimation) { _ = routes.popLast() }
        }
    }

    /// 执行 for `run`; it loads itself.
    private func openRun(_ run: Run, of project: Project) {
        if case .run = routes.last?.kind { return }
        push(.run(app.runModel(run.id), project))
    }

    /// 文件 of `project`; from 执行, its own run comes first in the dock.
    private func openFiles(_ project: Project, run: String? = nil) {
        if case .files = routes.last?.kind { return }
        push(.files(app.files.model(project.id), StepTargets(projectId: project.id, backend: backend), project, run: run))
    }

    /// Pushes at once; the detail loads itself and shows its loading state meanwhile.
    private func openNote(_ id: UUID) {
        guard let notes else { return }
        if case .note = routes.last?.kind { return }
        push(.note(notes.detail(id), notes.importDock(), cue: nil))
    }

    /// 查找: a Project opens at its first level, a task at its level with the row flashed, a transcript line in
    /// its note with the player paused there.
    private func openHit(_ target: SearchHit.Target) {
        switch target {
        case .project(let id):
            guard let plan = app.plan(for: id) else { return }
            push(.plan(plan))
        case .task(let id, let projectId, let parent):
            guard let plan = app.plan(for: projectId) else { return }
            plan.reveal(level: parent, flash: id)
            push(.plan(plan))
        case .note(let id, _, let startMs):
            guard notesOn, let notes, let uuid = UUID(uuidString: id) else { return }
            push(.note(notes.detail(uuid), notes.importDock(), cue: startMs))
        }
    }

    // MARK: Recording

    /// 录音 (menu or 笔记): the intro the first time, otherwise straight into recording.
    private func record() {
        guard let notes, !recordBusy, notes.recording == nil else { return }
        recordBusy = true
        Task {
            defer { recordBusy = false }
            guard await allowRecording() else { return failed() }
            do {
                if try await !notes.requestRecording() {
                    Motion.with(Motion.introSheet, reduce: reduce) { introOn = true }
                }
            } catch {
                failed()
            }
        }
    }

    private func startAfterIntro(_ auto: Bool) {
        guard let notes else { return }
        Motion.with(Motion.introSheet, reduce: reduce) { introOn = false }
        Task {
            // The sheet is on its way down before the recording view rises.
            try? await Task.sleep(for: .milliseconds(240))
            do { try await notes.finishIntro(autoExtract: auto) } catch { failed() }
        }
    }

    /// After 停止 the notes list is underneath, the new note on top.
    private func stop() {
        guard let notes else { return }
        if routes.last?.isNotes != true {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { routes.append(Route(kind: .notes)) }
        }
        Task { await notes.stopRecording() }
    }

    private func failed() {
        if routes.isEmpty { app.notice = "无法录音" } else { notes?.notice = "无法录音" }
    }

    @ViewBuilder
    private var recordingLayers: some View {
        if #available(iOS 26, macOS 26, *), let notes {
            ZStack {
                RecordIntroSheet(isPresented: $introOn, autoExtract: notes.autoExtract, onStart: startAfterIntro)
                ZStack {
                    if let rec = notes.recording {
                        RecordingView(notes: notes, startedAt: rec.startedAt, onStop: stop)
                            .transition(reduce ? .opacity : .move(edge: .bottom))
                    }
                }
                .animation(reduce ? Motion.fade : Motion.cover, value: notes.recording?.id)
            }
        }
    }

    private func status<C: View>(icon: String, text: String, @ViewBuilder actions: () -> C) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 32)).foregroundStyle(Palette.accent)
            Text(text).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
            actions()
        }
        .padding(Metrics.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A screen under another one: drifts 28% left and dims; hidden from VoiceOver and touches.
private struct Covered: ViewModifier {
    let on: Bool
    let width: CGFloat
    let reduce: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                Color.black
                    .opacity(on ? 0.18 : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .offset(x: on && !reduce ? -width * 0.28 : 0)
            .allowsHitTesting(!on)
            .accessibilityHidden(on)
    }
}

/// A screen pushed from the right, with the shadow on its left edge.
private struct Pushed: ViewModifier {
    let reduce: Bool

    func body(content: Content) -> some View {
        content
            .background(Palette.bg.ignoresSafeArea())
            .compositingGroup()
            .shadow(color: .black.opacity(0.12), radius: 15, x: -10)
            .transition(reduce ? .opacity : .move(edge: .trailing))
    }
}

#Preview("规划 · 浅色") {
    PreviewHost()
}

#Preview("规划 · 深色") {
    PreviewHost().preferredColorScheme(.dark)
}

private struct PreviewHost: View {
    @State private var backend: InMemoryBackend?
    @State private var travel = TravelTimes(provider: StraightLineTravelProvider(), cacheURL: nil)
    var body: some View {
        Group {
            if let backend { RootView(backend: backend, travel: travel) } else { Color.clear }
        }
        .task { backend = await InMemoryBackend.sample() }
    }
}
