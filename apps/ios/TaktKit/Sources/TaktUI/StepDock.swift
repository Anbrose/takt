import SwiftUI

/// The bottom panel to put a photo on a step (canvas: 拖到步骤): runs, their stages, the steps. Tapped in the
/// viewer; under a drag it reports where everything is and shows what the finger is over.
struct StepDock: View {
    enum Zone: Hashable { case run(String), stage(String), step(String), list }

    /// Asked for by a drag resting at the list's edge.
    struct Scroll: Equatable {
        var step: String
        var top: Bool
    }

    static let height: CGFloat = 340
    /// How far down it is wholly off screen, with the home indicator's strip and its shadow.
    static let out: CGFloat = 440

    @Bindable var targets: StepTargets
    let file: FileItem?
    var hover: String?
    var scroll: Scroll?
    var onFrame: ((Zone, CGRect?) -> Void)?
    var onPick: (_ run: String, _ step: StepTargets.Step) -> Void = { _, _ in }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var width: CGFloat = 358

    var body: some View {
        VStack(spacing: 8) {
            if targets.runs.count > 1 {
                chips(targets.runs.map { ($0.id, $0.name) }, on: targets.runId, zone: Zone.run) { targets.select(run: $0) }
            }
            if let stages = targets.run?.stages, stages.count > 1 {
                chips(stages.map { ($0.id, $0.name) }, on: targets.stageId, zone: Zone.stage) { targets.select(stage: $0) }
                    .id(targets.runId)
                    .transition(.opacity)
            }
            steps
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(EdgeInsets(top: 16, leading: Metrics.gutter, bottom: 0, trailing: Metrics.gutter))
        .frame(height: Self.height, alignment: .top)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20)
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.18), radius: 16, y: -8)
                .ignoresSafeArea(edges: .bottom)
        }
        .animation(Motion.fade, value: targets.runId)
        .animation(Motion.fade, value: targets.stageId)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dock")
    }

    /// Equal shares of the row while they fit; more than that scrolls, the chosen one kept in the middle.
    private func chips(
        _ items: [(id: String, name: String)], on: String?, zone: @escaping (String) -> Zone, pick: @escaping (String) -> Void
    ) -> some View {
        let share = max((width - 8 * CGFloat(items.count - 1)) / CGFloat(items.count), Metrics.hit)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.id) { item in
                        let chosen = item.id == on
                        Button { withAnimation(Motion.fade) { pick(item.id) } } label: {
                            Text(item.name)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(chosen ? Palette.onFill : Palette.text)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(minWidth: share, minHeight: Metrics.hit)
                                .background(chosen ? Palette.fill : Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Metrics.controlRadius)
                                        .strokeBorder(chosen ? Palette.fill : Palette.line, lineWidth: 1.5))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("dock.\(item.name)")
                        .reports(zone(item.id), onFrame)
                        .id(item.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(height: Metrics.hit)
            .onChange(of: on, initial: true) { _, id in
                withAnimation(reduce ? nil : Motion.settle) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var steps: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(targets.stage?.steps ?? []) { s in row(s).id(s.id) }
                }
                .id(targets.stageId)
                .transition(.opacity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .reports(.list, onFrame)
            .onChange(of: scroll) { _, to in
                guard let to else { return }
                withAnimation(.linear(duration: 0.2)) { proxy.scrollTo(to.step, anchor: to.top ? .top : .bottom) }
            }
        }
    }

    private func row(_ s: StepTargets.Step) -> some View {
        let hot = hover == s.id
        let here = targets.runId.flatMap { file?.step(in: $0) }?.taskId == s.id
        return Button { if let run = targets.runId { onPick(run, s) } } label: {
            HStack(spacing: 8) {
                Text(s.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "mappin")
                    .font(.system(size: 14, weight: .bold))
                    .opacity(hot || here ? 1 : 0)
            }
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(hot || here ? Palette.accentText : Palette.text)
            .padding(.horizontal, 14)
            .frame(height: Metrics.hit)
            .background(Palette.soft.opacity(hot ? 1 : 0), in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(hot && !reduce ? 1.02 : 1)
        .animation(.easeInOut(duration: 0.18), value: hot)
        .accessibilityAddTraits(here ? .isSelected : [])
        .accessibilityIdentifier("dock.step.\(s.name)")
        .reports(.step(s.id), onFrame)
    }
}

private extension View {
    /// Tells a drag where this is (global), and when it is gone.
    @ViewBuilder func reports(_ zone: StepDock.Zone, _ onFrame: ((StepDock.Zone, CGRect?) -> Void)?) -> some View {
        if let onFrame {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrame(zone, $0) }
                .onDisappear { onFrame(zone, nil) }
        } else {
            self
        }
    }
}
