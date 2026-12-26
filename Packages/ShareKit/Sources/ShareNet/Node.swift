import Foundation
import Network
import ShareCore
import os

/// A Mac with ShareDocs seen in the local network. Its ID is only what it says about itself: the handshake proves it.
public struct Nearby: Sendable, Hashable, Identifiable {
    public let id: PeerID
    public let device: String
    /// What the person calls themselves. Nil from version 0.1.0.
    public let name: String?
    public let endpoint: NWEndpoint

    public init(id: PeerID, device: String, name: String? = nil, endpoint: NWEndpoint) {
        self.id = id
        self.device = device
        self.name = name
        self.endpoint = endpoint
    }
}

public enum NodeEvent: Sendable {
    case listening(port: UInt16)
    case nearby([Nearby])
    /// The user has not allowed the app into the local network, or has allowed it again.
    case blocked(Bool)
    case incoming(Channel)
}

/// Makes this Mac visible in the local network, looks for others and receives connections.
public final class Node: Sendable {
    public static let serviceType = "_sharedocs._tcp"
    /// Tried first, so that an address typed by hand stays valid; a second copy of the app takes any free one.
    public static let usualPort: UInt16 = 48_620

    private static let log = Logger(subsystem: "inco.sharedocs", category: "network")

    private struct State {
        var listener: NWListener?
        var browser: NWBrowser?
        var isRunning = false
        var name: String
    }

    public let events: AsyncStream<NodeEvent>
    private let continuation: AsyncStream<NodeEvent>.Continuation
    private let identity: Identity
    private let device: String
    private let usesBonjour: Bool
    private let queue = DispatchQueue(label: "inco.sharedocs.node")
    private let state: OSAllocatedUnfairLock<State>
    /// Unfinished handshakes: strangers may not open connections without end.
    private let handshakes = OSAllocatedUnfairLock(initialState: 0)
    private static let maxHandshakes = 16

    public init(identity: Identity, device: String, name: String = "", usesBonjour: Bool = true) {
        self.identity = identity
        state = OSAllocatedUnfairLock(uncheckedState: State(name: name))
        self.device = device
        self.usesBonjour = usesBonjour
        (events, continuation) = AsyncStream.makeStream()
    }

    public func start(port: UInt16 = usualPort) {
        state.withLockUnchecked { $0.isRunning = true }
        listen(port: port)
        if usesBonjour { browse() }
    }

    public func stop() {
        let (listener, browser) = state.withLockUnchecked { state in
            defer { state = State(name: state.name) }
            return (state.listener, state.browser)
        }
        listener?.cancel()
        browser?.cancel()
        continuation.finish()
    }

    /// Announces another name of the person to the network.
    public func rename(_ name: String) {
        let listener = state.withLockUnchecked { state in
            state.name = name
            return state.listener
        }
        if usesBonjour { listener?.service = service(name) }
    }

    private func service(_ name: String) -> NWListener.Service {
        // A value of a Bonjour record has room for 255 bytes with its key.
        var short = Hello.clean(name)
        while short.utf8.count > 200 { short.removeLast() }
        var record = NWTXTRecord(["id": identity.id.hex, "v": "\(Hello.currentProtocol)"])
        if !short.isEmpty { record["n"] = short }
        return NWListener.Service(name: device, type: Self.serviceType, txtRecord: record)
    }

    // MARK: - Listening

    private func listen(port: UInt16, attempt: Int = 1) {
        let listener: NWListener
        do {
            listener = try NWListener(
                using: Channel.parameters(identity, expecting: nil), on: NWEndpoint.Port(rawValue: port) ?? .any)
        } catch {
            Self.log.error("creating the listener failed: \(error, privacy: .public)")
            return again { $0.listen(port: 0) }
        }
        if usesBonjour {
            listener.service = service(state.withLockUnchecked { $0.name })
        }
        listener.newConnectionHandler = { [weak self] in self?.receive($0) }
        listener.stateUpdateHandler = { [weak self, weak listener] newState in
            guard let self else { return }
            switch newState {
            case .ready:
                continuation.yield(.listening(port: listener?.port?.rawValue ?? 0))
            case .failed(let error):
                Self.log.error("the listener failed: \(error, privacy: .public)")
                listener?.cancel()
                if case .posix(.EADDRINUSE) = error {
                    // The previous start of the app may still be letting the port go. If not, it is another copy.
                    if attempt < 5 {
                        again(after: 0.5) { $0.listen(port: port, attempt: attempt + 1) }
                    } else {
                        listen(port: 0)
                    }
                } else {
                    again { $0.listen(port: port) }
                }
            default: break
            }
        }
        guard keep({ $0.listener = listener }) else { return }
        listener.start(queue: queue)
    }

    private func receive(_ connection: NWConnection) {
        let isAllowed = handshakes.withLock { count in
            guard count < Self.maxHandshakes else { return false }
            count += 1
            return true
        }
        guard isAllowed else { return connection.cancel() }
        Task {
            defer { handshakes.withLock { $0 -= 1 } }
            do {
                let channel = try await Channel.accept(connection)
                if case .terminated = continuation.yield(.incoming(channel)) { channel.close() }
            } catch {
                Self.log.info("a connection was not completed: \(error, privacy: .public)")
            }
        }
    }

    // MARK: - Looking around

    private func browse() {
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            continuation.yield(.nearby(results.compactMap(nearby).sorted { $0.device < $1.device }))
        }
        browser.stateUpdateHandler = { [weak self, weak browser] newState in
            guard let self else { return }
            switch newState {
            case .ready: continuation.yield(.blocked(false))
            case .waiting(let error), .failed(let error):
                Self.log.error("looking for Macs stopped: \(error, privacy: .public)")
                if case .dns(let code) = error, code == kDNSServiceErr_PolicyDenied {
                    continuation.yield(.blocked(true))
                }
                if case .failed = newState {
                    browser?.cancel()
                    again { $0.browse() }
                }
            default: break
            }
        }
        guard keep({ $0.browser = browser }) else { return }
        browser.start(queue: queue)
    }

    private func nearby(_ result: NWBrowser.Result) -> Nearby? {
        guard case .bonjour(let record) = result.metadata, let id = record["id"].flatMap(PeerID.init(hex:)),
            id != identity.id, case .service(let name, _, _, _) = result.endpoint
        else { return nil }
        let person = record["n"].map(Hello.clean).flatMap { $0.isEmpty ? nil : $0 }
        return Nearby(id: id, device: Hello.clean(name), name: person, endpoint: result.endpoint)
    }

    /// Stores what was just made, unless the node was stopped meanwhile.
    private func keep(_ change: @Sendable (inout State) -> Void) -> Bool {
        state.withLockUnchecked { state in
            guard state.isRunning else { return false }
            change(&state)
            return true
        }
    }

    /// Networks come and go with sleep and Wi-Fi: what failed starts again a little later.
    private func again(after seconds: Double = 2, _ action: @escaping @Sendable (Node) -> Void) {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, state.withLockUnchecked({ $0.isRunning }) else { return }
            action(self)
        }
    }
}
