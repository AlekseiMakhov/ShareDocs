import AppKit
import ShareTransfer
import SwiftUI

/// The icon in the menu bar and the panel under it. An `NSStatusItem` rather than `MenuBarExtra`, which cannot take
/// files dropped on the icon or open its panel by itself.
@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    /// Takes the popover's place when the icon cannot be seen.
    private lazy var window = PanelWindow(model: model)

    init(model: AppModel) {
        self.model = model
        super.init()
        popover.contentViewController = NSViewController()
        popover.contentViewController?.view = PanelHostingView(model: model) { [popover] in popover.contentSize = $0 }
        item.button?.target = self
        item.button?.action = #selector(click)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.window?.registerForDraggedTypes([.fileURL])
        item.button?.window?.delegate = self
        model.needsAttention = { [weak self] in self?.showPanel(isAsked: false) }
        model.needsKeyboard = { [weak self] in self?.takeKeyboard() }
        model.isAnswered = { [weak self] in self?.closePanelOpenedByItself() }
        followModel()
    }

    /// - Parameter isAsked: whether the person opened the panel. A panel that opens by itself takes neither the
    ///   keyboard from what they are doing nor closes at their next click elsewhere.
    func showPanel(isAsked: Bool = true) {
        guard let button = item.button else { return }
        popover.behavior = isAsked ? .transient : .applicationDefined
        guard !popover.isShown else { return }
        guard isIconVisible else { return window.show() }
        window.close()
        if isAsked { NSApp.activate() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if isAsked { popover.contentViewController?.view.window?.makeKey() }
    }

    private func takeKeyboard() {
        NSApp.activate()
        if popover.isShown { popover.contentViewController?.view.window?.makeKey() } else { window.takeKeyboard() }
    }

    private func closePanelOpenedByItself() {
        window.close()
        if popover.isShown, popover.behavior == .applicationDefined { popover.performClose(nil) }
    }

    /// The system hides icons that do not fit beside the camera, and the whole menu bar in full screen.
    private var isIconVisible: Bool {
        #if DEBUG
            if DebugTools.hidesIcon { return false }
        #endif
        return item.button?.window?.occlusionState.contains(.visible) ?? false
    }

    @objc private func click() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            showPanel()
        }
    }

    /// What is needed rarely stays out of the panel.
    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Folder", action: #selector(openFolder), keyEquivalent: "").target = self
        model.login.refresh()
        let login = menu.addItem(withTitle: "Open at Login", action: #selector(changeLogin), keyEquivalent: "")
        login.target = self
        login.state =
            switch model.login.state {
            case .enabled: .on
            case .needsApproval: .mixed
            case .disabled: .off
            }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(model.name)", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        popover.performClose(nil)
        item.menu = menu
        item.button?.performClick(nil)
        // With a menu left in place the panel would never open again.
        item.menu = nil
    }

    @objc private func openFolder() { model.openFolder() }

    @objc private func changeLogin() {
        switch model.login.state {
        case .enabled: model.login.set(false)
        case .disabled: model.login.set(true)
        // Only the person can allow it, and only there.
        case .needsApproval: model.login.openSystemSettings()
        }
    }

    /// Redraws the icon at every change of the model.
    private func followModel() {
        let symbol = withObservationTracking {
            Self.symbol(for: model)
        } onChange: { [weak self] in
            // Called before the change: the new value is there on the next turn.
            Task { @MainActor in self?.followModel() }
        }
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: model.name)
    }

    private static func symbol(for model: AppModel) -> String {
        let state = model.state
        let isAsked = state.transfers.contains { $0.stage == .asking }
        if isAsked { return "square.and.arrow.down" }
        if model.problem != nil || !state.notices.isEmpty { return "exclamationmark.triangle" }
        if state.isMoving { return "arrow.down.circle" }
        return model.isDone ? "checkmark.circle" : "folder.badge.person.crop"
    }
}

/// Files dropped on the icon.
extension StatusItemController: NSWindowDelegate, NSDraggingDestination {
    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        item.button?.highlight(true)
        return .copy
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        item.button?.highlight(false)
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        item.button?.highlight(false)
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let items = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        model.send(items)
        return !items.isEmpty
    }
}

/// The panel's content, ready to work while another app is in front.
final class PanelHostingView: NSHostingView<AnyView> {
    init(model: AppModel, resized: @escaping (CGSize) -> Void) {
        super.init(
            rootView: AnyView(
                PanelView().environment(model).fixedSize()
                    // Buttons look alive even when the panel has opened by itself.
                    .environment(\.controlActiveState, .key)
                    .onGeometryChange(for: CGSize.self) {
                        $0.size
                    } action: {
                        resized($0)
                    }))
    }

    required init(rootView: AnyView) { super.init(rootView: rootView) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A click on a button has to press the button, not only bring the panel forward.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The panel as a small window in the upper right corner of the screen.
@MainActor
private final class PanelWindow {
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
        backing: .buffered, defer: true)

    init(model: AppModel) {
        panel.title = model.name
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        let content = PanelHostingView(model: model) { [weak self] in self?.place($0) }
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        content.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.titleHeight),
            content.leadingAnchor.constraint(equalTo: background.leadingAnchor),
        ])
        panel.contentView = background
    }

    private static let titleHeight: CGFloat = 20

    func show() {
        panel.orderFrontRegardless()
        if let content = panel.contentView?.subviews.first { place(content.fittingSize) }
    }

    func close() { panel.orderOut(nil) }

    func takeKeyboard() {
        if panel.isVisible { panel.makeKey() }
    }

    private func place(_ size: CGSize) {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let height = size.height + Self.titleHeight
        panel.setFrame(
            NSRect(x: screen.maxX - size.width - 12, y: screen.maxY - height - 12, width: size.width, height: height),
            display: true)
    }
}
