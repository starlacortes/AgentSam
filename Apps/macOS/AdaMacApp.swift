import SwiftUI

@main
struct AdaMacApp: App {
    @StateObject private var model = AdaModel()

    var body: some Scene {
        WindowGroup {
            AdaRootView(model: model)
                .frame(minWidth: 380, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 780)
        .commands {
            // One window: a second one would share the same signed-in page and confuse the Back button.
            CommandGroup(replacing: .newItem) {}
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
