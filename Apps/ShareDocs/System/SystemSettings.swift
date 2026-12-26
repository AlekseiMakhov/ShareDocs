import AppKit

/// The panes of System Settings where the person changes what the system asked once.
@MainActor
enum SystemSettings {
    static func openLocalNetwork() { open("com.apple.preference.security?Privacy_LocalNetwork") }
    static func openNotifications() { open("com.apple.Notifications-Settings.extension") }

    private static func open(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
