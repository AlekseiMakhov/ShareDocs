import CryptoKit
import Foundation
import Security
import ShareCore

/// The key of this Mac and the certificate made of it. TLS wants a certificate; what counts is only the key in it.
public struct Identity: @unchecked Sendable {
    public let id: PeerID
    /// The private key as it is stored.
    public let key: Data
    /// Immutable after `init`, hence the unchecked conformance.
    let secIdentity: SecIdentity

    public enum Failure: Error {
        case badKey
    }

    /// A new random key.
    public init() throws {
        try self.init(key: P256.Signing.PrivateKey().rawRepresentation)
    }

    public init(key: Data) throws {
        let privateKey = try P256.Signing.PrivateKey(rawRepresentation: key)
        let certificate = try Self.certificate(for: privateKey)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        guard let certificate = SecCertificateCreateWithData(nil, certificate as CFData),
            let secKey = SecKeyCreateWithData(
                privateKey.x963Representation as CFData, attributes as CFDictionary, nil),
            let identity = SecIdentityCreate(nil, certificate, secKey)
        else { throw Failure.badKey }
        self.key = key
        id = PeerID(publicKey: privateKey.publicKey.x963Representation)
        secIdentity = identity
    }

    /// The ID of the Mac a certificate belongs to.
    static func peerID(of certificate: SecCertificate) -> PeerID? {
        guard let key = SecCertificateCopyKey(certificate),
            let data = SecKeyCopyExternalRepresentation(key, nil) as Data?
        else { return nil }
        return PeerID(publicKey: data)
    }

    // MARK: - The certificate, X.509 written by hand: five fields around the key

    private static func certificate(for key: P256.Signing.PrivateKey) throws -> Data {
        let algorithm = der(0x30, [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])  // ecdsa-with-SHA256
        let name = der(0x30, der(0x31, der(0x30, [0x06, 3, 0x55, 4, 3] + der(0x0C, Array("ShareDocs".utf8)))))
        let validity = der(0x30, der(0x17, Array("250101000000Z".utf8)) + der(0x17, Array("491231235959Z".utf8)))
        let body = der(
            0x30,
            der(0xA0, [2, 1, 2]) + der(2, [1]) + algorithm + name + validity + name
                + Array(key.publicKey.derRepresentation))
        let signature = try key.signature(for: Data(body)).derRepresentation
        return Data(der(0x30, body + algorithm + der(3, [0] + Array(signature))))
    }

    private static func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        guard content.count >= 128 else { return [tag, UInt8(content.count)] + content }
        var length: [UInt8] = []
        var rest = content.count
        while rest > 0 {
            length.insert(UInt8(rest & 255), at: 0)
            rest >>= 8
        }
        return [tag, 0x80 | UInt8(length.count)] + length + content
    }
}
