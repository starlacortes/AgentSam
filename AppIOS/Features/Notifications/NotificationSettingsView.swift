import SwiftUI
import UserNotifications

/// Account menu → Notifications: turn them on, choose which, hide previews, send a test.
struct NotificationSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var push = PushNotifications.shared
    @State private var testSent = false

    private var preferences: PushPreferences { push.status?.preferences ?? PushPreferences() }
    private var deniedByIOS: Bool { push.authorization == .denied }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { push.isEnabled && !deniedByIOS },
                        set: { on in Task { on ? await push.enable() : await push.disable() } }
                    )) {
                        Text(pushText("Notifications"))
                    }
                    .disabled(push.isWorking || deniedByIOS)
                    .accessibilityIdentifier("push.enabled")
                } footer: {
                    Text(pushText("Ada tells you when she needs your approval, when a job or an automation is done, and when she replies while you're away from the chat."))
                }
                .listRowBackground(AdaTheme.panel)

                if deniedByIOS {
                    Section {
                        Label(pushText("Notifications are off for Ada in iPhone Settings."), systemImage: "bell.slash")
                            .foregroundStyle(AdaTheme.ink)
                        Button(pushText("Open Settings")) {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
                    }
                    .listRowBackground(AdaTheme.panel)
                }

                if push.isEnabled, !deniedByIOS, let problem = push.status?.problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(AdaTheme.gold2)
                            .accessibilityIdentifier("push.serverProblem")
                    }
                    .listRowBackground(AdaTheme.panel)
                }

                if push.isEnabled, !deniedByIOS {
                    Section {
                        toggle(pushText("Approvals"), detail: pushText("Approve or deny right from the notification."), \.approvals, id: "approvals")
                        toggle(pushText("Finished jobs"), detail: nil, \.jobs, id: "jobs")
                        toggle(pushText("Automations"), detail: pushText("When a scheduled or triggered run ends."), \.automations, id: "automations")
                        toggle(pushText("Replies"), detail: pushText("Not while that chat is open on this iPhone."), \.replies, id: "replies")
                    } header: {
                        Text(pushText("Tell me about"))
                    }
                    .listRowBackground(AdaTheme.panel)

                    Section {
                        toggle(pushText("Show previews"), detail: pushText("Off shows only \"Ada replied\" or \"Ada needs your approval\"."), \.previews, id: "previews")
                    }
                    .listRowBackground(AdaTheme.panel)

                    Section {
                        Button {
                            Task { testSent = await push.sendTest() }
                        } label: {
                            HStack {
                                Text(pushText("Send a test notification"))
                                Spacer()
                                if push.isWorking { ProgressView() }
                                else if testSent { Image(systemName: "checkmark").foregroundStyle(AdaTheme.accent) }
                            }
                        }
                        .disabled(push.isWorking || push.deviceToken == nil || push.status?.configured == false)
                        .accessibilityIdentifier("push.test")
                    } footer: {
                        if testSent { Text(pushText("Sent. It can take a few seconds to arrive.")) }
                    }
                    .listRowBackground(AdaTheme.panel)
                }

                if let error = push.errorMessage {
                    Section {
                        AdaErrorMessage(message: error)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
            .navigationTitle(pushText("Notifications"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(pushText("Done")) { dismiss() }
                }
            }
            .task {
                await push.refreshAuthorization()
                await push.loadStatus()
            }
            // Back from iPhone Settings: pick up a changed permission.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await push.refreshAuthorization() } }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func toggle(_ title: String, detail: String?, _ key: WritableKeyPath<PushPreferences, Bool>, id: String) -> some View {
        Toggle(isOn: Binding(
            get: { preferences[keyPath: key] },
            set: { value in
                var changed = preferences
                changed[keyPath: key] = value
                Task { await push.setPreferences(changed) }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(AdaTheme.ink)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(AdaTheme.secondaryText)
                }
            }
        }
        .disabled(push.status?.registered != true)
        .accessibilityIdentifier("push.\(id)")
    }
}

/// A one-time offer in the chat list to turn notifications on. Hidden once answered either way.
struct NotificationsOffer: View {
    @AppStorage("ada.push.offerAnswered") private var answered = false
    @State private var push = PushNotifications.shared

    /// UI tests start from a clean slate; the offer would move every row they look for.
    private var hiddenForUITests: Bool { ProcessInfo.processInfo.arguments.contains("-AdaResetConnection") }

    var body: some View {
        if !answered, !hiddenForUITests, push.authorizationKnown, !push.isEnabled, push.authorization == .notDetermined {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        Text(pushText("Get a notification when Ada needs your approval or finishes a job."))
                            .font(.callout)
                            .foregroundStyle(AdaTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "bell.badge").foregroundStyle(AdaTheme.gold2)
                    }
                    HStack(spacing: 12) {
                        Button(pushText("Turn on")) {
                            answered = true
                            Task { await push.enable() }
                        }
                        .buttonStyle(AdaPrimaryButtonStyle())
                        .accessibilityIdentifier("push.offer.enable")
                        Button(pushText("Not now")) { answered = true }
                            .buttonStyle(AdaSecondaryButtonStyle())
                            .accessibilityIdentifier("push.offer.dismiss")
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(AdaTheme.panel)
        }
    }
}
