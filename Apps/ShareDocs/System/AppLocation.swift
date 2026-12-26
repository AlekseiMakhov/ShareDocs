import Foundation

enum AppLocation {
    /// Whether the app runs from the disk image it came in, or from the read-only copy macOS makes of an app that was
    /// not moved after the download. The Finder menu item and opening at login would break as soon as it is gone.
    static var isTemporary: Bool { isTemporary(Bundle.main.bundleURL) }

    static func isTemporary(_ app: URL) -> Bool {
        let path = app.path(percentEncoded: false)
        return path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }
}
