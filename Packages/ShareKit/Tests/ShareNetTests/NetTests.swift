import Foundation
import Network
import ShareCore
import Testing

@testable import ShareNet

/// Real TLS connections over the loopback interface, without Bonjour.
struct NetTests {
    /// A node that listens on a free port and hands over what comes in.
    private struct Host {
        let identity: Identity
        let node: Node
        let endpoint: NWEndpoint
        let incoming: AsyncStream<Channel>

        init() async throws {
            identity = try Identity()
            node = Node(identity: identity, device: "Host", usesBonjour: false)
            node.start(port: 0)
            let (stream, continuation) = AsyncStream.makeStream(of: Channel.self)
            incoming = stream
            let (ports, portContinuation) = AsyncStream.makeStream(of: UInt16.self)
            let events = node.events
            Task {
                for await event in events {
                    switch event {
                    case .listening(let port): portContinuation.yield(port)
                    case .incoming(let channel): continuation.yield(channel)
                    default: break
                    }
                }
            }
            var first = ports.makeAsyncIterator()
            let port = try #require(await first.next())
            endpoint = .hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)))
        }

        func connect(_ guest: Identity) async throws -> (guest: Channel, host: Channel) {
            async let channel = Channel.open(to: endpoint, as: guest, expecting: identity.id)
            var incoming = incoming.makeAsyncIterator()
            let host = try #require(await incoming.next())
            return (try await channel, host)
        }
    }

    @Test func theKeyMakesTheID() throws {
        let identity = try Identity()
        #expect(try Identity(key: identity.key).id == identity.id)
        #expect(try Identity().id != identity.id)
    }

    @Test func bothSidesKnowWhoTheOtherIs() async throws {
        let host = try await Host()
        let guest = try Identity()
        let (left, right) = try await host.connect(guest)
        #expect(left.peer == host.identity.id && left.isOutgoing)
        #expect(right.peer == guest.id && !right.isOutgoing)

        let frames: [Frame] = [
            .message(.ping), .data(id: 7, bytes: Data(repeating: 5, count: 1 << 20)),
            .message(.end(request: 7, hash: Data())),
        ]
        async let sent: Void = { for frame in frames { try await left.send(frame) } }()
        for frame in frames {
            #expect(try await right.next() == frame)
        }
        try await sent
        left.close()
        #expect(((try? await right.next()) ?? nil) == nil)
        host.node.stop()
    }

    @Test func aMacWithAnotherKeyIsRefused() async throws {
        let host = try await Host()
        await #expect(throws: (any Error).self) {
            try await Channel.open(to: host.endpoint, as: Identity(), expecting: Identity().id)
        }
        host.node.stop()
    }

    @Test func aClosedPortFailsAtOnce() async throws {
        let host = try await Host()
        host.node.stop()
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            try await Channel.open(to: host.endpoint, as: Identity(), expecting: nil)
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func twoPeopleMeet() async throws {
        let host = try await Host()
        let guest = try Identity()
        let (left, right) = try await host.connect(guest)
        let codes = Codes()
        async let asked = Pairing.meet(over: left, me: guest.id, other: left.peer, asks: true, name: "Анна") {
            await codes.add($0)
            return true
        }
        async let answered = Pairing.meet(
            over: right, me: host.identity.id, other: right.peer, asks: false, name: "Борис"
        ) {
            await codes.add($0)
            return true
        }
        let names = try await (asked, answered)
        #expect(names == ("Борис", "Анна"))
        let shown = await codes.all
        #expect(shown.count == 2 && shown[0] == shown[1] && shown[0].count == 6)
        host.node.stop()
    }

    @Test func aRefusalEndsTheTalkOnBothSides() async throws {
        let host = try await Host()
        let guest = try Identity()
        let (left, right) = try await host.connect(guest)
        let asked = Task {
            try await Pairing.meet(over: left, me: guest.id, other: left.peer, asks: true, name: "Анна") { _ in
                // Waits for the person; the other side's refusal has to end the wait.
                (try? await Task.sleep(for: .seconds(30))) != nil
            }
        }
        let me = host.identity.id
        let answered = Task {
            try await Pairing.meet(over: right, me: me, other: right.peer, asks: false, name: "Борис") { _ in false }
        }
        await #expect(throws: (any Error).self) { try await answered.value }
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) { try await asked.value }
        #expect(ContinuousClock.now - start < .seconds(5))
        host.node.stop()
    }

    @Test func anotherNumberThanPromisedIsNoticed() async throws {
        let host = try await Host()
        let guest = try Identity()
        let (left, right) = try await host.connect(guest)
        let me = host.identity.id
        let answered = Task {
            try await Pairing.meet(over: right, me: me, other: right.peer, asks: false, name: "Борис") { _ in true }
        }
        try await left.send(.message(.pairCommit(PairingCode.commitment(to: PairingCode.nonce(), from: guest.id))))
        _ = try await left.next()
        try await left.send(.message(.pairReveal(PairingCode.nonce())))
        await #expect(throws: Pairing.Failure.dishonest) { try await answered.value }
        host.node.stop()
    }

    private actor Codes {
        var all: [String] = []
        func add(_ code: String) { all.append(code) }
    }
}
