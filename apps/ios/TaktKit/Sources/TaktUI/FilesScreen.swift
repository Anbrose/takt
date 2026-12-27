import SwiftUI
import TaktAPI

/// 文件 (prototype Files.dc.html): a project's photos in two columns, newest first. ＋ adds from the camera or the
/// album; a tap opens one; a long press carries it to a step.
struct FilesScreen: View {
    @Bindable var files: FilesModel
    let targets: StepTargets
    let projectName: String
    /// The run the files were opened from.
    let run: String?
    let onBack: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce

    @State private var viewing = FileViewing()
    @State private var drag: FilesDrag
    @State private var dialOpen = false
    @State private var album = false
    @State private var camera = false

    init(files: FilesModel, targets: StepTargets, projectName: String, run: String?, onBack: @escaping () -> Void) {
        self.files = files
        self.targets = targets
        self.projectName = projectName
        self.run = run
        self.onBack = onBack
        _drag = State(initialValue: FilesDrag(files: files, targets: targets))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            grid
        }
        .background(Palette.bg.ignoresSafeArea())
        .overlay { scrim }
        .overlay(alignment: .bottomTrailing) { dial }
        .overlay(alignment: .bottom) { dock }
        .overlay { ghost }
        .accessibilityHidden(viewing.id != nil)
        .overlay { FileViewer(files: files, viewing: viewing, targets: targets) }
        .overlay(alignment: .top) { TextToast(text: $files.notice) }
        .album(isPresented: $album, onPick: add)
        #if os(iOS)
        .fullScreenCover(isPresented: $camera) {
            CameraView { shot in
                camera = false
                if let shot { Task { await add(shot) } }
            }
            .ignoresSafeArea()
        }
        #endif
        .task { await files.load() }
        .task { await targets.load(preferred: run) }
        .onChange(of: reduce, initial: true) { _, r in drag.reduce = r }
        .sensoryFeedback(.impact(weight: .light), trigger: drag.id) { _, id in id != nil }
        .sensoryFeedback(.selection, trigger: drag.hover) { _, h in h != nil }
    }

    private func add(_ data: Data?) async {
        guard let data else {
            files.notice = "添加失败"
            return
        }
        await files.add(data)
    }

    private var header: some View {
        HStack(spacing: 0) {
            BackButton(action: onBack)
            VStack(alignment: .leading, spacing: 2) {
                Text(projectName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.muted).lineLimit(1)
                Text("文件").font(.system(size: 24, weight: .bold)).foregroundStyle(Palette.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
        }
        .padding(EdgeInsets(top: 12, leading: Metrics.gutter, bottom: 12, trailing: Metrics.gutter))
    }

    // MARK: Photos

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 12) {
                ForEach(files.files) { f in
                    tile(f).transition(reduce ? .opacity : .scale(scale: 0.86).combined(with: .opacity))
                }
            }
            .padding(EdgeInsets(top: 4, leading: Metrics.gutter, bottom: 96, trailing: Metrics.gutter))
            .animation(reduce ? Motion.fade : Motion.collapse, value: files.files.map(\.id))
        }
        .scrollDisabled(drag.id != nil)
    }

    private func tile(_ f: FileItem) -> some View {
        let label = targets.label(f)
        return Button { if !drag.justDragged { viewing.open(f.id) } } label: {
            FilePhoto(url: files.photoURL(f.id), ready: files.local.contains(f.id))
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
                .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius))
        }
        .buttonStyle(.plain)
        .carried(f.id, by: drag, home: { viewing.frames[f.id].map { CGPoint(x: $0.midX, y: $0.midY + 56) } })
        .viewable(f.id, in: viewing)
        .overlay(alignment: .bottomLeading) {
            ZStack {
                if let label { StepPill(name: label).transition(.opacity) }
            }
            .animation(Motion.fade, value: label)
            .opacity(viewing.id == f.id ? 0 : 1)
            .animation(Motion.fade, value: viewing.id == f.id)
        }
        .opacity(drag.id == f.id ? 0.35 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("照片" + (label.map { "，\($0)" } ?? ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { viewing.open(f.id) }
        .accessibilityIdentifier("file")
    }

    // MARK: Drag

    private var dock: some View {
        ZStack {
            if drag.dockMounted {
                StepDock(
                    targets: targets, file: files.file(drag.id), hover: drag.hover, scroll: drag.scroll,
                    onFrame: { drag.report($0, $1) })
                // Slid out by its offset and only then taken away: nothing of it is left on screen either way.
                .offset(y: drag.dockUp || reduce ? 0 : StepDock.out)
                .opacity(drag.dockUp || !reduce ? 1 : 0)
                .transition(.asymmetric(insertion: reduce ? .opacity : .offset(y: StepDock.out), removal: .identity))
            }
        }
        .allowsHitTesting(false)
    }

    /// The photo above the finger.
    private var ghost: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            if let id = drag.id {
                FilePhoto(url: files.photoURL(id), ready: files.local.contains(id))
                    .frame(width: 96, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accent, lineWidth: 2))
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 12)
                    .scaleEffect(drag.phase == .into && !reduce ? 0.2 : 1)
                    .opacity(drag.phase == .follow ? 1 : 0)
                    .position(x: drag.point.x - origin.x, y: drag.point.y - origin.y - (drag.phase == .into ? 0 : 56))
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: ＋

    private var scrim: some View {
        ZStack {
            if dialOpen {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .onTapGesture { setDial(false) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
    }

    private var dial: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if dialOpen {
                #if os(iOS)
                if CameraView.available {
                    dialButton("拍照", "camera") {
                        Task { if await CameraView.allowed() { camera = true } else { files.notice = "无法拍照" } }
                    }
                    .transition(dialTransition(delay: 0.04))
                }
                #endif
                dialButton("相册", "photo") { album = true }.transition(dialTransition(delay: 0))
            }
            Button { setDial(!dialOpen) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Palette.onFill)
                    .rotationEffect(.degrees(dialOpen ? 45 : 0))
                    .frame(width: 56, height: 56)
                    .background(Palette.fill, in: Circle())
                    .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(dialOpen ? "关闭" : "添加")
            .accessibilityIdentifier("files.add")
        }
        .padding(.trailing, Metrics.gutter)
        .padding(.bottom, 16)
        .opacity(drag.id == nil ? 1 : 0)
        .allowsHitTesting(drag.id == nil)
    }

    private func dialButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button {
            setDial(false)
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                Text(title).font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(Palette.text)
            .padding(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 18))
            .frame(height: 48)
            .background(Palette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func dialTransition(delay: Double) -> AnyTransition {
        if reduce { return .opacity }
        let t = AnyTransition.offset(y: 12).combined(with: .scale(scale: 0.94, anchor: .bottomTrailing)).combined(with: .opacity)
        return .asymmetric(insertion: t.animation(Motion.dial.delay(delay)), removal: t.animation(Motion.dial))
    }

    private func setDial(_ on: Bool) { withAnimation(reduce ? Motion.fade : Motion.dial) { dialOpen = on } }
}

/// The step a photo is on.
private struct StepPill: View {
    let name: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "mappin").font(.system(size: 11, weight: .bold))
            Text(name).font(.system(size: 13, weight: .bold)).lineLimit(1)
        }
        .foregroundStyle(Palette.onFill)
        .padding(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 10))
        .frame(height: 26)
        .background(Palette.fill, in: Capsule())
        .padding(8)
    }
}

private extension View {
    /// A long press (320 ms) lifts file `id`. Before iOS 18 the viewer's 步骤 button is the way.
    @ViewBuilder func carried(_ id: String, by drag: FilesDrag, home: @escaping () -> CGPoint?) -> some View {
        #if canImport(UIKit)
        if #available(iOS 18, *) {
            gesture(LiftPress(
                space: .global, hold: 0.32,
                onLift: { drag.lift(id, at: $0) },
                onMove: { drag.move(id, to: $0) },
                onEnd: { drag.end(id, released: $0, home: home()) }))
        } else {
            self
        }
        #else
        self
        #endif
    }
}
