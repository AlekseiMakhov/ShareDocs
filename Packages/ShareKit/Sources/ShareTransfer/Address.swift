import Darwin
import Foundation
import Network
import ShareNet

/// Where a Mac listens: a host or an IP address and a port.
public struct Address: Codable, Sendable, Hashable, CustomStringConvertible {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// From what a person typed: "192.168.1.5" or "192.168.1.5:48620".
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), !text.contains("/") else { return nil }
        switch parts.count {
        case 1: self.init(host: text, port: Node.usualPort)
        case 2:
            guard !parts[0].isEmpty, let port = UInt16(parts[1]), port > 0 else { return nil }
            self.init(host: String(parts[0]), port: port)
        // More colons are an IPv6 address, which has no place for a port.
        default: self.init(host: text, port: Node.usualPort)
        }
    }

    public var description: String {
        port == Node.usualPort ? host : "\(host):\(port)"
    }

    var endpoint: NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    /// The address of this Mac in the local network, to be typed on another one.
    static func local(port: UInt16) -> Address? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, host: String)] = []
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let item = item?.pointee, let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
                item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                    == 0
            else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            found.append((String(cString: item.ifa_name), text))
        }
        // Wi-Fi and Ethernet are "en…"; the rest are tunnels and virtual machines.
        let best = found.filter { $0.name.hasPrefix("en") }.min { $0.name < $1.name } ?? found.first
        return best.map { Address(host: $0.host, port: port) }
    }
}
