import SwiftUI

/// 开始: a bottom sheet with only the start date and time (project time), and 开始.
struct StartRunSheet: View {
    @Binding var isPresented: Bool
    let timeZone: TimeZone
    /// Starts the run; true when it started (the sheet then closes).
    let onStart: (Date) async -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var at = Date()
    @State private var submitting = false

    var body: some View {
        // Closed = not in the hierarchy (VoiceOver and UI tests never find it); transitions keep the slide / fade.
        ZStack(alignment: .bottom) {
            if isPresented {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture(perform: close)
                    .accessibilityLabel("关闭")
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)

                form
                    .transition(reduce ? .opacity : .move(edge: .bottom))
                    .zIndex(1)
            }
        }
        .motion(Motion.sheet, value: isPresented, reduce: reduce)
        .onChange(of: isPresented) { _, open in if open { at = Self.nextHour(timeZone) } }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("开始").font(.system(size: 18, weight: .bold)).foregroundStyle(Palette.text)
            VStack(alignment: .leading, spacing: 6) {
                Text("开始时间").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.muted)
                DatePicker("开始时间", selection: $at, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .environment(\.timeZone, timeZone)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).strokeBorder(Palette.accent, lineWidth: 1))
            }
            WideButton(title: "开始", kind: .primary, height: 52, busy: submitting, action: submit)
                .disabled(submitting)
                .padding(.top, 4)
                .accessibilityIdentifier("start.confirm")
        }
        .padding(EdgeInsets(top: 20, leading: Metrics.gutter, bottom: 12, trailing: Metrics.gutter))
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20)
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.18), radius: 16, y: -8)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// The next full hour in the project's time zone.
    static func nextHour(_ timeZone: TimeZone, from now: Date = Date()) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let hour = cal.dateInterval(of: .hour, for: now)?.start ?? now
        return cal.date(byAdding: .hour, value: 1, to: hour) ?? now
    }

    private func submit() {
        guard !submitting else { return }
        submitting = true
        Task {
            let ok = await onStart(at)
            submitting = false
            if ok { close() }
        }
    }

    private func close() {
        Motion.with(Motion.sheet, reduce: reduce) { isPresented = false }
    }
}
