import Foundation
import ShareCore
import ShareNet

/// Everything the interface shows, at one moment.
public struct Snapshot: Sendable, Equatable {
    public struct Person: Sendable, Equatable, Identifiable {
        public enum Presence: Sendable {
            case online, offline
            /// Their app has forgotten this Mac: the two have to meet again.
            case stranger
            /// One of the two apps is too old to talk to the other.
            case outdated
        }

        public let id: PeerID
        public let name: String
        public let device: String
        /// What they call themselves, when this Mac calls them otherwise.
        public let ownName: String?
        public let presence: Presence

        public init(id: PeerID, name: String, device: String, ownName: String? = nil, presence: Presence) {
            self.ownName = ownName
            self.id = id
            self.name = name
            self.device = device
            self.presence = presence
        }
    }

    public struct Transfer: Sendable, Equatable, Identifiable {
        public enum Stage: Sendable, Equatable {
            /// Someone offers files: accept or decline.
            case asking
            /// Sent, the other person has not answered yet.
            case waitingForAnswer
            /// Goes on when the other Mac is back.
            case waitingForPerson
            case moving(done: Int64)
        }

        public let id: UUID
        public let direction: Direction
        public let person: String
        public let items: [String]
        public let size: Int64
        public let stage: Stage

        public init(id: UUID, direction: Direction, person: String, items: [String], size: Int64, stage: Stage) {
            self.id = id
            self.direction = direction
            self.person = person
            self.items = items
            self.size = size
            self.stage = stage
        }
    }

    /// Something that ended otherwise than hoped. Shown until it is dismissed.
    public struct Notice: Sendable, Equatable, Identifiable {
        public enum Reason: Sendable, Equatable {
            case declined, cancelled
            /// The file was changed or deleted after it was offered.
            case changed(file: String)
            case noRoom
            case damaged
            case failed(String)
        }

        public let id: UUID
        public let direction: Direction
        public let person: String
        public let items: [String]
        public let reason: Reason

        public init(id: UUID, direction: Direction, person: String, items: [String], reason: Reason) {
            self.id = id
            self.direction = direction
            self.person = person
            self.items = items
            self.reason = reason
        }
    }

    /// Two Macs getting to know each other.
    public struct Meeting: Sendable, Equatable {
        public enum Stage: Sendable, Equatable {
            case connecting
            /// Compare the code with the other screen.
            case code(String)
            /// Confirmed here, not yet there.
            case waiting(String)
            case failed(Failure)
        }

        public enum Failure: Sendable {
            case unreachable, rejected, dishonest, outdated
        }

        /// The person, or the Mac when the person's name is not known yet.
        public let name: String
        public let device: String
        public let stage: Stage

        public init(name: String, device: String, stage: Stage) {
            self.name = name
            self.device = device
            self.stage = stage
        }
    }

    public var people: [Person] = []
    /// Macs in the network that this one does not know yet.
    public var nearby: [Nearby] = []
    public var meeting: Meeting?
    public var transfers: [Transfer] = []
    public var notices: [Notice] = []
    public var history: [HistoryItem] = []
    /// The user has not allowed the app into the local network.
    public var isBlocked = false
    /// The local network is open to the app.
    public var isNetworkReady = false
    /// To be typed on a Mac that does not see this one.
    public var address: Address?

    public init() {}
}
