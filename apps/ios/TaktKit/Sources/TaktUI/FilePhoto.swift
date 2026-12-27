import SwiftUI

/// Decoded photos, by file and size, so a photo that was on screen is there at once when it shows again.
@MainActor
private enum PhotoCache {
    static let images: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 120 << 20
        return c
    }()
}

/// A kept photo filling its frame; plain while it is still on its way to this phone. Fades in once decoded.
struct FilePhoto: View {
    /// Big enough for a tile or a thumbnail at 3×.
    static let small = 720

    let url: URL
    /// The photo is on this phone.
    let ready: Bool
    var pixels = FilePhoto.small
    /// What shows until then.
    var placeholder = Palette.soft
    @State private var image: CGImage?

    init(url: URL, ready: Bool, pixels: Int = FilePhoto.small, placeholder: Color = Palette.soft) {
        self.url = url
        self.ready = ready
        self.pixels = pixels
        self.placeholder = placeholder
        _image = State(initialValue: PhotoCache.images.object(forKey: Self.key(url, pixels)))
    }

    private static func key(_ url: URL, _ pixels: Int) -> NSString { "\(pixels) \(url.path)" as NSString }

    var body: some View {
        placeholder
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .task(id: ready) {
                guard ready, image == nil else { return }
                let (url, pixels) = (url, pixels)
                let loaded = await Task.detached(priority: .userInitiated) { FileImage.load(url, maxPixels: pixels) }.value
                guard let loaded else { return }
                PhotoCache.images.setObject(loaded, forKey: Self.key(url, pixels), cost: loaded.bytesPerRow * loaded.height)
                withAnimation(Motion.fade) { image = loaded }
            }
    }
}

/// 66 × 88 photos of one step (执行 card, 编辑任务); a tap opens the viewer from there.
struct FileStrip<Trailing: View>: View {
    static var height: CGFloat { 88 }

    let items: [FileItem]
    let files: FilesModel
    let viewing: FileViewing
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(items) { f in
                    Button { viewing.open(f.id, radius: 10) } label: {
                        FilePhoto(url: files.photoURL(f.id), ready: files.local.contains(f.id))
                            .frame(width: 66, height: FileStrip.height)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .viewable(f.id, in: viewing)
                    // Said outright: iOS 17 leaves out a button whose label is only a decorative image.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("照片")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { viewing.open(f.id, radius: 10) }
                    .accessibilityIdentifier("strip.file")
                    .transition(.scale(scale: 0.86).combined(with: .opacity))
                }
                trailing
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(height: Self.height)
    }
}

/// 文件: opens the project's files area (project and 执行 headers).
struct FilesButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "folder")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(width: Metrics.hit, height: Metrics.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("文件")
        .accessibilityIdentifier("files.open")
    }
}
