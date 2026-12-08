import SwiftUI
import UIKit
import UserNotifications
import OSLog

// Shared handoff for the APNs device token. The app delegate captures the token
// asynchronously from the system; the account layer reads it once the user is
// signed in and uploads it to the backend. The local single-device demo never
// needs this and keeps working with no account and no token.
@MainActor final class PushRegistrar: ObservableObject {
    static let shared = PushRegistrar()
    nonisolated static let logger = Logger(subsystem: "com.aditya.steadydemo", category: "Push")
    @Published private(set) var registration: Registration?

    struct Registration: Equatable {
        let token: String
        let attempt = UUID()
    }

    private init() {}

    func update(_ hexToken: String) {
        Self.logger.info("Received an APNs device token")
        registration = Registration(token: hexToken)
    }

    func requestAuthorizationAndRegister() async {
        let center = UNUserNotificationCenter.current()
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]),
                  !Task.isCancelled else { return }
            UIApplication.shared.registerForRemoteNotifications()
        } catch {
            Self.logger.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Calm foreground presentation; the same banner style used by the local demo.
        completionHandler([.banner, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        // Tapping a feeling or activity-ended reminder opens the app straight to the 1-5 rating screen.
        let id = response.notification.request.identifier
        if id.hasPrefix(FeelingReminders.identifierPrefix) || id.hasPrefix(ActivityReminders.identifierPrefix),
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in FeelingPrompt.shared.isShowing = true }
        }
        completionHandler()
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in PushRegistrar.shared.update(hex) }
    }
    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        let error = error as NSError
        PushRegistrar.logger.error("APNs registration failed: \(error.domain, privacy: .public) \(error.code)")
    }
}

@main struct SteadyApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let notificationDelegate = NotificationDelegate()
    init() { UNUserNotificationCenter.current().delegate = notificationDelegate }
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store).tint(Color.accentColor)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { Task { await FeelingReminders.shared.refresh() } }
                }
        }
    }
}
