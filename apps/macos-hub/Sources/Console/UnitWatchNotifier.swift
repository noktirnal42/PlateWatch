import AccountabilityKit
import Foundation
import UserNotifications

/// Optional local alert for unit watches: a macOS notification on this Mac only. No telemetry; nothing is sent anywhere.
@MainActor
enum UnitWatchNotifier {
    /// Ask once; a watch's `notifyOnMatch` toggle stays local.
    static func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Post one local notification. Content carries only what the alert itself shows.
    static func post(_ alert: UnitWatchAlert) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Unit watched: \(alert.sighting.unitNumber.isEmpty ? "unknown unit" : alert.sighting.unitNumber) · \(alert.sighting.agencyKey ?? "agency?")"
        content.body = "\(alert.sighting.geohash6) · \(alert.sighting.capturedAt.formatted(date: .abbreviated, time: .shortened))"
        content.sound = nil
        try? await center.add(UNNotificationRequest(identifier: alert.id.uuidString, content: content, trigger: nil))
    }

    /// Wire a store's local alerts to macOS notifications.
    static func connect(store: UnitWatchStore) {
        store.notificationSink = { alert in await post(alert) }
    }
}
