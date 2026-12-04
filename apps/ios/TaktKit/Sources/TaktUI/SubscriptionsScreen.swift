import SwiftUI
import TaktAPI

/// 订阅: every task with 「使用AI获取信息」 on, grouped by project, then 已开始 (faded).
/// Tap opens the task's 消息; swipe left stops it (清除 for ended ones) after a confirmation,
/// since stopping drops the collected news.
struct SubscriptionsScreen: View {
    @Bindable var model: SubscriptionsModel
    let onBack: () -> Void
    let onOpen: (WatchListItem) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pending: WatchListItem?

    var body: some View {
        VStack(spacing: 0) {
            header
            List {
                ForEach(model.groups) { g in
                    Section {
                        ForEach(g.items, id: \.task.id) { item in
                            row(item)
                        }
                    } header: {
                        Text(g.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .padding(.leading, 4)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .animation(reduce ? Motion.fade : Motion.collapse, value: model.items?.map(\.task.id))
            .opacity(model.items == nil ? 0 : 1)
            .animation(Motion.fade, value: model.items == nil)
        }
        .background(Palette.bg.ignoresSafeArea())
        .task { await model.load() }
        .confirmationDialog(
            pending.map { "停止订阅「\($0.task.name)」？" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { item in
            Button(item.ended ? "清除" : "停止", role: .destructive) {
                Task { _ = await model.stop(item.task.id) }
            }
        } message: { _ in
            Text("已收集的消息会一起删除")
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            BackButton(action: onBack).accessibilityIdentifier("subscriptions.back")
            Text("订阅")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
        }
        .padding(EdgeInsets(top: 12, leading: Metrics.gutter, bottom: 12, trailing: Metrics.gutter))
    }

    private func row(_ item: WatchListItem) -> some View {
        Button { onOpen(item) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.task.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(sub(item))
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let n = item.task.watch?.newCount, n > 0 {
                    Text("\(n)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(Capsule().fill(Palette.accent))
                } else if item.task.watch?.paused == true {
                    Image(systemName: "pause.circle")
                        .font(.system(size: 18))
                        .foregroundStyle(Palette.muted)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.muted)
            }
            .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 12))
            .frame(minHeight: 64)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius)
                    .fill(Palette.surface)
                    .strokeBorder(Palette.line, lineWidth: 1.5)
            )
            .opacity(item.ended ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(item))
        .accessibilityIdentifier("subscriptions.row")
        .listRowInsets(EdgeInsets(top: 4, leading: Metrics.gutter, bottom: 4, trailing: Metrics.gutter))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(item.ended ? "清除" : "停止") { pending = item }
                .tint(Palette.stop)
        }
    }

    /// 「第 3 天 · 12月20日 10:00」: the levels between the project and the task, then the start.
    private func sub(_ item: WatchListItem) -> String {
        let tz = TimeZone(identifier: item.timeZone) ?? .current
        let start = item.task.startsAt.map { WatchText.start($0, in: tz) }
        let parts = (item.path.isEmpty ? [] : [item.path.joined(separator: " › ")]) + (start.map { [$0] } ?? [])
        return parts.joined(separator: " · ")
    }

    private func label(_ item: WatchListItem) -> String {
        var s = item.task.name + "，" + sub(item)
        if let n = item.task.watch?.newCount, n > 0 { s += "，\(n) 条新消息" }
        if item.task.watch?.paused == true { s += "，已暂停" }
        return s
    }
}
