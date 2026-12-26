import AppKit

@main
enum Main {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // The application holds its delegate weakly.
        withExtendedLifetime(delegate) { app.run() }
    }
}
