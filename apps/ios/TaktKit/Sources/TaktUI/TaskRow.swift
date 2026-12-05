import SwiftUI
import TaktAPI

/// One task card: check box · number + name · place · prerequisite tags · "N 项 ›" · drag handle.
struct TaskRow: View {
    let task: TaskSummary
    let number: Int
    let selected: Bool
    let dragging: Bool
    /// 地图 mode: the card compresses in place to check box · number · name · leg · handle.
    var compact = false
    /// "起点" / "+2.4 km" / "未定位" — shown only when compact.
    var leg = ""
    /// 左滑: the red 删除 button is showing over the handle.
    var revealed = false
    /// A step added in the run: its 删除 was tapped once and now reads 确认删除.
    var confirming = false
    /// The dragged row would go into this one if released now: outlined and tinted.
    var nestOn = false
    /// Outlined for a moment (a task was just put into it, or it is a search hit).
    var flashing = false
    /// Fading and shrinking away before a move takes it off the level.
    var leaving = false
    /// The small line under the name: start time in a run, duration · cost in the template.
    var meta = ""
    /// A run's step: the box is 完成 (not the map scope), 左滑 is 跳过 / 恢复 (not 删除), skipped rows are dimmed and
    /// struck through.
    var run = false
    let onToggle: () -> Void
    let onOpen: () -> Void
    /// Horizontal swipe on the card: left (true) shows 删除 (跳过 / 恢复 in a run), right (false) hides it.
    var onSwipe: (_ open: Bool) -> Void = { _ in }
    /// 删除, or in a run 跳过 / 恢复.
    var onDelete: () -> Void = {}
    /// VoiceOver's 删除 on a step added in the run (no second tap to confirm).
    var onDeleteNow: () -> Void = {}
    /// The name: opens 编辑任务.
    var onEdit: () -> Void = {}
    /// The new-news pill: opens 消息.
    var onMessages: () -> Void = {}
    /// Drag handle callbacks; `offset` is the finger's vertical travel since touch-down, `y` where it is now
    /// (global).
    let onDragChanged: (_ offset: CGFloat, _ y: CGFloat) -> Void
    let onDragEnded: () -> Void
    let onMove: (_ delta: Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            if run {
                // A stage's box follows its steps; only steps are ticked. Skipped is not done.
                CheckBox(on: task.completed && !task.skipped, label: task.name, onLabel: "取消完成：", offLabel: "完成：",
                         action: onToggle)
                    .disabled(task.childCount > 0)
            } else {
                CheckBox(on: selected, label: task.name, action: onToggle)
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(number).").foregroundStyle(Palette.muted).fontWeight(.medium)
                    // A tap, not a Button: a Button here would swallow the card's 左滑.
                    Text(task.name)
                        .strikethrough(skipped, color: Palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onEdit)
                        .accessibilityElement()
                        .accessibilityLabel("编辑：\(task.name)")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onEdit() }
                    Text(leg)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .opacity(compact ? 1 : 0)
                        .contentTransition(.numericText())
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(minHeight: 24)

                // Folds like the prototype's grid-template-rows 1fr → 0fr: the details stay laid out
                // and are clipped while the height collapses, so nothing spills past the card.
                details
                    .padding(.top, 6)
                    .frame(height: compact ? 0 : nil, alignment: .top)
                    .clipped()
                    .opacity(compact ? 0 : 1)
                    .allowsHitTesting(!compact)
                    .accessibilityHidden(compact)
            }
            .padding(.vertical, 10)

            WatchBadgeView(task: task, onMessages: onMessages)

            DragHandle(
                label: task.name,
                onChanged: onDragChanged,
                onEnded: onDragEnded,
                onMove: onMove
            )
        }
        .padding(EdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 4))
        .background(nestOn ? Palette.soft : Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .overlay(alignment: .trailing) { deleteButton }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius)
                .strokeBorder(selected || nestOn || flashing ? Palette.accent : Palette.line, lineWidth: 1.5)
        )
        .animation(.easeInOut(duration: 0.18), value: nestOn)
        .animation(Motion.fade, value: flashing)
        // Simultaneous, so vertical scrolling and the handle's own drag keep working;
        // only a clearly horizontal swipe counts.
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { v in
                    let dx = v.translation.width, dy = v.translation.height
                    guard !dragging, abs(dx) > 40, abs(dx) > abs(dy) * 1.5 else { return }
                    onSwipe(dx < 0)
                }
        )
        .shadow(color: .black.opacity(dragging ? 0.22 : 0), radius: dragging ? 12 : 0, y: dragging ? 10 : 0)
        .opacity(compact && leg == "未定位" ? 0.45 : 1)
        .opacity(skipped ? 0.45 : 1)
        .animation(Motion.fade, value: skipped)
        .animation(Motion.fade, value: task.completed)
        .opacity(leaving ? 0 : 1)
        // 减少动态效果: it only fades.
        .scaleEffect(leaving && !reduce ? 0.9 : 1)
        .animation(.easeInOut(duration: 0.24), value: leaving)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("row.\(task.name)")
        .accessibilityValue(run ? (skipped ? "已跳过" : task.completed ? "已完成" : "") : "")
        .accessibilityAction(named: swipeTitle) { deletable ? onDeleteNow() : onDelete() }
    }

    private var skipped: Bool { run && task.skipped }
    /// A run's step added there (not copied from the project) can be deleted; copied ones only skipped.
    private var deletable: Bool { run && task.added == true }
    private var swipeTitle: String { run && !deletable ? (task.skipped ? "恢复" : "跳过") : "删除" }

    /// Slides in from the right edge and covers the drag handle. Hidden = not in the hierarchy at
    /// all (as with the sheets), so VoiceOver and UI tests never find it; VoiceOver users get the
    /// row's 删除 action instead.
    @ViewBuilder private var deleteButton: some View {
        if revealed && deletable {
            Button(action: onDelete) {
                Text(confirming ? "确认删除" : "删除")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: confirming ? 116 : 80)
                    .frame(maxHeight: .infinity)
                    .background(Palette.danger)
                    .contentTransition(.opacity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(confirming ? "确认删除" : "删除")：\(task.name)")
            .transition(.move(edge: .trailing))
        } else if revealed && run {
            Button(action: onDelete) {
                Text(swipeTitle)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.bg)
                    .frame(width: 80)
                    .frame(maxHeight: .infinity)
                    .background(Palette.muted)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(swipeTitle)：\(task.name)")
            .transition(.move(edge: .trailing))
        } else if revealed {
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64)
                    .frame(maxHeight: .infinity)
                    .background(Palette.danger)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除：\(task.name)")
            .transition(.move(edge: .trailing))
        }
    }

    /// 地点 · 前置条件 · "N 项 ›" — folded away in 地图 mode.
    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
                if !meta.isEmpty {
                    Text(meta)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Palette.muted)
                        .contentTransition(.numericText())
                }

                if !task.place.isEmpty {
                    Label {
                        Text(task.place)
                    } icon: {
                        Image(systemName: "mappin").font(.system(size: 11))
                    }
                    .labelStyle(.tight)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
                }

                if !task.prerequisites.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(task.prerequisites, id: \.id) { PrerequisiteTag(prerequisite: $0) }
                    }
                }

                if task.childCount > 0 {
                    Button(action: onOpen) {
                        HStack(spacing: 4) {
                            Text("\(task.childCount) 项").contentTransition(.numericText())
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.accentText)
                        .frame(minHeight: Metrics.hit)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, -6)
                    .padding(.bottom, -10)
                    .accessibilityLabel("进入 \(task.name)，\(task.childCount) 项")
                }
        }
    }
}

/// 监测 on a row: a count pill for unseen news (tap → 消息), a grey pause icon when paused, or a small dot when
/// a task below has news. Nothing while watching without news. Each one fades in and out; the width follows.
struct WatchBadgeView: View {
    let task: TaskSummary
    let onMessages: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce

    private enum Kind: Equatable { case none, count(Int), paused, below }

    private var kind: Kind {
        if let w = task.watch, w.newCount > 0 { return .count(w.newCount) }
        if task.watch?.paused == true { return .paused }
        if task.watchBelow == true { return .below }
        return .none
    }

    var body: some View {
        ZStack {
            switch kind {
            case .count(let n):
                Button(action: onMessages) {
                    Text("\(n)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.onFill)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 7)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(Palette.fill, in: Capsule())
                        .frame(minWidth: Metrics.hit, minHeight: Metrics.hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(n) 条新消息")
                .transition(appear)
            case .paused:
                Image(systemName: "pause.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.muted)
                    .frame(width: Metrics.hit, height: Metrics.hit)
                    .accessibilityElement()
                    .accessibilityLabel("监测已暂停")
                    .accessibilityAddTraits(.isImage)
                    .transition(appear)
            case .below:
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 8, height: 8)
                    .frame(width: 24, height: Metrics.hit)
                    .accessibilityElement()
                    .accessibilityLabel("有新消息")
                    .accessibilityAddTraits(.isImage)
                    .transition(appear)
            case .none:
                EmptyView()
            }
        }
        .animation(reduce ? Motion.fade : Motion.settle, value: kind)
    }

    private var appear: AnyTransition { reduce ? .opacity : .scale(scale: 0.94).combined(with: .opacity) }
}

/// 三横把手: press and drag to reorder. Also adjustable with VoiceOver and the arrow keys.
struct DragHandle: View {
    let label: String
    let onChanged: (_ offset: CGFloat, _ y: CGFloat) -> Void
    let onEnded: () -> Void
    let onMove: (Int) -> Void

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Palette.muted)
            .frame(width: Metrics.hit, height: Metrics.hit)
            .contentShape(Rectangle())
            // minimumDistance 0: the handle owns its touches (touch-action: none), the rest of the
            // card still scrolls the list.
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { onChanged($0.translation.height, $0.location.y) }
                    .onEnded { _ in onEnded() }
            )
            .focusable()
            .onKeyPress(.upArrow) { onMove(-1); return .handled }
            .onKeyPress(.downArrow) { onMove(1); return .handled }
            .accessibilityElement()
            .accessibilityLabel("拖动调整顺序：\(label)")
            .accessibilityIdentifier("handle.\(label)")
            .accessibilityHint("上下轻扫调整位置")
            .accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: onMove(1)
                case .decrement: onMove(-1)
                @unknown default: break
                }
            }
    }
}

/// Icon hugging its label (Label's default spacing is too loose for 13pt meta lines).
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

extension LabelStyle where Self == TightLabelStyle {
    static var tight: TightLabelStyle { TightLabelStyle() }
}

/// Wrapping row of tags (CSS flex-wrap).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var cur = Row()
        for (i, s) in subviews.enumerated() {
            let size = s.sizeThatFits(.unspecified)
            if !cur.items.isEmpty, cur.width + spacing + size.width > width {
                rows.append(cur)
                cur = Row(y: cur.y + cur.height + spacing)
            }
            cur.width += (cur.items.isEmpty ? 0 : spacing) + size.width
            cur.height = max(cur.height, size.height)
            cur.items.append(i)
        }
        if !cur.items.isEmpty { rows.append(cur) }
        return rows
    }
}
