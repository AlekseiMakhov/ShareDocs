import Foundation

/// What two Macs say to each other inside the encrypted connection.
public enum Message: Codable, Sendable, Equatable {
    /// The first message of both sides.
    case hello(Hello)

    // Getting to know each other: see PairingCode.
    case pairCommit(Data)
    case pairNonce(Data)
    case pairReveal(Data)
    /// The person said the codes match; `name` is how they call themselves.
    case pairConfirm(name: String)
    case pairReject
    /// "I do not know you": the other side forgot this Mac.
    case stranger

    /// A part of the list of an offer. Repeated after every reconnection until the offer is finished.
    case offer(id: UUID, files: [OfferedFile], last: Bool)
    /// All offers the sender still stands by, after a reconnection. Any other was withdrawn meanwhile.
    case standing(offers: [UUID])
    /// `have` is how many bytes arrived before the connection broke.
    case answer(offer: UUID, isAccepted: Bool, have: Int64)
    /// Asks for the bytes of the file number `file` of an accepted offer, from `offset` on.
    case get(request: UInt32, offer: UUID, file: Int, offset: Int64)
    /// All bytes were sent; `hash` is the SHA-256 of the whole file, not only of the part asked for.
    case end(request: UInt32, hash: Data)
    /// The file was changed or deleted after it was offered.
    case gone(request: UInt32)
    /// Everything has arrived.
    case received(offer: UUID)
    /// Either side no longer wants the transfer.
    case cancel(offer: UUID)
    case ping
    /// The person now goes by another name. Sent only to those whose `hello` had a name: version 0.1.0 does not know
    /// this message and would end the connection.
    case introduce(name: String)
}

public struct Hello: Codable, Sendable, Equatable {
    public enum Purpose: String, Codable, Sendable {
        case share, pair
    }

    /// Macs with different numbers do not exchange files: the older app has to be updated.
    public static let currentProtocol = 1

    public var version: Int
    public var purpose: Purpose
    /// Tells one start of the app from another: a connection of the previous start is dead.
    public var session: UUID
    /// The Mac's name.
    public var device: String
    /// What the person calls themselves. Nil from version 0.1.0.
    public var name: String?
    /// Where the sender listens, to be found again without Bonjour.
    public var port: UInt16?

    public init(purpose: Purpose, session: UUID, device: String, name: String? = nil, port: UInt16?) {
        version = Self.currentProtocol
        self.purpose = purpose
        self.session = session
        self.device = device
        self.name = name
        self.port = port
    }

    /// The person's name, fit to be shown.
    public var personName: String? {
        guard let name = name.map(Self.clean), !name.isEmpty else { return nil }
        return name
    }

    /// The Mac's name, fit to be shown.
    public var deviceName: String {
        let name = Self.clean(device)
        return name.isEmpty ? "Mac" : name
    }

    /// A name from another Mac on one line and of a sane length.
    public static func clean(_ name: String) -> String {
        let line = name.unicodeScalars.filter { !CharacterSet.controlCharacters.union(.newlines).contains($0) }
        return String(String(String.UnicodeScalarView(line)).prefix(80)).trimmingCharacters(in: .whitespaces)
    }
}

/// One unit on the wire: a kind, a length and a body. Messages are JSON; file bytes go as they are.
public enum Frame: Sendable, Equatable {
    case message(Message)
    case data(id: UInt32, bytes: Data)

    public static let headerSize = 5
    /// Larger bodies are refused before any memory is taken for them.
    public static let maxBody = 4 << 20

    public enum FormatError: Error {
        case unknownKind, tooLarge, damaged
    }

    public func encoded() throws -> Data {
        let kind: UInt8
        var body: Data
        switch self {
        case .message(let message):
            kind = 1
            body = try JSONEncoder().encode(message)
        case .data(let id, let bytes):
            kind = 2
            body = Self.bytes(id)
            body.append(bytes)
        }
        guard body.count <= Self.maxBody else { throw FormatError.tooLarge }
        return Data([kind]) + Self.bytes(UInt32(body.count)) + body
    }

    /// The kind and the length of the body from a header.
    public static func header(_ data: Data) throws -> (kind: UInt8, length: Int) {
        guard data.count == headerSize, let kind = data.first else { throw FormatError.damaged }
        let length = Int(number(data.dropFirst()))
        guard kind == 1 || kind == 2 else { throw FormatError.unknownKind }
        guard length <= maxBody else { throw FormatError.tooLarge }
        return (kind, length)
    }

    public init(kind: UInt8, body: Data) throws {
        switch kind {
        case 1:
            self = .message(try JSONDecoder().decode(Message.self, from: body))
        case 2:
            guard body.count >= 4 else { throw FormatError.damaged }
            self = .data(id: Self.number(body.prefix(4)), bytes: Data(body.dropFirst(4)))
        default:
            throw FormatError.unknownKind
        }
    }

    private static func bytes(_ number: UInt32) -> Data {
        withUnsafeBytes(of: number.bigEndian) { Data($0) }
    }

    private static func number(_ data: Data) -> UInt32 {
        data.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}
