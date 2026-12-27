import SwiftUI
import TaktAPI

/// 编辑任务: slides up over a scrim when a row's name is tapped. 名称, 地点 (with 地点联想); in a run also 开始时间
/// (in the project's time zone) and 监测. 保存 writes the task first, then the watch (the server needs the start time).
struct TaskEditSheet: View {
    let plan: PlanModel
    let level: LevelModel
    var files: FilesModel?
    @Binding var task: TaskSummary?
    /// 监测 › chevron: the sheet closes and 消息 opens.
    let onMessages: (TaskSummary, WatchModel) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The task whose 保存 is in flight: the scrim can't close the sheet meanwhile.
    @State private var savingId: String?
    @State private var viewing = FileViewing()
    @State private var targets: StepTargets?

    var body: some View {
        // Closed = not in the hierarchy (VoiceOver and UI tests never find it); transitions keep the slide / fade.
        ZStack(alignment: .bottom) {
            if let t = task {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { if savingId == nil { close() } }
                    .accessibilityLabel("关闭")
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)

                TaskEditForm(
                    plan: plan, level: level, files: files, viewing: viewing, task: t, timeZone: TimeZone(identifier: plan.project.timeZone) ?? .current,
                    onSaving: { savingId = $0 ? t.id : nil },
                    // A save that finishes late must not close a sheet opened for another task since.
                    onClose: { if task?.id == t.id { close() } },
                    onMessages: { watch in
                        close()
                        onMessages(t, watch)
                    }
                )
                .id(t.id)
                .transition(reduce ? .opacity : .move(edge: .bottom))
                .zIndex(1)

                if let files, let targets {
                    FileViewer(files: files, viewing: viewing, targets: targets).zIndex(2)
                }
            }
        }
        .animation(reduce ? Motion.fade : Motion.sheet, value: task?.id)
        .task(id: task?.id) {
            guard task != nil, let run = plan.run else { return }
            let t = targets ?? plan.stepTargets()
            targets = t
            await t.load(preferred: run.id)
        }
    }

    private func close() {
        withAnimation(reduce ? Motion.fade : Motion.sheet) { task = nil }
    }
}

private struct TaskEditForm: View {
    let plan: PlanModel
    let level: LevelModel
    let files: FilesModel?
    let viewing: FileViewing
    let task: TaskSummary
    let timeZone: TimeZone
    let onSaving: (Bool) -> Void
    let onClose: () -> Void
    let onMessages: (WatchModel) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce

    private enum Field: Hashable { case name, place }

    @State private var name: String
    @State private var place: String
    @State private var picked: PlaceChoice?
    @State private var startsAt: Date?
    @State private var watch: WatchModel
    @State private var watchOn = false
    @State private var draft = KeywordDraft()
    @State private var saving = false
    @State private var album = false
    @State private var contentHeight: CGFloat = 0
    /// Closing the AI section folds the form 80 ms late, after its content has started fading.
    @State private var foldDelay: Double = 0
    @FocusState private var focus: Field?

    init(
        plan: PlanModel, level: LevelModel, files: FilesModel?, viewing: FileViewing, task: TaskSummary, timeZone: TimeZone,
        onSaving: @escaping (Bool) -> Void, onClose: @escaping () -> Void,
        onMessages: @escaping (WatchModel) -> Void
    ) {
        self.plan = plan
        self.level = level
        self.files = files
        self.viewing = viewing
        self.task = task
        self.timeZone = timeZone
        self.onSaving = onSaving
        self.onClose = onClose
        self.onMessages = onMessages
        _name = State(initialValue: task.name)
        _place = State(initialValue: task.place)
        _startsAt = State(initialValue: task.startsAt)
        _watch = State(initialValue: plan.watchModel(for: task))
    }

    var body: some View {
        // As tall as its content; scrolls only when that doesn't fit (keyboard up, many chips).
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                // The sheet's top edge follows the content (监测 folding open) instead of jumping.
                if contentHeight == 0 { contentHeight = h } else {
                    withAnimation(reduce ? Motion.fade : Motion.collapse.delay(foldDelay)) { contentHeight = h }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: contentHeight == 0 ? nil : contentHeight)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20)
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.18), radius: 16, y: -8)
                .ignoresSafeArea(edges: .bottom)
        }
        .task {
            // A template task has no watch.
            guard plan.isRun else { return }
            await watch.load()
            withAnimation(reduce ? Motion.fade : Motion.collapse) { watchOn = watch.isWatching }
        }
        .onChange(of: startsAt) { _, s in
            foldDelay = 0
            withAnimation(reduce ? Motion.fade : Motion.collapse) { watch.startsAt = s }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑任务").font(.system(size: 18, weight: .bold)).foregroundStyle(Palette.text)
            LabeledField(label: "名称", text: $name)
                .focused($focus, equals: .name)
                .submitLabel(.next)
                .onSubmit { focus = .place }
            PlaceField(
                place: $place, picked: $picked, focus: $focus, field: .place, near: level.items,
                onSubmit: { focus = nil })
            if plan.isRun {
                startField
                if let files, task.childCount == 0 { filesField(files) }
                WatchSection(
                    watch: watch, on: watchSwitch, taskName: shownName, draft: draft,
                    onMessages: { onMessages(watch) })
            }
            WideButton(title: "保存", kind: .primary, height: 52, busy: saving, action: save)
                .disabled(saving)
                .padding(.top, 4)
        }
        .padding(EdgeInsets(top: 20, leading: Metrics.gutter, bottom: 12, trailing: Metrics.gutter))
    }

    /// The switch flips inside one transaction, so the section, 保存 and the sheet's height all move together.
    private var watchSwitch: Binding<Bool> {
        Binding { watchOn } set: { on in
            foldDelay = on || reduce ? 0 : 0.08
            withAnimation(reduce ? Motion.fade : Motion.collapse.delay(foldDelay)) { watchOn = on }
        }
    }

    private var shownName: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? task.name : n
    }

    // MARK: 文件

    /// The step's photos; ＋ adds from the album straight onto the step (kept whether or not the form is saved).
    private func filesField(_ files: FilesModel) -> some View {
        let items = files.files(on: task.id)
        return VStack(alignment: .leading, spacing: 6) {
            Text("文件").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.muted)
            FileStrip(items: items, files: files, viewing: viewing) {
                Button { album = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.accentText)
                        .frame(width: 66, height: 88)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Palette.muted, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("添加文件")
            }
            .animation(reduce ? Motion.fade : Motion.collapse, value: items.map(\.id))
        }
        .album(isPresented: $album) { data in
            guard let run = plan.run else { return }
            var id: String?
            if let data { id = await files.add(data) }
            guard let id else {
                level.notice = "添加失败"
                files.notice = nil
                return
            }
            if await !files.setStep(id, run: run.id, to: (task.id, task.name)) {
                level.notice = files.notice
                files.notice = nil
            }
        }
    }

    // MARK: 开始时间

    /// Empty: a tap sets tomorrow 10:00 (project time). Set: the date and time, and × to remove it.
    private var startField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("开始时间").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.muted)
            ZStack {
                if let s = startsAt {
                    HStack(spacing: 0) {
                        DatePicker(
                            "开始时间", selection: Binding { s } set: { startsAt = $0 },
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .labelsHidden()
                        .environment(\.timeZone, timeZone)
                        .padding(.leading, 8)
                        Spacer(minLength: 0)
                        Button {
                            withAnimation(reduce ? Motion.fade : Motion.collapse) { startsAt = nil }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Palette.muted)
                                .frame(width: Metrics.hit, height: Metrics.hit)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除开始时间")
                    }
                    .transition(.opacity)
                } else {
                    Button {
                        withAnimation(reduce ? Motion.fade : Motion.collapse) { startsAt = defaultStart }
                    } label: {
                        Image(systemName: "calendar")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .padding(.trailing, 14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("开始时间")
                    .transition(.opacity)
                }
            }
            .frame(height: 48)
            .background(Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).strokeBorder(Palette.line, lineWidth: 1))
        }
    }

    /// Tomorrow 10:00 in the project's time zone.
    private var defaultStart: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        return cal.date(bySettingHour: 10, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    // MARK: 保存

    private func save() {
        guard !saving else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            focus = .name
            return
        }
        // A keyword still in the field counts.
        if let t = draft.text {
            watch.addKeyword(t)
            draft.text = nil
        }
        saving = true
        onSaving(true)
        Task {
            defer {
                saving = false
                onSaving(false)
            }
            // The task first: the watch needs the start time on the server.
            guard await level.update(task.id, name: name, place: place, location: picked, startsAt: startsAt)
            else { return }
            guard plan.isRun else {
                onClose()
                return
            }
            watch.startsAt = startsAt
            guard await watch.commit(switchOn: watchOn) else {
                level.notice = watch.notice
                return
            }
            if watch.view != nil { level.setWatch(task.id, watch.badge) }
            onClose()
            await plan.watchChanged()
        }
    }
}
