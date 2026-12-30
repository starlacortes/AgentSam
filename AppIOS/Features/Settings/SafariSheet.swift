import SafariServices
import SwiftUI

/// A web page in an in-app Safari sheet, for Google sign-in. Closing it hands control back to the app.
struct SafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(AdaTheme.accent)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// A URL that can drive `.sheet(item:)`.
struct SheetURL: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }
}
