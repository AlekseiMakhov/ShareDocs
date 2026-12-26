import Foundation
import ShareCore
import os

/// Someone whose Mac knows this one.
struct Person: Codable, Sendable {
    let id: PeerID
    /// What they call themselves.
    var name: String
    /// What they are called on this Mac, if this Mac's person chose so.
    var alias: String?
    var device: String
    /// Where the Mac was last time, for networks without Bonjour.
    var address: Address?
    let added: Date
}

/// A sent offer until it has arrived.
struct Outgoing: Codable, Sendable {
    var offer: Offer
    let person: PeerID
    let sources: [Source]
    var isAccepted = false
    let created: Date
}

/// A received offer until it was declined or has arrived.
struct Incoming: Codable, Sendable {
    let offer: Offer
    let person: PeerID
    var isAccepted = false
    let created: Date
}

/// One line of the list of recent transfers.
public struct HistoryItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let direction: Direction
    public internal(set) var person: String
    public let items: [String]
    /// Received files on this Mac. Empty for sent ones.
    public internal(set) var places: [URL]
    public let date: Date
}

public enum Direction: String, Codable, Sendable {
    case incoming, outgoing
}

/// How an offer ended, for the sender who asks again after a lost connection.
enum Ending: String, Codable, Sendable {
    case declined, received
}

/// What the app remembers between starts: small JSON files, each written whole.
struct Library: Sendable {
    private static let log = Logger(subsystem: "inco.sharedocs", category: "library")

    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        for name in ["outgoing", "incoming"] {
            try FileManager.default.createDirectory(
                at: directory.appending(path: name), withIntermediateDirectories: true)
        }
    }

    func load<Value: Decodable>(_ type: Value.Type, from name: String) -> Value? {
        let file = file(name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            // Kept aside instead of being overwritten by the next change.
            Self.log.error("reading \(name, privacy: .public) failed: \(error, privacy: .public)")
            let aside = file.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
            return nil
        }
    }

    func loadAll<Value: Decodable>(_ type: Value.Type, in folder: String) -> [Value] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.appending(path: folder).path)) ?? []
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { load(type, from: "\(folder)/\($0.dropLast(5))") }
    }

    func save(_ value: some Encodable, to name: String) {
        do {
            try JSONEncoder().encode(value).write(to: file(name), options: .atomic)
        } catch {
            Self.log.error("writing \(name, privacy: .public) failed: \(error, privacy: .public)")
        }
    }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: file(name))
    }

    private func file(_ name: String) -> URL { directory.appending(path: name + ".json") }
}
