import AppKit
import FinderSync
import ShareCore
import os

/// Puts "Send to ShareDocs" into Finder's menu for files and folders.
final class FinderSync: FIFinderSync {
    private static let log = Logger(subsystem: "inco.sharedocs", category: "finder-extension")

    /// The people of the menu shown last. Finder hands a chosen item back with its tag only.
    private var people: [MenuPerson] = []

    override init() {
        super.init()
        // Finder asks for a menu only inside these folders, so all of them.
        FIFinderSyncController.default().directoryURLs = [URL(filePath: "/")]
        Self.log.info("started")
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        people = RequestBox(group: Self.info("SDGroup"))?.people ?? []
        let menu = NSMenu()
        let item = menu.addItem(
            withTitle: "Send to \(Self.info("SDAppName"))", action: #selector(send(_:)), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "folder.badge.person.crop", accessibilityDescription: nil)
        // One person needs no choice; without people the app offers to add one.
        guard people.count > 1 else { return menu }
        item.action = nil
        let submenu = NSMenu()
        for (index, person) in people.enumerated() {
            submenu.addItem(withTitle: person.name, action: #selector(send(_:)), keyEquivalent: "").tag = index
        }
        item.submenu = submenu
        return menu
    }

    @objc private func send(_ sender: AnyObject?) {
        guard let items = FIFinderSyncController.default().selectedItemURLs(), !items.isEmpty else { return }
        let index = (sender as? NSMenuItem)?.tag ?? 0
        let person = people.indices.contains(index) ? people[index].id : nil
        let group = Self.info("SDGroup")
        do {
            guard let box = RequestBox(group: group) else { throw CocoaError(.fileNoSuchFile) }
            try box.post(SendRequest(paths: items.map { $0.path(percentEncoded: false) }, person: person))
        } catch {
            Self.log.error("leaving a request failed: \(error, privacy: .public)")
            return
        }
        RequestSignal.post(group: group)
        openAppIfNeeded()
    }

    /// The app reads the box when it starts, so a request made while it was closed is not lost.
    private func openAppIfNeeded() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: Self.info("SDAppIdentifier")).isEmpty
        else { return }
        // ShareDocs.app/Contents/PlugIns/FinderExtension.appex
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            if let error {
                Self.log.error("opening the app failed: \(error, privacy: .public)")
            }
        }
    }

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
}
