import SwiftUI
import WidgetKit

/// Everything Ada puts outside the app: the Home and Lock Screen widget, and on iOS 18 and later the
/// Control Center controls, which can also go on the Action button and the Lock Screen.
@main
struct AdaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        AdaWidget()
        AdaLiveActivityWidget()
        if #available(iOS 18.0, *) {
            TalkToAdaControl()
            NewChatControl()
        }
    }
}
