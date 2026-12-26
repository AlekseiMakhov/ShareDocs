import AppKit
import ShareTransfer
@preconcurrency import UserNotifications

/// Tells about files that arrived. A click shows them in Finder.
@MainActor
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    enum Permission {
        case notAsked, allowed, denied
    }

    private var center: UNUserNotificationCenter { .current() }

    override init() {
        super.init()
        center.delegate = self
    }

    var permission: Permission {
        get async {
            switch await center.notificationSettings().authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .denied
            default: .allowed
            }
        }
    }

    /// The system asks the person once; later calls change nothing.
    func ask() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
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
