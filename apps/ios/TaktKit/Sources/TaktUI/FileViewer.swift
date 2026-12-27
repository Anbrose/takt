import SwiftUI

/// The photo a screen has opened, and where its thumbnails are (global), so it grows out of one and back into it.
@MainActor
@Observable
final class FileViewing {
    private(set) var id: String?
    /// Corner radius of the thumbnail it came from.
    private(set) var radius: CGFloat = 14
    @ObservationIgnored fileprivate(set) var frames: [String: CGRect] = [:]

    func open(_ id: String, radius: CGFloat = 14) {
        guard self.id == nil else { return }
        self.radius = radius
        self.id = id
    }

    fileprivate func closed() { id = nil }
}

extension View {
    /// Marks a thumbnail of file `id`: the viewer starts here, and it is out of sight while the viewer has it.
    func viewable(_ id: String, in viewing: FileViewing) -> some View {
        opacity(viewing.id == id ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewing.frames[id] = $0 }
            .onDisappear { viewing.frames[id] = nil }
    }
}

/// Full-screen photo (canvas: 大图): grows from its thumbnail; × closes, the pin puts it on a step, 删除 asks once.
/// Pinch or double-tap to read small print.
struct FileViewer: View {
    let files: FilesModel
    let viewing: FileViewing
    let targets: StepTargets

    var body: some View {
        ZStack {
            if let id = viewing.id, let file = files.file(id) {
                Stage(file: file, files: files, viewing: viewing, targets: targets).id(id)
            }
        }
        // The file went away under it (deleted on another phone).
        .onChange(of: viewing.id != nil && files.file(viewing.id) == nil) { _, gone in if gone { viewing.closed() } }
    }

    private struct Stage: View {
        let file: FileItem
        let files: FilesModel
        let viewing: FileViewing
        let targets: StepTargets
        @Environment(\.accessibilityReduceMotion) private var reduce

        @State private var grown = false
        /// It has finished growing: the sharp copy may go on top (added on the way, it would already be at full size).
        @State private var settled = false
        @State private var dock = false
        @State private var confirming = false
        @State private var zoom: CGFloat = 1
        @State private var pan: CGSize = .zero
        @GestureState private var pinch: CGFloat = 1
        @GestureState private var slide: CGSize = .zero

        private static let ink = Color(red: 14 / 255, green: 14 / 255, blue: 16 / 255)
        private static let control = Color(red: 43 / 255, green: 43 / 255, blue: 49 / 255)
        private static let grow = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.38)

        var body: some View {
            GeometryReader { geo in
                let all = geo.frame(in: .global)
                ZStack {
                    Self.ink.opacity(grown ? 1 : 0)
                    photo(all)
                    chrome.opacity(grown ? 1 : 0)
                    dockLayer
                }
            }
            .ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .onAppear {
                targets.reveal(file)
                withAnimation(reduce ? Motion.fade : Self.grow) { grown = true } completion: { settled = true }
            }
            // The steps may have changed since the screen under it loaded them.
            .task { await targets.load() }
        }

        // MARK: Photo

        private func photo(_ all: CGRect) -> some View {
            let room = CGSize(width: all.width - 48, height: all.height - 260)
            let k = min(room.width / CGFloat(file.width), room.height / CGFloat(file.height))
            let full = CGSize(width: CGFloat(file.width) * k, height: CGFloat(file.height) * k)
            let centre = CGPoint(x: all.width / 2, y: all.height / 2 - 10)
            let from = reduce ? nil : viewing.frames[file.id]
            let size = grown ? full : from?.size ?? full
            let at = grown ? centre : from.map { CGPoint(x: $0.midX - all.minX, y: $0.midY - all.minY) } ?? centre
            let url = files.photoURL(file.id), ready = files.local.contains(file.id)
            return ZStack {
                FilePhoto(url: url, ready: ready, placeholder: grown ? Self.control : Palette.soft)
                if settled { FilePhoto(url: url, ready: ready, pixels: FileImage.maxPixels, placeholder: .clear) }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: grown ? 14 : viewing.radius))
            .scaleEffect(scale)
            .offset(offset(full, all.size))
            // With no thumbnail to come from (or 减少动态效果) it just fades.
            .opacity(grown || from != nil ? 1 : 0)
            .position(at)
            .gesture(pinching(full, all.size))
            .simultaneousGesture(sliding(full, all.size), including: zoom > 1 ? .all : .subviews)
            .onTapGesture(count: 2) {
                withAnimation(reduce ? Motion.fade : Motion.settle) {
                    zoom = zoom > 1 ? 1 : 2.5
                    pan = .zero
                }
            }
            .accessibilityElement()
            .accessibilityLabel("照片")
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("viewer.photo")
        }

        private var scale: CGFloat { min(max(zoom * pinch, 0.8), 6) }

        private func offset(_ photo: CGSize, _ room: CGSize) -> CGSize {
            clamp(CGSize(width: pan.width + slide.width, height: pan.height + slide.height), scale, photo, room)
        }

        /// Keeps the enlarged photo over the screen.
        private func clamp(_ o: CGSize, _ s: CGFloat, _ photo: CGSize, _ room: CGSize) -> CGSize {
            let x = max((photo.width * s - room.width) / 2 + 24, 0), y = max((photo.height * s - room.height) / 2 + 100, 0)
            guard s > 1 else { return .zero }
            return CGSize(width: min(max(o.width, -x), x), height: min(max(o.height, -y), y))
        }

        private func pinching(_ photo: CGSize, _ room: CGSize) -> some Gesture {
            MagnifyGesture()
                .updating($pinch) { v, s, _ in s = v.magnification }
                .onEnded { v in
                    zoom = min(max(zoom * v.magnification, 0.8), 6)
                    withAnimation(Motion.settle) {
                        zoom = min(max(zoom, 1), 5)
                        pan = clamp(pan, zoom, photo, room)
                    }
                }
        }

        private func sliding(_ photo: CGSize, _ room: CGSize) -> some Gesture {
            DragGesture()
                .updating($slide) { v, s, _ in s = v.translation }
                .onEnded { v in
                    pan = clamp(
                        CGSize(width: pan.width + v.translation.width, height: pan.height + v.translation.height), zoom, photo, room)
                }
        }

        // MARK: Controls

        private var chrome: some View {
            VStack(spacing: 0) {
                HStack {
                    Button { close() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: Metrics.hit, height: Metrics.hit)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("viewer.close")
                    Spacer()
                }
                .padding(.horizontal, 12)
                Spacer()
                HStack(spacing: 8) {
                    if !targets.runs.isEmpty { pin } else { Spacer(minLength: 0) }
                    delete
                }
                .padding(.horizontal, Metrics.gutter)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .safeAreaPadding(.top, 60)
            .padding(.bottom, 36)
            .animation(Motion.fade, value: targets.runs.isEmpty)
        }

        private var pin: some View {
            let name = targets.label(file)
            return Button { setDock(true) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "mappin")
                    Text(name ?? "步骤").lineLimit(1).contentTransition(.opacity)
                }
                .font(.system(size: 16, weight: .bold))
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Self.control, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("viewer.step")
            .animation(Motion.fade, value: name)
        }

        /// The first tap widens it to 确认, the second deletes.
        private var delete: some View {
            Button {
                if confirming {
                    let id = file.id
                    close { Task { await files.delete(id) } }
                } else {
                    withAnimation(reduce ? Motion.fade : Motion.introSheet) { confirming = true }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash").font(.system(size: 17, weight: .semibold))
                    Text("确认")
                        .font(.system(size: 15, weight: .bold))
                        .fixedSize()
                        .frame(width: confirming ? 32 : 0, alignment: .leading)
                        .clipped()
                        .opacity(confirming ? 1 : 0)
                }
                .frame(width: confirming ? 104 : 52, height: 52)
                .background(confirming ? Palette.danger : Self.control, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
            }
            .accessibilityLabel(confirming ? "确认删除" : "删除")
            .accessibilityIdentifier("viewer.delete")
        }

        private var dockLayer: some View {
            ZStack(alignment: .bottom) {
                if dock {
                    Color.black.opacity(0.32)
                        .onTapGesture { setDock(false) }
                        .accessibilityLabel("关闭")
                        .accessibilityAddTraits(.isButton)
                        .transition(.opacity)
                    StepDock(targets: targets, file: file, onPick: { run, step in
                        let same = file.step(in: run)?.taskId == step.id
                        Task { await files.setStep(file.id, run: run, to: same ? nil : (step.id, step.name)) }
                        setDock(false)
                    })
                    .transition(reduce ? .opacity : .offset(y: StepDock.out))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }

        private func setDock(_ on: Bool) {
            if on { targets.reveal(file) }
            withAnimation(reduce ? Motion.fade : Motion.dock) { dock = on }
        }

        private func close(then done: @escaping () -> Void = {}) {
            withAnimation(reduce ? Motion.fade : Self.grow) {
                grown = false
                dock = false
                zoom = 1
                pan = .zero
            } completion: {
                viewing.closed()
                done()
            }
        }
    }
}
