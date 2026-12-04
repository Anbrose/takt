import SwiftUI
import TaktAPI

/// 编辑任务's 「使用AI获取关于「任务」的信息」: switch, then (folding open) the 提前 segments and the keyword chips.
/// Dimmed and locked while the task has no 开始时间.
///
/// The fold animates in the transaction that flips `on` / `watch.startsAt` (the form wraps both), so the whole
/// sheet moves as one: 保存 stays put and the top edge rises. Opening, the height unfolds and the content fades
/// in 0.1 s later; closing, the content fades out first and the form folds after it (the form delays the fold).
struct WatchSection: View {
    @Bindable var watch: WatchModel
    @Binding var on: Bool
    /// The task's name as the form has it now.
    let taskName: String
    /// The keyword being typed in the inline field.
    let draft: KeywordDraft
    /// Shown as a chevron while a watch exists: opens 消息.
    var onMessages: (() -> Void)?
    @FocusState private var keywordFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var open: Bool { on && watch.canEnable }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            VStack(alignment: .leading, spacing: 10) {
                LeadPicker(lead: $watch.draftLead)
                chips
            }
            // Folds like the canvas's grid-template-rows 1fr → 0fr: laid out, clipped while the height collapses.
            .frame(height: open ? nil : 0, alignment: .top)
            .clipped()
            .animation(fade) { $0.opacity(open ? 1 : 0) }
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
        }
        .opacity(watch.canEnable ? 1 : 0.4)
        .animation(Motion.fade, value: watch.canEnable)
    }

    /// The content's fade: after the unfold has started when opening, before the fold when closing.
    private var fade: Animation {
        if reduce { return Motion.fade }
        return open ? .easeOut(duration: 0.22).delay(0.1) : .easeIn(duration: 0.14)
    }

    private var title: String { "使用AI获取关于「\(taskName)」的信息" }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.accentText)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.text)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onMessages, watch.isWatching {
                Button(action: onMessages) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: Metrics.hit, height: Metrics.hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("消息")
                .transition(.opacity)
            }
            Toggle(title, isOn: $on)
                .toggleStyle(WatchSwitchStyle())
                // Also while the watch hasn't loaded: its state is unknown.
                .disabled(!watch.canEnable || watch.view == nil)
                .accessibilityIdentifier("watch.switch")
        }
        .frame(minHeight: Metrics.hit)
        .animation(Motion.fade, value: watch.isWatching)
    }

    private var chips: some View {
        FlowLayout(spacing: 8) {
            ForEach(watch.draftKeywords, id: \.self) { k in
                KeywordChip(text: k) {
                    withAnimation(reduce ? Motion.fade : Motion.settle) { watch.removeKeyword(k) }
                }
                .transition(chipTransition)
            }
            if let text = draft.text {
                TextField("", text: Binding { text } set: { draft.text = $0 })
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 12)
                    .frame(width: 128, height: 36)
                    .background(Palette.bg, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.accent, lineWidth: 1.5))
                    .focused($keywordFocused)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .submitLabel(.done)
                    .onSubmit(commit)
                    .accessibilityLabel("关键词")
                    .accessibilityIdentifier("watch.keyword")
                    .transition(chipTransition)
            } else if watch.draftKeywords.count < WatchModel.maxKeywords {
                Button(action: startTyping) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.accentText)
                        .frame(width: 36, height: 36)
                        .overlay(Circle().strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                        .frame(width: Metrics.hit, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, -4)
                .accessibilityLabel("添加关键词")
                .transition(chipTransition)
            }
        }
        .animation(reduce ? Motion.fade : Motion.settle, value: watch.draftKeywords)
        .animation(reduce ? Motion.fade : Motion.settle, value: draft.text == nil)
        .onChange(of: keywordFocused) { _, focused in
            // Leaving the field keeps what was typed (保存 adds it); an empty field just closes.
            if !focused, draft.text?.trimmingCharacters(in: .whitespaces).isEmpty == true { draft.text = nil }
        }
    }

    private var chipTransition: AnyTransition {
        reduce ? .opacity : .scale(scale: 0.94).combined(with: .opacity)
    }

    private func startTyping() {
        draft.text = ""
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            keywordFocused = true
        }
    }

    /// Return: the keyword joins the chips and the field closes.
    private func commit() {
        withAnimation(reduce ? Motion.fade : Motion.settle) {
            watch.addKeyword(draft.text ?? "")
            draft.text = nil
        }
    }
}

/// The inline keyword field's text (nil = the dashed + shows). A reference, so typing redraws only the chips,
/// not the whole sheet.
@MainActor
@Observable
final class KeywordDraft {
    var text: String?
}

/// One keyword: soft pill with ×.
struct KeywordChip: View {
    let text: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Text(text).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除 \(text)")
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(Palette.accentText)
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .frame(height: 36)
        .background(Palette.soft, in: Capsule())
    }
}

/// 1小时 · 1天 · 1个月 with a sliding highlight.
struct LeadPicker: View {
    @Binding var lead: WatchLead
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let options: [(WatchLead, String)] = [(._1h, "1小时"), (._1d, "1天"), (._1m, "1个月")]

    private var index: Int { Self.options.firstIndex { $0.0 == lead } ?? 1 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.options, id: \.0) { option, title in
                let on = option == lead
                Button { lead = option } label: {
                    Text(title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(on ? Palette.onFill : Palette.text)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 9)
                    .fill(Palette.fill)
                    .frame(width: g.size.width / 3)
                    .offset(x: g.size.width / 3 * CGFloat(index))
            }
        }
        .padding(4)
        .background(Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).strokeBorder(Palette.line, lineWidth: 1))
        .animation(reduce ? Motion.fade : Motion.collapse, value: lead)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("提前")
    }
}

/// 52×32 switch from the canvas; the knob slides 20 pt. Keeps Toggle's own accessibility (a switch).
struct WatchSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeBody(configuration: Configuration) -> some View {
        Capsule()
            .fill(configuration.isOn ? Palette.fill : Palette.line)
            .frame(width: 52, height: 32)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    .frame(width: 26, height: 26)
                    .padding(.leading, 3)
                    .offset(x: configuration.isOn ? 20 : 0)
            }
            .frame(minHeight: Metrics.hit)
            .contentShape(Rectangle())
            .onTapGesture { if enabled { configuration.isOn.toggle() } }
            .animation(reduce ? Motion.fade : Motion.toggle, value: configuration.isOn)
    }
}
