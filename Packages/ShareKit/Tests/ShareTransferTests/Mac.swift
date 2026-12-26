import CryptoKit
import Foundation
import Network
import ShareCore
import ShareNet
import Testing

@testable import ShareTransfer

/// A Mac with the app: its own key, folders and hub. The hub can be stopped and started again, as the app is.
final class Mac: @unchecked Sendable {
    // Used by one test, step after step.
    let name: String
    let device: String
    let identity: Identity
    let root: URL
    private(set) var hub: Hub
    private var port: UInt16 = 0

    var folder: URL { root.appending(path: "ShareDocs") }
    var id: PeerID { identity.id }

    init(_ name: String, device: String? = nil) async throws {
        self.name = name
        self.device = device ?? "\(name)'s Mac"
        identity = try Identity()
        root = FileManager.default.temporaryDirectory.appending(path: "ShareTransfer-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        hub = try Self.hub(name, self.device, identity, root, port: 0)
        try await start()
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private static func hub(
        _ name: String, _ device: String, _ identity: Identity, _ root: URL, port: UInt16
    ) throws -> Hub {
        var configuration = Hub.Configuration(
            name: name, device: device, folder: root.appending(path: "ShareDocs"),
            support: root.appending(path: "Support"))
        configuration.usesBonjour = false
        configuration.port = port
        return try Hub(identity: identity, configuration: configuration)
    }

    private func start() async throws {
        try await hub.run()
        try await wait("listening") { _ in await self.hub.port != 0 }
        port = await hub.port
    }

    func stop() async {
        await hub.stop()
    }

    /// The app starts again with the same key, folders and port.
    func restart() async throws {
        hub = try Self.hub(name, device, identity, root, port: port)
        try await start()
    }

    var address: Address { Address(host: "127.0.0.1", port: port) }

    @discardableResult
    func wait(
        _ what: String, seconds: Double = 10, sourceLocation: SourceLocation = #_sourceLocation,
        until condition: (Snapshot) async -> Bool
    ) async throws -> Snapshot {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            let snapshot = await hub.snapshot
            if await condition(snapshot) { return snapshot }
            try await Task.sleep(for: .milliseconds(5))
        }
        let snapshot = await hub.snapshot
        Issue.record("\(name): no \(what) in time: \(snapshot)", sourceLocation: sourceLocation)
        throw CancellationError()
    }

    /// Both people meet and confirm the code.
    func meet(_ other: Mac) async throws {
        await hub.meet(at: other.address)
        for mac in [self, other] {
            try await mac.wait("code") { if case .code = $0.meeting?.stage { true } else { false } }
        }
        await hub.confirmCode(true)
        await other.hub.confirmCode(true)
        for mac in [self, other] {
            try await mac.wait("person") { $0.people.first?.presence == .online }
        }
    }

    func file(_ path: String, _ data: Data) throws -> URL {
        let url = root.appending(path: "Files/\(path)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// Waits for an offer and answers it.
    func answer(_ accept: Bool) async throws {
        let snapshot = try await wait("offer") { $0.transfers.contains { $0.stage == .asking } }
        let offer = try #require(snapshot.transfers.first { $0.stage == .asking })
        await hub.answer(offer.id, accept: accept)
    }

    /// Paths of everything in the folder for received files, hidden files too.
    var received: [String] {
        let files = FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String]
        return (files ?? []).sorted()
    }
}

/// Bytes that do not repeat, quickly.
func noise(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
    return data
}
