import Combine
import UIKit
import UserNotifications

@MainActor
final class PushCenter: ObservableObject {
    static let shared = PushCenter()

    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var registrationMessage: String?
    @Published private(set) var route: String?
    @Published private(set) var deviceToken: String?
    let queueUpdate = PassthroughSubject<String, Never>()

    var signedIn = false
    var visibleEventID: String?

    func syncPermission(register: Bool = false) async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorization = settings.authorizationStatus
        if register && [.authorized, .provisional, .ephemeral].contains(authorization) {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func enable() async {
        await syncPermission()
        if authorization == .notDetermined {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                registrationMessage = "Notification permission is unavailable right now."
            }
        }
        await syncPermission(register: true)
    }

    func setToken(_ data: Data) {
        registrationMessage = nil
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
    }

    func registrationFailed() {
        registrationMessage = "Push registration is unavailable for this build or device."
    }

    func uploadFailed() {
        registrationMessage = "Couldn’t register this device. Notification setup will retry when Next Hit opens."
    }

    func clearRoute() {
        route = nil
    }

    func recordTap(_ eventID: String?) {
        // Retain a cold-launch route until Keychain session restoration finishes.
        guard let eventID, UUID(uuidString: eventID) != nil else { return }
        route = eventID.lowercased()
    }

    func presentation(_ eventID: String?) -> UNNotificationPresentationOptions {
        let normalized = eventID?.lowercased()
        switch AlertPresentation.decide(eventID: normalized, visibleEventID: visibleEventID, signedIn: signedIn) {
        case .ignore:
            return []
        case .quietRefresh:
            if let normalized { queueUpdate.send(normalized) }
            return []
        case .banner:
            return [.banner, .sound, .list]
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushCenter.shared.setToken(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushCenter.shared.registrationFailed()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let eventID = notification.request.content.userInfo["eventID"] as? String
        return await PushCenter.shared.presentation(eventID)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let eventID = response.notification.request.content.userInfo["eventID"] as? String
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await PushCenter.shared.recordTap(eventID)
        }
    }
}
