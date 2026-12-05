import SwiftUI
import TaktAPI

/// 进行中: one card per active run (name · news dot · done / total · progress bar), finished runs dimmed below.
/// 左滑 shows 删除; a second tap on it (确认删除) deletes.
struct RunsListView: View {
    @Bindable var runs: RunsModel
    let onOpen: (Run) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// Run whose 删除 is showing; one at a time.
    @State private var swiped: String?
    /// 删除 was tapped once: it now reads 确认删除.
    @State private var confirming = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(runs.active, id: \.id) { r in
                    SwipeToDelete(
                        revealed: swiped == r.id, confirming: confirming && swiped == r.id, name: r.name,
                        onSwipe: { swipe(r.id, $0) }, onDelete: { delete(r.id) }
                    ) {
                        ActiveRunCard(run: r)
                    } onTap: {
                        open(r)
                    }
                    .transition(rowTransition)
                }
                if !runs.finished.isEmpty {
                    Color.clear.frame(height: 8).accessibilityHidden(true)
                }
                ForEach(runs.finished, id: \.id) { r in
                    SwipeToDelete(
                        revealed: swiped == r.id, confirming: confirming && swiped == r.id, name: r.name,
                        onSwipe: { swipe(r.id, $0) }, onDelete: { delete(r.id) }
                    ) {
                        FinishedRunCard(run: r)
                    } onTap: {
                        open(r)
                    }
                    .transition(rowTransition)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 4)
            .padding(.bottom, 88)
            .motion(Motion.settle, value: runs.active.map(\.id) + runs.finished.map(\.id), reduce: reduce)
        }
    }

    private var rowTransition: AnyTransition {
        reduce ? .opacity : .asymmetric(insertion: .offset(y: -8).combined(with: .opacity), removal: .opacity)
    }

    private func swipe(_ id: String, _ open: Bool) {
        Motion.with(Motion.settle, reduce: reduce) {
            swiped = open ? id : (swiped == id ? nil : swiped)
            confirming = false
        }
    }

    private func open(_ run: Run) {
        // While a 删除 is showing, a tap just closes it.
        if swiped != nil {
            Motion.with(Motion.settle, reduce: reduce) {
                swiped = nil
                confirming = false
            }
            return
        }
        onOpen(run)
    }

    private func delete(_ id: String) {
        guard confirming else {
            Motion.with(Motion.settle, reduce: reduce) { confirming = true }
            return
        }
        Motion.with(Motion.settle, reduce: reduce) {
            swiped = nil
            confirming = false
        }
        Task { await runs.delete(id) }
    }
}

/// A card that slides left over a red 删除 (80 pt, 116 pt once it reads 确认删除).
private struct SwipeToDelete<Card: View>: View {
    let revealed: Bool
    let confirming: Bool
    let name: String
    let onSwipe: (_ open: Bool) -> Void
    let onDelete: () -> Void
    @ViewBuilder let card: () -> Card
    let onTap: () -> Void

    private var width: CGFloat { revealed ? (confirming ? 116 : 80) : 0 }

    var body: some View {
        card()
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
            .onTapGesture(perform: onTap)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { v in
                        let dx = v.translation.width, dy = v.translation.height
                        guard abs(dx) > 40, abs(dx) > abs(dy) * 1.5 else { return }
                        onSwipe(dx < 0)
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityAction(named: "删除") { onDelete() }
            .offset(x: -width)
            .background(alignment: .trailing) { deleteButton }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
    }

    /// Not in the hierarchy until 左滑 (VoiceOver users get the card's 删除 action).
    @ViewBuilder private var deleteButton: some View {
        if revealed {
            Button(action: onDelete) {
                Text(confirming ? "确认删除" : "删除")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(Palette.danger)
                    .contentTransition(.opacity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .transition(.move(edge: .trailing))
        }
    }
}

/// name · news dot · done / total, and a progress bar.
private struct ActiveRunCard: View {
    let run: Run
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var fraction: CGFloat { run.total > 0 ? CGFloat(run.done) / CGFloat(run.total) : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(run.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 8, height: 8)
                    .opacity(run.watchNews == true ? 1 : 0)
                    .frame(width: run.watchNews == true ? 8 : 0)
                Text("\(run.done) / \(run.total)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
                    .contentTransition(.numericText())
            }
            Capsule()
                .fill(Palette.line)
                .frame(height: 6)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(Palette.accent).frame(width: g.size.width * fraction)
                    }
                }
                .clipShape(Capsule())
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius).strokeBorder(Palette.line, lineWidth: 1.5))
        .motion(Motion.settle, value: run.done, reduce: reduce)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(run.name)
        .accessibilityValue("\(run.done) / \(run.total)" + (run.watchNews == true ? "，有新消息" : ""))
        .accessibilityIdentifier("run.\(run.name)")
    }
}

/// A finished run: dimmed, with a check.
private struct FinishedRunCard: View {
    let run: Run

    var body: some View {
        HStack(spacing: 8) {
            Text(run.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius).strokeBorder(Palette.line, lineWidth: 1.5))
        .opacity(0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(run.name)
        .accessibilityValue("已完成")
        .accessibilityIdentifier("run.\(run.name)")
    }
}

enum PlanTab: Equatable { case plan, runs }

/// 规划 | 进行中: the fill highlight slides; 进行中 carries the number of active runs.
struct PlanTabs: View {
    @Binding var tab: PlanTab
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        HStack(spacing: 0) {
            item(.plan, "规划")
            item(.runs, "进行中")
        }
        .padding(4)
        .background(alignment: .leading) {
            GeometryReader { g in
                let w = (g.size.width - 8) / 2
                RoundedRectangle(cornerRadius: 9)
                    .fill(Palette.fill)
                    .frame(width: w, height: g.size.height - 8)
                    .offset(x: 4 + (tab == .runs ? w : 0), y: 4)
            }
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).strokeBorder(Palette.line, lineWidth: 1))
        .motion(Motion.segment, value: tab, reduce: reduce)
    }

    private func item(_ t: PlanTab, _ title: String) -> some View {
        let on = tab == t
        return Button {
            Motion.with(Motion.segment, reduce: reduce) { tab = t }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                if t == .runs && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(on ? Palette.fill : Palette.onFill)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(on ? Palette.onFill : Palette.fill, in: Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(on ? Palette.onFill : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(t == .runs ? "\(count)" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(Motion.fade, value: count)
    }
}
