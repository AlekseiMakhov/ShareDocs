import CryptoKit
import Foundation

/// Who a Mac is: the SHA-256 of its public key. A Mac proves it by opening a TLS connection with that key.
public struct PeerID: Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    public let hex: String

    /// From the uncompressed (X9.63) public key.
    public init(publicKey: Data) {
        hex = SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
    }

    /// From text that came from outside, or nil when it is not a SHA-256.
    public init?(hex: String) {
        guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        self.hex = hex
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let id = PeerID(hex: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a peer ID")
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    public static func < (left: PeerID, right: PeerID) -> Bool { left.hex < right.hex }

    /// The first characters, for logs.
    public var description: String { String(hex.prefix(8)) }

    var bytes: Data { Data(hex.utf8) }
}
