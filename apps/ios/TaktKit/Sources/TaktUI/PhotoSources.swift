import PhotosUI
import SwiftUI

#if os(iOS)
import AVFoundation
import UIKit

/// The system camera; hands over the shot.
struct CameraView: UIViewControllerRepresentable {
    static var available: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// Whether the camera may be used, asking the first time.
    static func allowed() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }

    let onShot: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onShot: onShot) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onShot: (Data?) -> Void
        init(onShot: @escaping (Data?) -> Void) { self.onShot = onShot }

        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            onShot((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95))
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onShot(nil) }
    }
}
#endif

extension View {
    /// 相册, several at a time (no permission needed: the system picker hands over only what was picked).
    /// `onPick` gets the photos one by one, last picked first, so the first one ends up on top; nil = unreadable.
    func album(isPresented: Binding<Bool>, onPick: @escaping (Data?) async -> Void) -> some View {
        modifier(Album(isPresented: isPresented, onPick: onPick))
    }
}

private struct Album: ViewModifier {
    @Binding var isPresented: Bool
    let onPick: (Data?) async -> Void
    @State private var picked: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: $isPresented, selection: $picked, maxSelectionCount: 20, selectionBehavior: .ordered, matching: .images)
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task { for i in items.reversed() { await onPick(try? await i.loadTransferable(type: Data.self)) } }
            }
    }
}
