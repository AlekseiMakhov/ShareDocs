import Foundation
import Network
import Security
import ShareCore

/// An encrypted connection to one Mac: TLS 1.3 where both sides show their key.
public final class Channel: Link {
    public enum Failure: Error {
        case timedOut, closed, noCertificate
    }

    /// Who is on the other side, proven by the TLS handshake.
    public let peer: PeerID
    /// Whether this Mac opened the connection.
    public let isOutgoing: Bool
    private let connection: NWConnection

    private init(connection: NWConnection, peer: PeerID, isOutgoing: Bool) {
        self.connection = connection
        self.peer = peer
        self.isOutgoing = isOutgoing
    }

    /// Connects to a Mac. With `expecting`, a Mac with any other key is refused during the handshake.
    public static func open(
        to endpoint: NWEndpoint, as identity: Identity, expecting: PeerID?, timeout: Duration = .seconds(10)
    ) async throws -> Channel {
        let connection = NWConnection(to: endpoint, using: parameters(identity, expecting: expecting))
        return try await ready(connection, isOutgoing: true, timeout: timeout)
    }

    /// Finishes the handshake of a connection the listener received. Anyone with a key gets this far; what they may do
    /// is decided by `peer`.
    static func accept(_ connection: NWConnection, timeout: Duration = .seconds(10)) async throws -> Channel {
        try await ready(connection, isOutgoing: false, timeout: timeout)
    }

    /// Where the other Mac is, for connecting to it later.
    public var remoteHost: String? {
        guard case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint ?? connection.endpoint else {
            return nil
        }
        return "\(host)"
    }

    public func send(_ frame: Frame) async throws {
        let data = try frame.encoded()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                })
        }
    }

    public func next() async throws -> Frame? {
        guard let head = try await receive(Frame.headerSize) else { return nil }
        let (kind, length) = try Frame.header(head)
        guard length > 0 else { return try Frame(kind: kind, body: Data()) }
        guard let body = try await receive(length) else { throw Failure.closed }
        return try Frame(kind: kind, body: body)
    }

    public func close() {
        connection.cancel()
    }

    private func receive(_ count: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                if let data, data.count == count {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else if isComplete, data?.isEmpty ?? true {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(throwing: Failure.closed)
                }
            }
        }
    }

    private static func ready(_ connection: NWConnection, isOutgoing: Bool, timeout: Duration) async throws -> Channel {
        let (states, continuation) = AsyncStream.makeStream(of: NWConnection.State.self)
        connection.stateUpdateHandler = { continuation.yield($0) }
        connection.start(queue: DispatchQueue(label: "inco.sharedocs.channel"))
        let timer = Task {
            try await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer {
            timer.cancel()
            connection.stateUpdateHandler = nil
        }
        // A cancelled task ends the loop: the stream finishes for it.
        for await state in states {
            switch state {
            case .ready:
                guard let peer = peerID(of: connection) else {
                    connection.cancel()
                    throw Failure.noCertificate
                }
                return Channel(connection: connection, peer: peer, isOutgoing: isOutgoing)
            // Waiting means "refused" or "no route" here. The caller tries again later by itself.
            case .failed(let error), .waiting(let error):
                connection.cancel()
                throw error
            case .cancelled: throw Failure.closed
            default: continue
            }
        }
        connection.cancel()
        try Task.checkCancellation()
        throw Failure.timedOut
    }

    private static func peerID(of connection: NWConnection) -> PeerID? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        var certificates: [SecCertificate] = []
        sec_protocol_metadata_access_peer_certificate_chain(tls.securityProtocolMetadata) {
            certificates.append(sec_certificate_copy_ref($0).takeRetainedValue())
        }
        return certificates.first.flatMap(Identity.peerID(of:))
    }

    static func parameters(_ identity: Identity, expecting: PeerID?) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        if let identity = sec_identity_create(identity.secIdentity) {
            sec_protocol_options_set_local_identity(options, identity)
        }
        sec_protocol_options_set_peer_authentication_required(options, true)
        // A resumed session skips the certificates, and `peer` comes from them.
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        // Keys are compared instead of asking a certificate authority: the Macs vouch for each other by the code.
        sec_protocol_options_set_verify_block(
            options,
            { _, trust, complete in
                let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue())
                let peer = (chain as? [SecCertificate])?.first.flatMap(Identity.peerID(of:))
                complete(peer != nil && (expecting == nil || peer == expecting))
            }, DispatchQueue(label: "inco.sharedocs.verify"))

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }
}
