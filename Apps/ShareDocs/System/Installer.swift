import AppKit
import os

/// Puts the app into Applications when it was opened right from its disk image, and opens it there. Without this a
/// person would have to drag it: nothing tells an app that it was copied, so it could not open by itself.
@MainActor
enum Installer {
    enum Failure: LocalizedError {
        case stillOpen

        var errorDescription: String? { "The old version is still open. Quit it and try again." }
    }

    /// Given to the installed copy, so that it shows itself: otherwise an update would end without a sign.
    static let installedArgument = "--installed"

    private static let log = Logger(subsystem: "inco.sharedocs", category: "installer")

    /// Whether the app runs from a disk image, or from the read-only copy macOS makes of an app that was not moved
    /// after the download. The Finder menu item and opening at login would break as soon as it is gone.
    static var isNeeded: Bool {
        let app = Bundle.main.bundleURL
        let isReadOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        return isReadOnly || app.path(percentEncoded: false).contains("/AppTranslocation/")
    }

    /// Asks the person, installs the app and quits this copy.
    static func offer() async {
        #if DEBUG
            if let folder = DebugTools.applications {
                do {
                    try await openInstalled(install(into: folder))
                } catch {
                    log.error("installing failed: \(error, privacy: .public)")
                }
                return NSApp.terminate(nil)
            }
        #endif
        let folder = URL(filePath: "/Applications", directoryHint: .isDirectory)
        let installed = version(at: place(in: folder))
        // Nothing to copy when the same or a newer version is there.
        let isInstalled = installed.map { $0.compare(version, options: .numeric) != .orderedAscending } ?? false

        let alert = NSAlert()
        if let installed {
            alert.messageText = isInstalled ? "ShareDocs \(installed) is already installed" : "Update ShareDocs?"
            alert.informativeText =
                isInstalled
                ? "The disk image is not needed any more."
                : "Version \(installed) in Applications will be replaced with \(version). People and settings stay."
            alert.addButton(withTitle: isInstalled ? "Open" : "Update and Open")
        } else {
            alert.messageText = "Move ShareDocs to Applications?"
            alert.informativeText = "It opens from there right away. The disk image is not needed after that."
            alert.addButton(withTitle: "Move and Open")
        }
        alert.addButton(withTitle: "Quit")
        alert.window.level = .floating
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return NSApp.terminate(nil) }

        do {
            try await openInstalled(isInstalled ? place(in: folder) : install(into: folder))
        } catch {
            log.error("installing failed: \(error, privacy: .public)")
            let alert = NSAlert(error: error)
            alert.messageText = "ShareDocs could not be moved"
            alert.informativeText = "\(error.localizedDescription)\n\nDrag it to the Applications folder yourself."
            alert.window.level = .floating
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    /// Copies this app into a folder, in place of an older one, and returns where it is.
    static func install(into folder: URL) async throws -> URL {
        try await quitOthers()
        let files = FileManager.default
        let target = place(in: folder)
        // The copy is made beside the target and takes its place at once: a failure halfway leaves the old app whole.
        let copy = folder.appending(path: ".\(UUID().uuidString)-\(target.lastPathComponent)")
        do {
            try files.copyItem(at: Bundle.main.bundleURL, to: copy)
            clearQuarantine(copy)
            if files.fileExists(atPath: target.path(percentEncoded: false)) {
                _ = try files.replaceItemAt(target, withItemAt: copy)
            } else {
                try files.moveItem(at: copy, to: target)
            }
        } catch {
            try? files.removeItem(at: copy)
            throw error
        }
        return target
    }

    private static func openInstalled(_ app: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [installedArgument]
        // This copy has the same identifier and is still open: the system would only bring it to the front.
        configuration.createsNewApplicationInstance = true
        try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    /// An open app cannot be replaced safely. A transfer it was busy with goes on in the new one.
    private static func quitOthers() async throws {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != .current }
        for app in others { app.terminate() }
        for _ in 0..<50 where others.contains(where: { !$0.isTerminated }) {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard others.allSatisfy(\.isTerminated) else { throw Failure.stillOpen }
    }

    /// The person has already agreed to open this very app, and macOS has checked it. With the mark left on, the copy
    /// would be taken for one that nobody moved, run from a read-only place again and offer to install itself forever.
    private static func clearQuarantine(_ app: URL) {
        let mark = "com.apple.quarantine"
        removexattr(app.path(percentEncoded: false), mark, XATTR_NOFOLLOW)
        for case let item as URL in FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) ?? .init()
        {
            removexattr(item.path(percentEncoded: false), mark, XATTR_NOFOLLOW)
        }
    }

    private static func place(in folder: URL) -> URL {
        folder.appending(path: Bundle.main.bundleURL.lastPathComponent, directoryHint: .isDirectory)
    }

    private static var version: String { version(at: Bundle.main.bundleURL) ?? "" }

    private static func version(at app: URL) -> String? {
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        return info?["CFBundleShortVersionString"] as? String
    }
}
