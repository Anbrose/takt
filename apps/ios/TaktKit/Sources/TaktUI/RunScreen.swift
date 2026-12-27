import SwiftUI
import TaktAPI
import TaktCore

/// 执行: the run as a vertical timeline (prototype Runs.dc.html section 4). The current step is a large card held
/// at one place; done steps shrink and fade above it, the next step waits below behind a flowing connector with the
/// leg, later steps fade out further down. 完成 / 跳过 slide the whole timeline up; 上一项 slides it back.
public struct RunScreen: View {
    @Bindable var model: RunModel
    let projectName: String
    /// The project's photos: the current step shows its own.
    let files: FilesModel
    @State private var targets: StepTargets
    let onBack: () -> Void
    let onFiles: () -> Void
    /// 编辑: the run's own task list.
    let onEdit: (Run) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// Resting heights of each step's card as current and as next, measured on hidden copies (never on the cards
    /// being animated), so every target position is known before anything moves.
    @State private var heights: [TimelineLayout.HeightKey: CGFloat] = [:]
    /// The last layout whose heights were all known, held while a step that just became current or next is still
    /// being measured (e.g. one added in 编辑), so the timeline never empties and refills within a frame.
    @State private var lastReady: TimelineLayout?
    @State private var viewing = FileViewing()

    public init(
        model: RunModel, projectName: String, files: FilesModel, targets: StepTargets, onBack: @escaping () -> Void,
        onFiles: @escaping () -> Void, onEdit: @escaping (Run) -> Void
    ) {
        self.model = model
        self.projectName = projectName
        self.files = files
        _targets = State(initialValue: targets)
        self.onFiles = onFiles
        self.onBack = onBack
        self.onEdit = onEdit
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            timeline
        }
        .background(Palette.bg.ignoresSafeArea())
        .overlay(alignment: .bottomLeading) { previousButton }
        .accessibilityHidden(viewing.id != nil)
        .overlay { FileViewer(files: files, viewing: viewing, targets: targets) }
        .overlay(alignment: .top) { TextToast(text: $model.notice) }
        .overlay(alignment: .top) { TextToast(text: Bindable(files).notice) }
        .task { await files.load() }
        .task { await targets.load(preferred: model.runId) }
        .task { if model.detail == nil { await model.load() } }
        .sensoryFeedback(.impact(weight: .light), trigger: model.progress.done)
    }

    // MARK: Header

    private var title: String {
        guard let start = model.detail?.run.startsAt else { return "" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = model.timeZone
        let c = cal.dateComponents([.month, .day], from: start)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    private var header: some View {
        let p = model.progress
        let canEdit = model.detail != nil && !model.isFinished
        return HStack(spacing: 0) {
            BackButton(action: onBack)
            VStack(alignment: .leading, spacing: 2) {
                Text(projectName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                Text(title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
            Text(p.total > 0 ? "\(p.done) / \(p.total)" : "")
                .font(.system(size: 15, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
                .contentTransition(.numericText())
                .accessibilityIdentifier("run.progress")
            FilesButton(action: onFiles).padding(.trailing, canEdit ? 0 : -6)
            // A finished run is read-only: 编辑 goes (and comes back when 上一项 reopens it).
            if canEdit {
                Button {
                    if let run = model.detail?.run { onEdit(run) }
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: Metrics.hit, height: Metrics.hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("编辑")
                .padding(.trailing, -6)
                .transition(reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .padding(EdgeInsets(top: 12, leading: Metrics.gutter, bottom: 4, trailing: Metrics.gutter))
        .animation(reduce ? Motion.fade : Motion.collapse, value: canEdit)
        .animation(Motion.fade, value: p.done)
    }

    // MARK: Timeline

    private var timeline: some View {
        let steps = model.steps
        let fresh = TimelineLayout(steps: steps, finished: model.isFinished, heights: heights)
        let layout = fresh.held(lastReady)
        let legText = model.leg.flatMap(Self.legText)
        let layer = ZStack(alignment: .topLeading) {
            Rail(done: layout.railDone)
            FlowLink(reduce: reduce, paused: !layout.linkShown)
                .offset(x: TimelineLayout.railX - 6, y: layout.linkTop)
                .opacity(layout.linkShown ? 1 : 0)
            // Until the resting heights are first in, nothing shows (so nothing slides in from a guessed place);
            // after that the last measured layout stays put until the new heights arrive.
            ForEach(layout.ready ? layout.items : []) { item in
                TimelineItem(
                    item: item, time: model.timeText(item.step, among: steps), leg: item.role == .next ? legText : nil,
                    busy: model.busy, reduce: reduce, photos: files.files(on: item.id, within: item.step.within), files: files, viewing: viewing,
                    onDone: { Task { await model.complete() } },
                    onSkip: { if let id = model.current?.id { Task { await model.skip(id) } } }
                )
                .scaleEffect(reduce ? 1 : item.scale, anchor: UnitPoint(x: 20 / 358, y: 0))
                .offset(y: item.y)
                .opacity(item.opacity)
                // A held layout's buttons would act on a different current step.
                .allowsHitTesting(item.role == .current && fresh.ready)
                .accessibilityHidden(item.opacity == 0)
                .padding(.horizontal, Metrics.gutter)
            }
            FinishedCard(shown: model.isFinished, reduce: reduce)
                .padding(.leading, 56)
                .padding(.trailing, Metrics.gutter)
                .offset(y: TimelineLayout.anchor)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .topLeading) { probes(steps) }
        // 减少动态效果: nothing slides; the timeline cross-fades to its new state.
        let key = "\(model.current?.id ?? "")|\(model.isFinished)"
        return ZStack {
            if reduce {
                layer.id(key).transition(.opacity)
            } else {
                layer
            }
        }
        // Each change of the run moves everything at once, along one curve; heights measured after it follow
        // on the same curve, from wherever they are.
        .animation(reduce ? Motion.fade : Self.timelineCurve, value: layout)
        .onChange(of: fresh, initial: true) { _, new in if new.ready { lastReady = new } }
        .overlay(alignment: .top) {
            LinearGradient(colors: [Palette.bg, Palette.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 72)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Palette.bg.opacity(0), Palette.bg], startPoint: .top, endPoint: .bottom)
                .frame(height: 120)
                .allowsHitTesting(false)
        }
        .clipped()
    }

    /// Hidden, unanimated copies of every step's card as current and as next, measured at rest.
    private func probes(_ steps: [RunModel.Step]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(steps) { s in
                ForEach([TimelineLayout.Role.current, .next], id: \.self) { role in
                    TimelineItem(
                        item: .init(step: s, role: role, y: 0, scale: 1, opacity: 1), time: model.timeText(s, among: steps),
                        leg: nil, busy: false, reduce: true, photos: files.files(on: s.id, within: s.within), files: files, viewing: viewing,
                        probe: true, onDone: {}, onSkip: {})
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                            heights[.init(id: s.id, role: role)] = h
                        }
                }
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
    }

    /// `Motion.timeline`; debug builds slow it down with the `TaktSlowMotion` default (e.g. `-TaktSlowMotion 10`
    /// as a launch argument), for checking the motion frame by frame.
    static var timelineCurve: Animation {
        #if DEBUG
        let k = UserDefaults.standard.double(forKey: "TaktSlowMotion")
        if k > 1 { return Motion.timeline.speed(1 / k) }
        #endif
        return Motion.timeline
    }

    /// "58 km · 1 小时 10 分"; nil when neither is known.
    static func legText(_ leg: RunModel.Leg) -> String? {
        let parts = [leg.km.map { "\(Geo.formatKm($0)) km" }, leg.minutes.map { MoneyMath.formatMinutes(Int($0.rounded())) }]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: 上一项

    private var previousButton: some View {
        let can = model.detail?.state.previousTaskId != nil && !model.busy
        return Button {
            Task { await model.previous() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold))
                Text("上一项").font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Palette.accentText)
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(minHeight: Metrics.hit)
            .background(Palette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!can)
        .opacity(model.detail?.state.previousTaskId == nil ? 0.4 : 1)
        .animation(Motion.fade, value: can)
        .padding(.leading, Metrics.gutter)
        .padding(.bottom, 24)
    }
}

// MARK: - Layout

/// Where each step sits (prototype `renderVals().tl`): the current card at `anchor`, done steps 46 pt apart above
/// it, the next card `gap` below the current one's bottom, later lines 50 pt apart below that.
struct TimelineLayout: Equatable {
    enum Role: Hashable { case past, current, next, later, hidden }

    struct HeightKey: Hashable {
        var id: String
        var role: Role
    }

    struct Item: Equatable, Identifiable {
        var step: RunModel.Step
        var role: Role
        var y: CGFloat
        var scale: CGFloat
        var opacity: Double
        var id: String { step.id }
    }

    static let anchor: CGFloat = 150
    /// Current card bottom → next card top: the flowing connector and the leg chip.
    static let gap: CGFloat = 76
    /// Centre of the rail from the timeline's left edge.
    static let railX: CGFloat = 36

    var items: [Item] = []
    var railDone: CGFloat = 0
    var linkTop: CGFloat = 0
    var linkShown = false
    /// The resting heights the positions depend on are known.
    var ready = true

    init(steps: [RunModel.Step], finished: Bool, heights: [HeightKey: CGFloat]) {
        let ci = steps.firstIndex { $0.state == .current } ?? (finished ? steps.count : steps.firstIndex { $0.state == .upcoming } ?? steps.count)
        let anchor = Self.anchor
        let curRest = ci < steps.count ? heights[HeightKey(id: steps[ci].id, role: .current)] : 0
        let curH = curRest ?? 180
        if curRest == nil { ready = false }
        let nextY = anchor + curH + Self.gap
        var nextH: CGFloat = 80
        var rank = 0
        var placed: [String: Item] = [:]
        for (i, s) in steps.enumerated() {
            if i < ci {
                let k = ci - i
                let o: Double = k <= 3 ? [0.6, 0.38, 0.2][k - 1] : 0
                placed[s.id] = Item(step: s, role: .past, y: anchor - 8 - 46 * CGFloat(k), scale: 0.94, opacity: o)
            } else if i == ci {
                placed[s.id] = Item(step: s, role: .current, y: anchor, scale: 1, opacity: 1)
            } else if s.state != .upcoming {
                // Done or skipped further on (changed in 编辑): kept out of the way.
                placed[s.id] = Item(step: s, role: .hidden, y: nextY, scale: 0.97, opacity: 0)
            } else if rank == 0 {
                placed[s.id] = Item(step: s, role: .next, y: nextY, scale: 1, opacity: 0.92)
                if let h = heights[HeightKey(id: s.id, role: .next)] { nextH = h } else { ready = false }
                rank = 1
            } else {
                let o: Double = rank <= 3 ? [0.5, 0.3, 0.15][rank - 1] : 0
                let y = nextY + nextH + 10 + 50 * CGFloat(rank - 1)
                placed[s.id] = Item(step: s, role: .later, y: y, scale: 0.97, opacity: o)
                rank += 1
            }
        }
        items = steps.compactMap { placed[$0.id] }
        railDone = finished ? 4000 : anchor + 10
        linkTop = anchor + curH
        linkShown = ci < steps.count && items.contains { $0.role == .next }
    }

    /// What to draw: this layout once its heights are known, else the last one that was (`last`), so steps keep
    /// their places until the probes report; only with nothing measured yet does it stay unready (first open).
    func held(_ last: TimelineLayout?) -> TimelineLayout {
        ready ? self : last ?? self
    }
}

// MARK: - Pieces

/// The vertical track; the travelled part is accent.
private struct Rail: View {
    let done: CGFloat

    var body: some View {
        // Sized by what it is offered (never by `done`, which is "all of it" once the run is finished).
        GeometryReader { g in
            ZStack(alignment: .top) {
                Rectangle().fill(Palette.line).frame(width: 2, height: g.size.height)
                Rectangle().fill(Palette.accent.opacity(0.55)).frame(width: 2, height: min(done, g.size.height))
            }
            .offset(x: TimelineLayout.railX - 1)
        }
        .accessibilityHidden(true)
    }
}

/// Current → next: a dashed line flowing down with a dot travelling along it (900 ms dash, 1.8 s dot).
/// 减少动态效果: a still dashed line, no dot.
private struct FlowLink: View {
    let reduce: Bool
    /// Hidden (no next step): the clock stops.
    var paused = false
    private let h = TimelineLayout.gap

    var body: some View {
        TimelineView(.animation(paused: reduce || paused)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let flow = reduce ? 0 : t.truncatingRemainder(dividingBy: 0.9) / 0.9
            let travel = t.truncatingRemainder(dividingBy: 1.8) / 1.8
            ZStack(alignment: .top) {
                Path { p in
                    p.move(to: CGPoint(x: 6, y: 0))
                    p.addLine(to: CGPoint(x: 6, y: h))
                }
                .stroke(Palette.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [3, 7], dashPhase: (1 - flow) * 10))
                if !reduce {
                    Circle()
                        .fill(Palette.accent)
                        .frame(width: 8, height: 8)
                        .offset(y: -4 + h * Self.ease(travel))
                        .opacity(travel < 0.15 ? travel / 0.15 : travel > 0.85 ? (1 - travel) / 0.15 : 1)
                }
            }
            .frame(width: 12, height: h, alignment: .top)
        }
        .accessibilityHidden(true)
    }

    /// cubic-bezier(0.45, 0, 0.55, 1), near enough.
    static func ease(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }
}

/// The current node's pulse: an accent disc growing 0.6 → 2.2 and fading, every 1.8 s.
private struct Halo: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let x = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            let e = 1 - pow(1 - x, 3)
            Circle()
                .fill(Palette.accent)
                .scaleEffect(0.6 + 1.6 * e)
                .opacity(0.45 * (1 - e))
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

/// One step on the timeline: its node on the rail and its card (big when current, medium when next, a line
/// otherwise). Sizes, paddings and colours change continuously as the step's role changes.
private struct TimelineItem: View {
    let item: TimelineLayout.Item
    let time: String?
    let leg: String?
    let busy: Bool
    let reduce: Bool
    /// The step's photos, on the current card.
    let photos: [FileItem]
    let files: FilesModel
    let viewing: FileViewing
    /// A hidden copy measured for its resting height: no buttons, no identifiers.
    var probe = false
    let onDone: () -> Void
    let onSkip: () -> Void
    /// The leg last shown, kept while the chip fades out (only its opacity changes).
    @State private var lastLeg: String?

    private var role: TimelineLayout.Role { item.role }
    private var cur: Bool { role == .current }
    private var nxt: Bool { role == .next }
    private var past: Bool { role == .past }
    private var skipped: Bool { item.step.state == .skipped }

    var body: some View {
        ZStack(alignment: .topLeading) {
            node.offset(x: 10, y: cur ? 22 : nxt ? 16 : 10)
            card.padding(.leading, 40)
            legChip.offset(x: 36, y: -46)
        }
    }

    // MARK: Node

    private var node: some View {
        let size: CGFloat = cur ? 20 : past ? 16 : 12
        let fill = past ? (skipped ? Palette.muted : Palette.accent) : cur ? Palette.surface : Palette.bg
        let border = past ? (skipped ? Palette.muted : Palette.accent) : cur ? Palette.accent : Palette.line
        return ZStack {
            ZStack {
                if cur && !reduce { Halo().transition(.opacity) }
            }
            Circle()
                .fill(fill)
                .overlay(Circle().strokeBorder(border, lineWidth: 2))
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundStyle(Palette.onFill)
                        .opacity(past && !skipped ? 1 : 0)
                }
                .frame(width: size, height: size)
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(item.step.name)
                    .modifier(AnimatableFont(size: cur ? 24 : nxt ? 18 : 15, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .strikethrough(skipped, color: Palette.muted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(probe ? "" : cur ? "step.current" : "step.\(item.step.name)")
                    .accessibilityValue(skipped ? "已跳过" : item.step.state == .completed ? "已完成" : "")
                Text(time ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(cur ? Palette.accentText : Palette.muted)
            }
            if !item.step.place.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "mappin").font(.system(size: 11))
                    Text(item.step.place).lineLimit(1)
                }
                .font(.system(size: 13))
                .foregroundStyle(Palette.muted)
                .padding(.top, 6)
                .folded(!(cur || nxt))
            }
            if !photos.isEmpty {
                ZStack {
                    Color.clear.frame(height: FileStrip<EmptyView>.height)
                    if cur && !probe {
                        FileStrip(items: photos, files: files, viewing: viewing) {}.transition(.opacity)
                    }
                }
                .padding(.top, 12)
                .folded(!cur, delay: 0.12)
                .transition(.opacity)
            }
            actions
                .padding(.top, 16)
                .folded(!cur, delay: 0.12)
        }
        .padding(cur ? EdgeInsets(top: 20, leading: 18, bottom: 18, trailing: 18)
            : nxt ? EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
            : EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
        .background(cur || nxt ? Palette.surface : Palette.surface.opacity(0), in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(cur ? Palette.accent : nxt ? Palette.line : Palette.line.opacity(0), lineWidth: 1.5)
        )
        .shadow(color: Color(red: 194 / 255, green: 24 / 255, blue: 91 / 255).opacity(cur ? 0.16 : 0), radius: 16, y: 12)
        // A photo put on or taken off this step: the card opens or folds along with the timeline.
        .animation(probe ? nil : reduce ? Motion.fade : RunScreen.timelineCurve, value: photos.map(\.id))
    }

    /// Only the current card has them in the hierarchy; the others keep an empty row of the same height to fold.
    private var actions: some View {
        ZStack {
            Color.clear.frame(height: 52)
            if cur && !probe { buttons.transition(.opacity) }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(action: onSkip) {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 52, height: 52)
                    .background(Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius).strokeBorder(Palette.line, lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("跳过")
            Button(action: onDone) {
                Text("完成")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Palette.onFill)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Palette.fill, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .disabled(busy)
    }

    // MARK: Leg

    /// Over the connector, on the next step only; cross-fades when the steps move on.
    private var legChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "tram").font(.system(size: 12, weight: .semibold))
            Text(leg ?? lastLeg ?? "").monospacedDigit()
        }
        .font(.system(size: 13, weight: .bold))
        .foregroundStyle(Palette.accentText)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Palette.soft, in: Capsule())
        .opacity(nxt && leg != nil ? 1 : 0)
        .accessibilityHidden(!(nxt && leg != nil))
        .onChange(of: leg, initial: true) { _, l in if let l { lastLeg = l } }
    }
}

/// 全部完成: fades and grows in where the current card was.
private struct FinishedCard: View {
    let shown: Bool
    let reduce: Bool

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.accentText)
                .frame(width: 56, height: 56)
                .background(Palette.soft, in: Circle())
                .accessibilityHidden(true)
            Text("全部完成")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.text)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, Metrics.gutter)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.accent, lineWidth: 1.5))
        .scaleEffect(shown || reduce ? 1 : 0.92)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(!shown)
    }
}

/// `.font(.system(size:))` that interpolates its size (the card's name grows / shrinks with its role).
private struct AnimatableFont: ViewModifier, Animatable {
    var size: CGFloat
    let weight: Font.Weight

    nonisolated var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

private extension View {
    /// Folds to zero height (clipped) and fades — the prototype's grid-template-rows 1fr ↔ 0fr. `delay` holds the
    /// fade-in back while the height opens.
    func folded(_ folded: Bool, delay: Double = 0) -> some View {
        self
            .frame(height: folded ? 0 : nil, alignment: .top)
            .clipped()
            .animation(folded ? Motion.fade : Motion.fade.delay(delay)) { $0.opacity(folded ? 0 : 1) }
            .allowsHitTesting(!folded)
    }
}

/// Failure toast (same look as the level toast); clears its text after 2.5 s.
struct TextToast: View {
    @Binding var text: String?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Group {
            if let text {
                Text(text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.onFill)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Palette.fill, in: Capsule())
                    .transition(reduce ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(2.5))
                        Motion.with(Motion.fade, reduce: reduce) { self.text = nil }
                    }
            }
        }
        .padding(.top, 8)
        .motion(Motion.sheet, value: text, reduce: reduce)
    }
}
