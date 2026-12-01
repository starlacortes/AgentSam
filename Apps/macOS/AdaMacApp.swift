import SwiftUI

@main
struct AdaMacApp: App {
    @StateObject private var model = AdaModel()

    var body: some Scene {
        WindowGroup {
            AdaRootView(model: model)
                .frame(minWidth: 380, minHeight: 520)
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Reload") { model.reload() }.keyboardShortcut("r")
                Button("Back") { model.goBack() }.keyboardShortcut("[")
                Button("Forward") { model.goForward() }.keyboardShortcut("]")
                Divider()
                Button("Change Server…") { model.askForServer() }
            }
        }
    }
}
