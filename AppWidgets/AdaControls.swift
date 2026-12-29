import AppIntents
import SwiftUI
import WidgetKit

/// "Talk to Ada" for Control Center, the Lock Screen and the Action button: one press opens a voice chat.
@available(iOS 18.0, *)
struct TalkToAdaControl: ControlWidget {
    static let kind = "com.starlacortes.ada.control.talk"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: TalkToAdaIntent()) {
                Label("Talk to Ada", systemImage: "waveform")
            }
        }
        .displayName("Talk to Ada")
        .description("Opens Ada straight into a voice chat.")
    }
}

/// "New chat" for Control Center and the Action button.
@available(iOS 18.0, *)
struct NewChatControl: ControlWidget {
    static let kind = "com.starlacortes.ada.control.newchat"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: NewChatIntent()) {
                Label("New chat", systemImage: "square.and.pencil")
            }
        }
        .displayName("New Ada chat")
        .description("Opens a new, empty chat with Ada.")
    }
}
