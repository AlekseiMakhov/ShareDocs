import Observation
import ServiceManagement
import os

/// Opening the app at login. The system keeps the setting; the person may also change it in System Settings → General →
/// Login Items.
@MainActor @Observable
final class LoginItem {
    enum State {
        case enabled, disabled
        /// Registered, but the person has to allow it in System Settings.
        case needsApproval
    }

    private static let log = Logger(subsystem: "inco.sharedocs", category: "login-item")

    private(set) var state = LoginItem.read()

    /// Reads the state again: it may change in System Settings while the app runs.
    func refresh() {
        state = Self.read()
    }

    func set(_ isEnabled: Bool) {
        do {
            if isEnabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Self.log.error("changing the login item failed: \(error, privacy: .public)")
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func read() -> State {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .needsApproval
        default: .disabled
        }
    }
}
