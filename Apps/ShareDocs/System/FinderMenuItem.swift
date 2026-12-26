import FinderSync
import Observation

/// Whether the user has switched the Finder extension on. Only they can, in System Settings.
@MainActor @Observable
final class FinderMenuItem {
    private(set) var isEnabled = FIFinderSyncController.isExtensionEnabled

    func refresh() {
        isEnabled = FIFinderSyncController.isExtensionEnabled
    }

    func openSystemSettings() {
        FIFinderSyncController.showExtensionManagementInterface()
    }
}
