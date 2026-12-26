import CryptoKit
import Foundation

/// The six digits both screens show when two Macs meet.
///
/// The code is made of both public keys and a random number from each side. A stranger in the middle has to use keys of
/// their own, so the two screens would show different codes. The first side commits to its number before it sees the
/// second one, so the stranger cannot try numbers until the codes agree by chance: there is one attempt in a million.
public enum PairingCode {
    public static let nonceSize = 32

    public static func nonce() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public static func commitment(to nonce: Data, from id: PeerID) -> Data {
        Data(SHA256.hash(data: Data("sharedocs commit 1".utf8) + id.bytes + nonce))
    }

    /// The code for the side that asked to meet (`first`) and the side that was asked (`second`).
    public static func code(first: PeerID, firstNonce: Data, second: PeerID, secondNonce: Data) -> String {
        let digest = SHA256.hash(
            data: Data("sharedocs code 1".utf8) + first.bytes + second.bytes + firstNonce + secondNonce)
        let number = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
        return String(format: "%06llu", number)
    }
}
