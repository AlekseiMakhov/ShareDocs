import AppKit
import ShareTransfer
@preconcurrency import UserNotifications

/// Tells about files that arrived. A click shows them in Finder.
@MainActor
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter { .current() }

    override init() {
        super.init()
        center.delegate = self
    }

    /// Asks for the permission with the first accepted files, when it is clear what it is for. The system asks once.
    func askOnce() {
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    }

    func received(_ item: HistoryItem) {
        let content = UNMutableNotificationContent()
        content.title = Words.items(item.items)
        content.body = "Received from \(item.person)"
        content.sound = .default
        content.userInfo = ["places": item.places.map(\.path)]
        center.add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let paths = response.notification.request.content.userInfo["places"] as? [String] ?? []
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(filePath: $0) }) }
    }
}
