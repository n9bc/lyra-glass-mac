import AppKit
import Foundation
import UserNotifications

/// An operator alert from the engine host (`EngineHost::alert`): your own call spotted, a
/// weather alert, a PC clock-drift result, or the weather chime (a sound with no text).
struct ConsoleAlert: Equatable, Sendable {
    let kind: String
    let title: String
    let body: String
    let sound: Bool
}

/// How the console delivers an alert: a macOS notification, or the alert sound alone.
enum AlertDelivery: Equatable, Sendable {
    case notify(title: String, body: String, sound: Bool)
    case chime

    /// nil drops it: an alert with no text and no sound says nothing.
    nonisolated static func of(_ alert: ConsoleAlert) -> AlertDelivery? {
        if alert.title.isEmpty && alert.body.isEmpty {
            return alert.sound ? .chime : nil
        }
        return .notify(title: alert.title.isEmpty ? "Lyra Mac Edition" : alert.title, body: alert.body,
                       sound: alert.sound)
    }
}

/// Where notifications go. The app uses `UserNotificationPoster`; tests record the calls.
@MainActor
protocol NotificationPosting: AnyObject {
    func post(title: String, body: String, sound: Bool)
    func chime()
}

/// Turns engine alerts into notifications and sounds.
@MainActor
final class AlertNotifier {
    private let poster: any NotificationPosting

    init(poster: any NotificationPosting) {
        self.poster = poster
    }

    func handle(_ alert: ConsoleAlert) {
        switch AlertDelivery.of(alert) {
        case .notify(let title, let body, let sound): poster.post(title: title, body: body, sound: sound)
        case .chime: poster.chime()
        case nil: break
        }
    }
}

/// What the poster does with an alert, given the app's notification permission right now.
enum NotificationPermissionStep: Equatable, Sendable {
    /// Allowed: post it.
    case post
    /// Never asked: ask, then post if the operator allows it.
    case ask
    /// Turned off in System Settings: post nothing, but still play the sound if it has one.
    case blocked

    nonisolated static func of(_ status: UNAuthorizationStatus) -> NotificationPermissionStep {
        switch status {
        case .authorized, .provisional, .ephemeral: return .post
        case .notDetermined: return .ask
        case .denied: return .blocked
        @unknown default: return .blocked
        }
    }
}

/// Posts through `UNUserNotificationCenter`. It asks for permission on the first alert, not at
/// launch, and shows banners while Lyra Mac Edition is in front too (macOS hides them by default then).
/// The permission is read again for every alert, so turning notifications on in System Settings
/// takes effect without a relaunch.
/// Needs a bundled app: `UNUserNotificationCenter.current()` traps without a bundle identifier.
@MainActor
final class UserNotificationPoster: NotificationPosting {
    private let center: UNUserNotificationCenter
    private let delegate = ForegroundBannerDelegate()
    /// Logs the "turned off" line once per run, not on every alert.
    private var loggedBlocked = false

    init() {
        center = UNUserNotificationCenter.current()
        center.delegate = delegate
    }

    func post(title: String, body: String, sound: Bool) {
        center.getNotificationSettings { [weak self] settings in
            let step = NotificationPermissionStep.of(settings.authorizationStatus)
            Task { @MainActor in self?.carryOut(step, title: title, body: body, sound: sound) }
        }
    }

    private func carryOut(_ step: NotificationPermissionStep, title: String, body: String, sound: Bool) {
        switch step {
        case .post:
            add(title: title, body: body, sound: sound)
        case .ask:
            center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
                if let error { NSLog("[console] notification permission: %@", error.localizedDescription) }
                Task { @MainActor in
                    self?.carryOut(granted ? .post : .blocked, title: title, body: body, sound: sound)
                }
            }
        case .blocked:
            if !loggedBlocked {
                loggedBlocked = true
                NSLog("[console] notifications are off for Lyra Mac Edition in System Settings > Notifications; "
                      + "alert not shown: %@", title)
            }
            if sound { chime() }
        }
    }

    private func add(title: String, body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request) { error in
            if let error { NSLog("[console] notification not posted: %@", error.localizedDescription) }
        }
    }

    func chime() {
        NSSound.beep()
    }
}

/// Shows a notification as a banner even while Lyra Mac Edition is the active app. Private, so the app's
/// generated Objective-C header (which does not import UserNotifications) never sees it.
private final class ForegroundBannerDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
