import SwiftUI

@main
struct AdaiOSApp: App {
    @StateObject private var model = AdaModel()

    var body: some Scene {
        WindowGroup {
            AdaRootView(model: model)
        }
    }
}
