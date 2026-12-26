import Foundation

/// Files chosen in Finder, on their way from the extension to the app.
public struct SendRequest: Codable, Sendable, Equatable {
    public let id: UUID
    public let paths: [String]
    /// Whom the files are for. Nil when the person is chosen in the app.
    public let person: PeerID?
    public let date: Date

    public init(id: UUID = UUID(), paths: [String], person: PeerID? = nil, date: Date = .now) {
        self.id = id
        self.paths = paths
        self.person = person
        self.date = date
    }

    public var urls: [URL] {
        paths.map { URL(filePath: $0) }
    }
}

/// A person as Finder's menu shows them.
public struct MenuPerson: Codable, Sendable, Equatable {
    public let id: PeerID
    public let name: String

    public init(id: PeerID, name: String) {
        self.id = id
        self.name = name
    }
}

/// The folder in the App Group where the sandboxed Finder extension leaves requests and the app picks them up. A URL
/// scheme would be simpler, but any web page can open one and so send a file the user never chose.
public struct RequestBox: Sendable {
    /// An older request is forgotten: a file must not leave long after the click because the app did not start then.
    static let maxAge: TimeInterval = 5 * 60

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The box of an App Group, or nil when the process does not belong to the group.
    public init?(group: String) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return nil
        }
        self.init(directory: container.appending(path: "Requests", directoryHint: .isDirectory))
    }

    public func post(_ request: SendRequest) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(request)
            .write(to: directory.appending(path: "\(request.id.uuidString).json"), options: .atomic)
    }

    /// Leaves the list of people for the extension.
    public func publish(_ people: [MenuPerson]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(people).write(to: peopleFile, options: .atomic)
    }

    public var people: [MenuPerson] {
        (try? Data(contentsOf: peopleFile)).flatMap { try? JSONDecoder().decode([MenuPerson].self, from: $0) } ?? []
    }

    private var peopleFile: URL { directory.appending(path: "people.list") }

    /// Takes the waiting requests out of the box, oldest first. Unreadable and old ones are thrown away.
    public func take(now: Date = .now) throws -> [SendRequest] {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var requests: [SendRequest] = []
        for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
            let request = (try? Data(contentsOf: file)).flatMap {
                try? JSONDecoder().decode(SendRequest.self, from: $0)
            }
            // Removed before it is carried out: a request that crashes the app must not crash it again at launch.
            try files.removeItem(at: file)
            if let request, now.timeIntervalSince(request.date) < Self.maxAge {
                requests.append(request)
            }
        }
        return requests.sorted { $0.date < $1.date }
    }
}
