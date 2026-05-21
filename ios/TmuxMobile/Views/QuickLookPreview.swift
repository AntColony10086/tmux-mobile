import SwiftUI
import QuickLook
import UIKit

/// SwiftUI wrapper around `QLPreviewController` (spec § 7 of
/// file-browser). Shows the supplied file URL with native iOS preview
/// UI (zoom, page nav, share, etc.). On dismiss, fires `onDismiss` so
/// the caller can delete the temp file from the browser cache.
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: QLPreviewController, context: Context) {
        // No update — single static file URL per preview instance.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, onDismiss: onDismiss)
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let url: URL
        let onDismiss: () -> Void

        init(url: URL, onDismiss: @escaping () -> Void) {
            self.url = url
            self.onDismiss = onDismiss
        }

        func numberOfPreviewItems(in c: QLPreviewController) -> Int { 1 }

        func previewController(_ c: QLPreviewController,
                                previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }

        func previewControllerWillDismiss(_ c: QLPreviewController) {
            onDismiss()
        }
    }
}
