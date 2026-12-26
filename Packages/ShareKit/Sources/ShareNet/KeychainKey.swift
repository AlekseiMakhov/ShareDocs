import Foundation
import Security

/// The private key of this Mac in the login keychain.
public struct KeychainKey: Sendable {
    public struct Failure: Error, CustomStringConvertible {
        let status: OSStatus
        public var description: String { (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)" }
    }

    private let service: String

    public init(service: String) {
        self.service = service
    }

    /// The stored key, or a new one at the first start. Any trouble other than "there is none" is an error: with a new
    /// key this Mac would become a stranger to everyone it shares with.
    public func identity() throws -> Identity {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let key = result as? Data {
            return try Identity(key: key)
        }
        guard status == errSecItemNotFound else { throw Failure(status: status) }

        let identity = try Identity()
        var new = item
        new[kSecValueData] = identity.key
        new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        new[kSecAttrLabel] = "ShareDocs: key of this Mac"
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
        return identity
    }

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "identity"]
    }
}
