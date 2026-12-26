import Dispatch
import notify

/// Tells the running app that a request waits in the box. A Darwin notification carries only its name, and a
/// sandboxed extension may post it.
public enum RequestSignal {
    public static func post(group: String) {
        notify_post(name(group))
    }

    /// Calls `handler` on the main queue at every signal, for as long as the process lives.
    public static func observe(group: String, handler: @escaping @MainActor @Sendable () -> Void) {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        notify_register_dispatch(name(group), &token, .main) { _ in
            MainActor.assumeIsolated(handler)
        }
    }

    private static func name(_ group: String) -> String {
        "\(group).request"
    }
}
