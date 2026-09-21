import SwiftUI
import UIKit
import PhotosUI

// MARK: - Share presentation
//
// UIActivityViewController is a *presentation* controller, not sheet content.
// Wrapped in a UIViewControllerRepresentable and handed to SwiftUI's `.sheet`
// it renders as a blank white sheet — which is exactly what every share in the
// app used to do. It has to be presented by a real view controller instead.
enum SharePresenter {

    /// Presents the system share sheet from whatever is currently on screen.
    @MainActor
    static func present(_ items: [Any]) {
        guard !items.isEmpty else { return }
        // A share is almost always fired from inside a sheet that may still be
        // settling, and presenting on a controller mid-transition silently does
        // nothing. One runloop turn is enough to land after it.
        DispatchQueue.main.async { show(items) }
    }

    @MainActor
    private static func show(_ items: [Any]) {
        guard let presenter = topViewController() else { return }

        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)

        // iPad presents this as a popover and will crash without an anchor.
        if let pop = vc.popoverPresentationController {
            pop.sourceView = presenter.view
            pop.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                    y: presenter.view.bounds.midY,
                                    width: 0, height: 0)
            pop.permittedArrowDirections = []
        }

        presenter.present(vc, animated: true)
    }

    /// The app's standard payload: the rendered share card, plus its jink.quest
    /// link as TEXT.
    ///
    /// The link is deliberately a String and not a URL. A receiving extension
    /// picks which of the offered item types it wants, and given both, Messages,
    /// Notes and most social targets take the URL and silently drop the image —
    /// which is why shares were arriving as a bare link. As text the address
    /// rides along in the compose field (still auto-detected as a tappable link)
    /// and the card image survives.
    ///
    /// Not wrapped in a UIActivityItemSource with LPLinkMetadata either: that
    /// left LinkPresentation sitting on the unreachable jink.quest host
    /// (`Cannot issue sandbox extension for URL:`) and the sheet came up blank.
    @MainActor
    static func present(image: UIImage?, url: URL) {
        var items: [Any] = []
        if let image { items.append(image) }
        items.append(url.absoluteString)
        present(items)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first

        guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
                ?? scene?.windows.first?.rootViewController else { return nil }

        // Walk to the frontmost controller — shares are almost always fired
        // from inside a sheet, and presenting on a covered controller is a no-op.
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

// MARK: - Image Picker (PHPickerViewController)

struct ImagePickerView: UIViewControllerRepresentable {
    @Binding var selectedImage: UIImage?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: ImagePickerView
        init(_ parent: ImagePickerView) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                return
            }
            provider.loadObject(ofClass: UIImage.self) { image, _ in
                DispatchQueue.main.async {
                    self.parent.selectedImage = image as? UIImage
                }
            }
        }
    }
}
