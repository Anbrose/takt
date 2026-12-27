import SwiftUI
import TaktAPI
import TaktCore

/// 规划模式 for any level: header, toolbar, task list, drag-to-reorder with 取消 / 保存, 新建.
public struct PlanScreen: View {
    @Bindable var plan: PlanModel
    @Binding var theme: ThemeChoice
    /// Back from the top level (to the Project 列表). nil = no list behind this screen.
    var onExit: (() -> Void)?
    /// 进行中 › a run (or one just started): its 执行 screen.
    var onOpenRun: ((Run) -> Void)?
    /// The project's photos, and the way to their screen.
    var files: FilesModel?
    var onFiles: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var adding = false
    /// Bottom edge (global) of the 「移到「父任务」」 zone while it shows.
    @State private var upZoneBottom: CGFloat?
    /// 编辑任务 is up for this task.
    @State private var editing: TaskSummary?
    /// 消息 is pushed over the level.
    @State private var messages: Messages?
    @State private var width: CGFloat = 390
    /// 规划 | 进行中 (the template's first level only).
    @State private var tab: PlanTab = .plan
    /// 开始 is up.
    @State private var starting = false

    struct Messages: Identifiable {
        let task: TaskSummary
        let watch: WatchModel
        var id: String { task.id }
    }

    public init(
        plan: PlanModel, theme: Binding<ThemeChoice>, onExit: (() -> Void)? = nil, onOpenRun: ((Run) -> Void)? = nil,
        files: FilesModel? = nil, onFiles: (() -> Void)? = nil
    ) {
        self.plan = plan
        self._theme = theme
        self.onExit = onExit
        self.onOpenRun = onOpenRun
        self.files = files
        self.onFiles = onFiles
    }

    /// The template's first level carries 开始 and the 规划 | 进行中 segment.
    private var showsRuns: Bool { plan.runs != nil && plan.isRoot }
    private var onRuns: Bool { showsRuns && tab == .runs }

    /// The back button shows inside a stage, and at the top level when there is a list to return to.
    private var canGoBack: Bool { !plan.isRoot || onExit != nil }

    private var level: LevelModel { plan.current }

    public var body: some View {
        ZStack {
            planContent
                .overlay {
                    Color.black
                        .opacity(messages != nil ? 0.18 : 0)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .offset(x: messages != nil && !reduce ? -width * 0.28 : 0)
                .allowsHitTesting(messages == nil)
                .accessibilityHidden(messages != nil)
            messagesLayer
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(reduce ? Motion.fade : Motion.push, value: messages?.id)
    }

    private var planContent: some View {
        VStack(spacing: 0) {
            header
            if showsRuns, let runs = plan.runs {
                PlanTabs(tab: $tab, count: runs.loaded ? runs.active.count : plan.project.activeRuns)
                    .padding(EdgeInsets(top: 0, leading: Metrics.gutter, bottom: 10, trailing: Metrics.gutter))
                    .transition(.opacity)
            }
            ZStack {
                if onRuns, let runs = plan.runs {
                    RunsListView(runs: runs, onOpen: { onOpenRun?($0) })
                        .transition(tabTransition(.runs))
                } else {
                    LevelList(
                        model: level, plan: plan, adding: $adding, onOpen: open, overUpZone: overUpZone,
                        onEdit: edit, onMessages: { showMessages($0, plan.watchModel(for: $0)) })
                        .id(level.taskId)
                        .transition(showsRuns ? tabTransition(.plan) : navTransition)
                }
            }
            .clipped()
            .overlay(alignment: .top) { upZone }
        }
        .background(Palette.bg.ignoresSafeArea())
        .overlay(alignment: .bottomTrailing) { AddButton(hidden: level.isEditing || adding || onRuns) { add() } }
        .overlay(alignment: .bottom) { SaveBar(model: level) }
        .overlay { NewTaskSheet(model: level, isPresented: $adding) }
        .overlay { TaskEditSheet(plan: plan, level: level, files: files, task: $editing, onMessages: showMessages) }
        .overlay { nestConfirm }
        .overlay {
            StartRunSheet(isPresented: $starting, timeZone: TimeZone(identifier: plan.project.timeZone) ?? .current,
                          onStart: startRun)
        }
        .overlay(alignment: .top) { NoticeToast(model: level) }
        .overlay(alignment: .top) { if let files { TextToast(text: Bindable(files).notice) } }
        .overlay(alignment: .top) { if let runs = plan.runs { TextToast(text: Bindable(runs).notice) } }
        .task(id: level.taskId) { if level.level == nil, level.status != .loading { await level.load() } }
        .task { await plan.schedule.load() }
        .task { await plan.runs?.load() }
    }

    // MARK: 开始 / 进行中

    /// 规划 ↔ 进行中: the content slides the way the highlight goes.
    private func tabTransition(_ side: PlanTab) -> AnyTransition {
        if reduce { return .opacity }
        return .asymmetric(insertion: .offset(x: side == .runs ? 28 : -28).combined(with: .opacity), removal: .opacity)
    }

    private func start() {
        Motion.with(Motion.sheet, reduce: reduce) { starting = true }
    }

    /// The run starts, 进行中 shows it, and its 执行 screen opens once the sheet is down.
    private func startRun(_ at: Date) async -> Bool {
        guard let runs = plan.runs, let run = await runs.start(at: at) else { return false }
        Motion.with(Motion.segment, reduce: reduce) { tab = .runs }
        Task {
            try? await Task.sleep(for: .milliseconds(reduce ? 200 : 340))
            onOpenRun?(run)
        }
        return true
    }

    // MARK: 监测

    @ViewBuilder private var messagesLayer: some View {
        if let m = messages {
            WatchScreen(
                task: m.task, watch: m.watch, timeZone: TimeZone(identifier: plan.project.timeZone) ?? .current,
                onBack: closeMessages)
            .background(Palette.bg.ignoresSafeArea())
            .compositingGroup()
            .shadow(color: .black.opacity(0.12), radius: 15, x: -10)
            .transition(reduce ? .opacity : .move(edge: .trailing))
            .zIndex(1)
        }
    }

    private func edit(_ task: TaskSummary) {
        withAnimation(reduce ? Motion.fade : Motion.sheet) { editing = task }
    }

    private func showMessages(_ task: TaskSummary, _ watch: WatchModel) {
        messages = Messages(task: task, watch: watch)
    }

    /// Back from 消息: the row's pill and the dots above follow what was read.
    private func closeMessages() {
        guard let m = messages else { return }
        messages = nil
        let level = level
        if m.watch.view != nil { level.setWatch(m.task.id, m.watch.badge) }
        Task { await plan.watchChanged() }
    }

    // MARK: 调整从属关系

    /// Shown while dragging on a level below the first: drop here to move the task up next to its parent.
    private var upTarget: Crumb? { level.drag != nil ? level.parentCrumb : nil }

    private func overUpZone(_ y: CGFloat) -> Bool {
        guard upTarget != nil, let bottom = upZoneBottom else { return false }
        return y < bottom + 6
    }

    private var upZone: some View {
        ZStack {
            if let up = upTarget {
                UpZone(name: up.name, hot: level.upZoneHot)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom in
                        // Not while it slides away.
                        if upTarget != nil { upZoneBottom = bottom }
                    }
                    .transition(reduce ? .opacity : .opacity.combined(with: .offset(y: -12)))
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 4)
        .allowsHitTesting(false)
        .animation(reduce ? Motion.fade : Motion.upZone, value: upTarget?.id)
        // Hidden: forget its frame, so the next drag never goes by an old one.
        .onChange(of: upTarget == nil) { _, hidden in if hidden { upZoneBottom = nil } }
    }

    @ViewBuilder private var nestConfirm: some View {
        let target = level.pendingNest.flatMap { p in level.items.first { $0.id == p.into } }
        ZStack {
            if let target {
                NestConfirm(
                    name: target.name,
                    onCancel: { level.cancelNest() },
                    onConfirm: { Task { await level.confirmNest() } })
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: target?.id)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: Metrics.hit, height: Metrics.hit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: canGoBack ? Metrics.hit : 0, alignment: .leading)
            .opacity(canGoBack ? 1 : 0)
            .clipped()
            .disabled(!canGoBack)
            .accessibilityLabel("返回")
            .padding(.leading, -8)

            VStack(alignment: .leading, spacing: 2) {
                Text(plan.overline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                Text(plan.title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
            }
            .id(level.taskId)
            .transition(navTransition)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)

            ZStack {
                if showsRuns {
                    HStack(spacing: 4) {
                        if let onFiles { FilesButton(action: onFiles) }
                        StartButton(action: start)
                    }
                    .transition(.opacity)
                } else {
                    ThemeToggle(theme: $theme).transition(.opacity)
                }
            }
        }
        .padding(EdgeInsets(top: 12, leading: Metrics.gutter, bottom: 12, trailing: Metrics.gutter))
    }

    /// 进入子任务 / 返回: content slides in from the right / left and fades (prototype inR / inL).
    private var navTransition: AnyTransition {
        if reduce { return .opacity }
        let dx: CGFloat = plan.direction == .forward ? 28 : -28
        return .asymmetric(insertion: .offset(x: dx).combined(with: .opacity), removal: .opacity)
    }

    private func add() {
        Motion.with(Motion.sheet, reduce: reduce) { adding = true }
    }

    private func open(_ id: String) {
        Motion.with(Motion.nav, reduce: reduce) { plan.open(id) }
    }

    private func back() {
        if plan.isRoot {
            onExit?()
        } else {
            Motion.with(Motion.nav, reduce: reduce) { plan.back() }
        }
    }
}

public enum ThemeChoice: String, Sendable {
    case system, light, dark

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: - List

struct LevelList: View {
    @Bindable var model: LevelModel
    @Bindable var plan: PlanModel
    @Binding var adding: Bool
    let onOpen: (String) -> Void
    /// Whether a finger at this global y is over the 「移到「父任务」」 zone.
    var overUpZone: (CGFloat) -> Bool = { _ in false }
    var onEdit: (TaskSummary) -> Void = { _ in }
    var onMessages: (TaskSummary) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The finger has moved since touch-down in this drag. Until then the up zone doesn't count: the handle
    /// takes touches at once, and a tap on a handle near the top must not move the task up a level.
    @State private var travelled = false
    /// Row whose 删除 button is showing (左滑); one at a time.
    @State private var swiped: String? {
        didSet { if swiped != oldValue { confirming = false } }
    }
    /// A run step added there: its 删除 was tapped once (now 确认删除).
    @State private var confirming = false

    /// Points the finger must move before a drag counts as one (for the up zone).
    static let travel: CGFloat = 6

    /// Tasks in the order a release would give (live drag preview → 预览中 numbers).
    private var previewTasks: [TaskSummary] {
        let byId = Dictionary(uniqueKeysWithValues: model.items.map { ($0.id, $0) })
        return model.liveOrder.compactMap { byId[$0] }
    }

    private var summary: RouteSummary {
        RouteSummary.make(tasks: previewTasks, selected: model.selection, editing: model.isEditing)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    toolbar
                        .id("top")
                    if plan.mapOn {
                        MapPanel(
                            tasks: previewTasks, scope: model.selection, summary: summary,
                            onOptimize: { order in Task { await model.applyOrder(order) } }
                        )
                        .transition(reduce ? .opacity : .opacity.combined(with: .offset(y: -12)))
                    }
                    HStack(alignment: .top, spacing: 0) {
                        OrderRail(model: model)
                        rows
                    }
                    if !plan.isRun { totals }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 4)
                // Room for the 取消 / 保存 bar, or for the floating + over the last row's handle.
                .padding(.bottom, model.isEditing ? 96 : 88)
            }
            .scrollDisabled(model.drag != nil)
            .onChange(of: plan.mapOn) { _, on in
                if on { Motion.with(Motion.settle, reduce: reduce) { proxy.scrollTo("top", anchor: .top) } }
            }
            .sensoryFeedback(.selection, trigger: model.drag?.to)
            .onChange(of: model.flash) { _, id in
                guard let id else { return }
                Motion.with(Motion.settle, reduce: reduce) { proxy.scrollTo(id) }
            }
            .onChange(of: model.lastAdded) { _, id in
                guard let id else { return }
                Motion.with(Motion.settle, reduce: reduce) { proxy.scrollTo(id, anchor: .bottom) }
            }
            .overlay {
                if model.level == nil, model.status == .loading { ProgressView() }
            }
        }
    }

    /// The template level's whole duration and cost (no clock times: those live in runs).
    @ViewBuilder private var totals: some View {
        let t = plan.schedule.totalsText(level: model.taskId)
        if t.duration != nil || t.cost != nil {
            HStack {
                Text(t.duration ?? "")
                Spacer()
                Text(t.cost ?? "")
            }
            .font(.system(size: 15, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Palette.text)
            .contentTransition(.numericText())
            .padding(.top, 2)
            .transition(.opacity)
        }
    }

    /// Just 地图, full width (新建 is the floating +).
    private var toolbar: some View {
        ToolButton(
            icon: "point.topleft.down.to.point.bottomright.curvepath", title: "地图", pressed: plan.mapOn, wide: true
        ) {
            swiped = nil
            Motion.with(Motion.settle, reduce: reduce) { plan.mapOn.toggle() }
        }
        .accessibilityAddTraits(plan.mapOn ? .isSelected : [])
    }

    private func delete(_ id: String) {
        swiped = nil
        Task { await model.delete(id) }
    }

    /// In a run, a step added there: 删除, then 确认删除.
    private func deleteAdded(_ id: String) {
        if confirming { delete(id) } else { Motion.with(Motion.settle, reduce: reduce) { confirming = true } }
    }

    /// In a run: 跳过 / 恢复.
    private func skip(_ task: TaskSummary) {
        Motion.with(Motion.settle, reduce: reduce) { swiped = nil }
        Task { await model.setSkipped(task.id, !task.skipped) }
    }

    /// While a 删除 button is showing, the next tap on a card just closes it.
    private func closeSwipe() -> Bool {
        guard swiped != nil else { return false }
        Motion.with(Motion.settle, reduce: reduce) { swiped = nil }
        return true
    }

    private var rows: some View {
        let legs = plan.mapOn ? summary.legText : [:]
        let meta = plan.schedule.meta(level: model.taskId, order: model.liveOrder)
        return VStack(spacing: LevelModel.rowGap) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, task in
                let dragged = model.drag?.id == task.id
                TaskRow(
                    task: task,
                    number: index + 1,
                    selected: model.isSelected(task.id),
                    dragging: dragged,
                    compact: plan.mapOn,
                    leg: legs[task.id] ?? "",
                    revealed: swiped == task.id,
                    confirming: confirming && swiped == task.id,
                    nestOn: model.nestTarget == task.id,
                    flashing: model.flash == task.id,
                    leaving: model.leaving == task.id,
                    meta: meta[task.id] ?? "",
                    run: plan.isRun,
                    onToggle: {
                        if closeSwipe() { return }
                        if plan.isRun {
                            Task { await model.setDone(task.id, !task.completed) }
                        } else {
                            Motion.with(Motion.fade, reduce: reduce) { model.toggle(task.id) }
                        }
                    },
                    onOpen: { if !closeSwipe() { onOpen(task.id) } },
                    onSwipe: { open in
                        guard !model.isEditing else { return }
                        Motion.with(Motion.settle, reduce: reduce) { swiped = open ? task.id : nil }
                    },
                    onDelete: {
                        if !plan.isRun { delete(task.id) } else if task.added == true { deleteAdded(task.id) } else { skip(task) }
                    },
                    onDeleteNow: { delete(task.id) },
                    onEdit: { if !closeSwipe() { onEdit(task) } },
                    onMessages: { if !closeSwipe() { onMessages(task) } },
                    onDragChanged: { dy, y in
                        if swiped != nil { swiped = nil }
                        if model.drag == nil {
                            travelled = false
                            Motion.with(Motion.sheet, reduce: reduce) { model.beginDrag(task.id) }
                        }
                        if abs(dy) > LevelList.travel { travelled = true }
                        let up = travelled && overUpZone(y)
                        if model.upZoneHot != up { model.upZoneHot = up }
                        model.updateDrag(offset: dy)
                    },
                    onDragEnded: { Motion.with(Motion.settle, reduce: reduce) { model.endDrag() } },
                    onMove: { delta in Motion.with(Motion.settle, reduce: reduce) { model.move(task.id, by: delta) } }
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.rowHeights[task.id] = $0 }
                .offset(y: dragged ? model.drag?.offset ?? 0 : model.shift(for: task.id))
                // The dragged card follows the finger exactly; the others glide out of the way.
                .animation(dragged || reduce ? nil : Motion.makeRoom, value: model.drag?.to)
                .zIndex(dragged ? 2 : 0)
                .transition(reduce ? .identity : .asymmetric(
                    insertion: .offset(x: 28).combined(with: .opacity), removal: .opacity))
                .id(task.id)
            }
        }
        .frame(maxWidth: .infinity)
        // Order changes not driven by a gesture (重排, 保存 result, reload) slide rows into place.
        .motion(Motion.settle, value: model.items.map(\.id), reduce: reduce)
    }
}

/// While dragging, a narrow column on the left shows the whole level's live order
/// ("序号 + 两字缩写"), with the dragged task highlighted.
struct OrderRail: View {
    let model: LevelModel
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let on = model.drag != nil
        let live = model.liveOrder
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { i, t in
                let pos = live.firstIndex(of: t.id) ?? i
                let held = model.drag?.id == t.id
                HStack(spacing: 5) {
                    Text("\(pos + 1)")
                        .foregroundStyle(Palette.muted)
                        .fontWeight(.medium)
                        .frame(width: 14, alignment: .trailing)
                    Text(Order.railAbbr(t.short))
                        .foregroundStyle(held ? Palette.accentText : Palette.text)
                        .fontWeight(held ? .bold : .medium)
                }
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(height: 26)
                .offset(y: CGFloat(pos - i) * 26)
                .motion(Motion.makeRoom, value: pos, reduce: reduce)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 52, alignment: .leading)
        .frame(width: on ? 52 : 0, alignment: .leading)
        .padding(.trailing, on ? 8 : 0)
        .opacity(on ? 1 : 0)
        .clipped()
        .motion(Motion.settle, value: on, reduce: reduce)
        .accessibilityHidden(true)
    }
}

// MARK: - 移到上一级

/// Dashed drop zone at the top of the list: ↑ 移到「父任务」. Outlined and tinted while the finger is over it.
struct UpZone: View {
    let name: String
    let hot: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
            Text("移到「\(name)」").lineLimit(1)
        }
        .font(.system(size: 15, weight: .bold))
        .foregroundStyle(Palette.accentText)
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background(hot ? Palette.soft : Palette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(hot ? Palette.accent : Palette.line, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        )
        .shadow(color: .black.opacity(0.12), radius: 11, y: 8)
        .animation(.easeInOut(duration: 0.18), value: hot)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("up.zone")
        .accessibilityAddTraits(hot ? .isSelected : [])
    }
}

// MARK: - 新建

/// Floating + (bottom right); hidden while the 取消 / 保存 bar or the 新建 sheet is up.
struct AddButton: View {
    let hidden: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Palette.onFill)
                .frame(width: 56, height: 56)
                .background(Palette.fill, in: Circle())
                .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新建")
        .padding(.trailing, Metrics.gutter)
        .padding(.bottom, 16)
        .scaleEffect(hidden ? 0.6 : 1)
        .opacity(hidden ? 0 : 1)
        .allowsHitTesting(!hidden)
        .accessibilityHidden(hidden)
        .motion(Motion.fade, value: hidden, reduce: reduce)
    }
}

// MARK: - Bottom bar

/// 取消 / 保存: slides up from the bottom while a drag or an unsaved order exists.
struct SaveBar: View {
    let model: LevelModel
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let shown = model.isEditing
        ZStack {
            if shown {
                bar.transition(reduce ? .opacity : .move(edge: .bottom))
            }
        }
        .motion(Motion.sheet, value: shown, reduce: reduce)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            WideButton(title: "取消", kind: .secondary) {
                Motion.with(Motion.settle, reduce: reduce) { model.cancel() }
            }
            WideButton(title: "保存", kind: .primary, busy: model.status == .saving) {
                Task {
                    await model.save()
                }
            }
            .disabled(model.draft == nil || model.status == .saving)
        }
        .padding(EdgeInsets(top: 10, leading: Metrics.gutter, bottom: 10, trailing: Metrics.gutter))
        .background {
            Palette.surface
                .overlay(alignment: .top) { Palette.line.frame(height: 1) }
                .shadow(color: .black.opacity(0.12), radius: 12, y: -8)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

// MARK: - Notice

struct NoticeToast: View {
    @Bindable var model: LevelModel
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Group {
            if let text = model.notice {
                Text(text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.onFill)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Palette.fill, in: Capsule())
                    .transition(reduce ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(2.5))
                        Motion.with(Motion.fade, reduce: reduce) { model.notice = nil }
                    }
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .padding(.top, 8)
        .motion(Motion.sheet, value: model.notice, reduce: reduce)
    }
}

/// 开始: round filled play button (project header, top right).
struct StartButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.onFill)
                .frame(width: Metrics.hit, height: Metrics.hit)
                .background(Palette.fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("开始")
    }
}
