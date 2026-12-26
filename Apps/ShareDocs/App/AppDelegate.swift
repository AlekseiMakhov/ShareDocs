import AppKit
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let log = Logger(subsystem: "inco.sharedocs", category: "service")

    private let model = AppModel()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Installer.isNeeded else {
            Task { await Installer.offer() }
            return
        }
        statusItem = StatusItemController(model: model)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        model.launch()
        if CommandLine.arguments.contains(Installer.installedArgument) {
            Task {
                // The icon needs a moment to find its place in the menu bar.
                try await Task.sleep(for: .milliseconds(700))
                statusItem?.showPanel()
            }
        }
    }

    /// Opening the app again from Finder or Spotlight shows the panel: there is no window to show.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        statusItem?.showPanel()
        return false
    }

    /// The service of Finder's menu; `NSServices` in Info.plist names this method. The system starts the app for it.
    @objc func sendToShareDocs(
        _ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let items = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        Self.log.notice("service called with \(items.count) items")
        guard !items.isEmpty else {
            error.pointee = "No files selected"
            return
        }
        // Finder may hand over a reference such as file:///.file/id=…: the name is in the path.
        model.send(items.map { ($0 as NSURL).filePathURL ?? $0 })
    }
}
