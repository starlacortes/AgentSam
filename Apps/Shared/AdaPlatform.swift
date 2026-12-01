import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The few things that differ between iPhone and Mac: opening links outside the app, JavaScript dialogs,
/// and handing a downloaded file to the person.
@MainActor
enum AdaPlatform {
    static func openExternally(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    /// Shows a message from the page. `confirm` adds a Cancel button. The completion gets true for OK.
    static func showDialog(message: String, confirm: Bool, completion: @escaping (Bool) -> Void) {
        #if os(iOS)
        guard let presenter = topViewController() else { completion(false); return }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if confirm {
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in completion(false) })
        }
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in completion(true) })
        presenter.present(alert, animated: true)
        #else
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: String(localized: "OK"))
        if confirm { alert.addButton(withTitle: String(localized: "Cancel")) }
        completion(alert.runModal() == .alertFirstButtonReturn)
        #endif
    }

    /// A finished download: the share sheet on iPhone (Save to Files, AirDrop, Open in…), a Save panel on Mac.
    static func deliver(_ file: URL) {
        #if os(iOS)
        guard let presenter = topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        presenter.present(sheet, animated: true)
        #else
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.lastPathComponent
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.copyItem(at: file, to: destination)
        }
        #endif
    }

    #if os(iOS)
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var controller = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        return controller
    }
    #endif
}
