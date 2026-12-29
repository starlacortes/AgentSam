import Foundation
import Observation
import UIKit
import UserNotifications

/// Ada's iPhone notifications: asking permission, handing the device token to Ada's server, showing
/// or hiding alerts while the app is open, opening the right chat on a tap, and answering approvals
/// straight from the notification with Approve or Deny.
@MainActor
@Observable
final class PushNotifications: NSObject {
    static let shared = PushNotifications()

    static let approvalCategory = "ADA_APPROVAL"
    static let approveAction = "ADA_APPROVE"
    static let denyAction = "ADA_DENY"
    private static let enabledKey = "ada.push.enabled"

    /// What iOS allows for Ada.
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// False until iOS has been asked once this launch, so nothing flashes before the answer.
    private(set) var authorizationKnown = false
    /// The token Apple gave this install, lowercase hex.
    private(set) var deviceToken: String?
    /// What Ada's server says about this iPhone, once asked.
    private(set) var status: PushStatus?
    private(set) var errorMessage: String?
    private(set) var isWorking = false
    /// A chat a tapped notification asked to open. The chat list opens it and clears it.
    var chatToOpen: UUID?

    /// Whether the person turned notifications on in Ada. Off until they do, and stays off once they turn it off.
    private(set) var isEnabled: Bool = UserDefaults.standard.bool(forKey: PushNotifications.enabledKey) {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }

    /// Chats on screen right now (a chat, or voice mode over it). Their notifications stay quiet while the app is open.
    private var visibleChats: [UUID: Int] = [:]
    /// The connection to register with, set while signed in.
    private var api: (any AdaPushAPI)?
    private var tokenWaiters: [CheckedContinuation<String?, Never>] = []

    // MARK: Launch

    /// Called before launch finishes, so a tap or an Approve that launched the app reaches us.
    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let approve = UNNotificationAction(identifier: Self.approveAction, title: pushText("Approve"), options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: Self.denyAction, title: pushText("Deny"), options: [.authenticationRequired, .destructive])
        let approval = UNNotificationCategory(identifier: Self.approvalCategory, actions: [approve, deny], intentIdentifiers: [], options: [])
        center.setNotificationCategories([approval])
    }

    /// Signed in: refresh the token with Apple and Ada each launch, as Apple asks, when notifications are on.
    func connected(api: any AdaPushAPI) {
        self.api = api
        Task {
            await refreshAuthorization()
            if isEnabled, authorization == .authorized || authorization == .provisional || authorization == .ephemeral {
                UIApplication.shared.registerForRemoteNotifications()
            } else {
                await loadStatus()
            }
        }
    }

    /// Signing out: this iPhone stops getting this account's notifications.
    func signingOut(api: any AdaPushAPI) {
        self.api = nil
        status = nil
        guard let token = deviceToken else { return }
        Task { try? await api.unregisterPush(token: token) }
    }

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        authorizationKnown = true
    }

    // MARK: Turning on and off

    /// Asks iOS (the first time), gets a token from Apple and registers it with Ada.
    func enable() async {
        guard api != nil else { return }
        isWorking = true
        defer { isWorking = false }
        errorMessage = nil
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorization()
            guard granted else {
                isEnabled = false
                return
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        isEnabled = true
        UIApplication.shared.registerForRemoteNotifications()
        // The token arrives through the app delegate; wait a little for it so the screen can show the result.
        _ = await waitForToken()
    }

    func disable() async {
        isEnabled = false
        UIApplication.shared.unregisterForRemoteNotifications()
        guard let api, let token = deviceToken else { return }
        isWorking = true
        defer { isWorking = false }
        try? await api.unregisterPush(token: token)
        await loadStatus()
    }

    func setPreferences(_ preferences: PushPreferences) async {
        guard let api, let token = deviceToken else { return }
        let previous = status
        status?.preferences = preferences
        do {
            status = try await api.setPushPreferences(preferences, token: token)
            errorMessage = nil
        } catch {
            status = previous
            errorMessage = error.localizedDescription
        }
    }

    /// Asks Ada's server to send this iPhone a test notification. Returns true when Apple accepted it.
    func sendTest() async -> Bool {
        guard let api, let token = deviceToken else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await api.sendTestPush(token: token)
            errorMessage = result.delivered > 0 ? nil : (status?.problem ?? pushText("Ada's server couldn't deliver the test. Try again in a minute."))
            return result.delivered > 0
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func loadStatus() async {
        guard let api else { return }
        do {
            status = try await api.pushStatus(token: deviceToken)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Tokens from Apple

    func didRegister(deviceToken data: Data) {
        let token = data.hexToken
        deviceToken = token
        tokenWaiters.forEach { $0.resume(returning: token) }
        tokenWaiters = []
        guard isEnabled, let api else { return }
        Task {
            do {
                status = try await api.registerPush(token: token, environment: .current, label: UIDevice.current.name, preferences: nil)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func didFailToRegister(_ error: Error) {
        errorMessage = pushText("This iPhone couldn't get a notification address from Apple. Check that it's online, then try again.")
        tokenWaiters.forEach { $0.resume(returning: nil) }
        tokenWaiters = []
    }

    private func waitForToken() async -> String? {
        if let deviceToken { return deviceToken }
        return await withCheckedContinuation { continuation in
            tokenWaiters.append(continuation)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                if let index = self.tokenWaiters.firstIndex(where: { _ in true }) {
                    self.tokenWaiters.remove(at: index).resume(returning: self.deviceToken)
                }
            }
        }
    }

    // MARK: Chats on screen

    func chatAppeared(_ id: UUID) {
        visibleChats[id, default: 0] += 1
        // Opening a chat settles its notifications.
        removeDelivered { $0.conversationID == id }
    }

    func chatDisappeared(_ id: UUID) {
        guard let count = visibleChats[id] else { return }
        visibleChats[id] = count > 1 ? count - 1 : nil
    }

    var visibleChatIDs: Set<UUID> { Set(visibleChats.keys) }

    /// Approvals Ada no longer waits for leave Notification Center when the app opens.
    func clearExpiredApprovals(now: Date = Date()) {
        removeDelivered { payload in payload.kind == .approval && (payload.expiresAt.map { $0 < now } ?? false) }
    }

    func removeDelivered(where matches: @escaping (PushPayload) -> Bool) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { notifications in
            let ids = notifications.compactMap { notification -> String? in
                guard let payload = PushPayload(userInfo: notification.request.content.userInfo), matches(payload) else { return nil }
                return notification.request.identifier
            }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    // MARK: Approve or Deny from the notification

    /// Answers an approval with the saved connection. Works while the app is closed: iOS starts it in the background.
    nonisolated static func answer(approve: Bool, payload: PushPayload) async {
        guard let conversationID = payload.conversationID, let actionID = payload.actionID else { return }
        guard let client = savedClient() else {
            await tell(title: pushText("Couldn't answer Ada"), body: pushText("Open Ada and sign in, then answer the request in the chat."), payload: payload)
            return
        }
        do {
            _ = try await client.decide(actionID: actionID, approve: approve, conversationID: conversationID)
        } catch let error as AdaAPIError {
            let body: String
            if case .conflict = error {
                body = pushText("This request was already answered or has expired.")
            } else {
                body = error.localizedDescription
            }
            await tell(title: approve ? pushText("Not approved") : pushText("Not denied"), body: body, payload: payload)
        } catch {
            await tell(title: approve ? pushText("Not approved") : pushText("Not denied"), body: error.localizedDescription, payload: payload)
        }
    }

    /// The connection the app saved when the person signed in.
    nonisolated static func savedClient() -> AdaAPIClient? {
        guard let raw = UserDefaultsServerURLStore().readServerURL(), !raw.isEmpty,
              let token = try? KeychainTokenStore().readToken(), !token.isEmpty else { return nil }
        #if DEBUG
        let allowsLocal = true
        #else
        let allowsLocal = false
        #endif
        guard let url = try? ServerURLValidator.normalize(raw, allowsLocalHTTP: allowsLocal) else { return nil }
        return AdaAPIClient(baseURL: url, token: token)
    }

    /// A local notification saying an answer didn't go through. Tapping it opens the chat.
    nonisolated private static func tell(title: String, body: String, payload: PushPayload) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var ada: [String: Any] = ["kind": PushPayload.Kind.reply.rawValue]
        if let conversationID = payload.conversationID {
            ada["conversationID"] = conversationID.uuidString
            content.threadIdentifier = conversationID.uuidString
        }
        content.userInfo = ["ada": ada]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

extension PushNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard let payload = PushPayload(userInfo: notification.request.content.userInfo) else { return [.banner, .list, .sound] }
        let visible = await MainActor.run { PushNotifications.shared.visibleChatIDs }
        return payload.showsWhileOpen(visibleChats: visible) ? [.banner, .list, .sound] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let payload = PushPayload(userInfo: response.notification.request.content.userInfo) else { return }
        switch response.actionIdentifier {
        case PushNotifications.approveAction:
            await PushNotifications.answer(approve: true, payload: payload)
        case PushNotifications.denyAction:
            await PushNotifications.answer(approve: false, payload: payload)
        case UNNotificationDefaultActionIdentifier:
            guard let id = payload.conversationID else { return }
            await MainActor.run { PushNotifications.shared.chatToOpen = id }
        default:
            return
        }
    }
}

/// Receives the device token from Apple; SwiftUI has no other way to get it.
final class AdaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PushNotifications.shared.configure()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushNotifications.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushNotifications.shared.didFailToRegister(error)
    }
}
