import Foundation
import Network
import ShareCore
import ShareNet
import os

/// The app without its interface: who this Mac knows, who is there, what is being sent.
public actor Hub {
    public struct Configuration: Sendable {
        /// How this person is called on other Macs.
        public var name: String
        public var device: String
        /// Where received files go.
        public var folder: URL
        /// Where the app remembers people and transfers.
        public var support: URL
        public var usesBonjour = true
        public var port = Node.usualPort

        public init(name: String, device: String, folder: URL, support: URL) {
            self.name = name
            self.device = device
            self.folder = folder
            self.support = support
        }
    }

    static let log = Logger(subsystem: "inco.sharedocs", category: "hub")
    private static let maxOffersPerPerson = 50
    private static let maxHistory = 20

    let identity: Identity
    private(set) var configuration: Configuration
    private let node: Node
    private let library: Library
    private let inbox: Inbox
    /// Tells this start of the app from the next one.
    private let start = UUID()

    var people: [PeerID: Person] = [:]
    /// What the people are called on this Mac: no two alike.
    private var names: [PeerID: String] = [:]
    private var outgoing: [UUID: Outgoing] = [:]
    private var incoming: [UUID: Incoming] = [:]
    private var endings: [UUID: Ending] = [:]
    private var endingOrder: [UUID] = []
    private var history: [HistoryItem] = []
    private var notices: [Snapshot.Notice] = []
    /// Bytes that arrived, by offer.
    private var done: [UUID: Int64] = [:]
    private var downloads: [UUID: Task<Void, Never>] = [:]

    private var sessions: [PeerID: Session] = [:]
    private var presence: [PeerID: Snapshot.Person.Presence] = [:]
    private(set) var nearby: [Nearby] = []
    private var dialing: Set<PeerID> = []
    private var isBlocked = false
    private var isNetworkReady = false
    private(set) var port: UInt16 = 0

    var meeting: Snapshot.Meeting?
    var meetingTask: Task<Void, Never>?
    var codeAnswer: CheckedContinuation<Bool, Never>?
    /// Those who were just refused do not get to ask again at once.
    var refused: [PeerID: ContinuousClock.Instant] = [:]

    public nonisolated let snapshots: AsyncStream<Snapshot>
    private nonisolated let publish: AsyncStream<Snapshot>.Continuation
    private var isPublishing = false
    private var tasks: [Task<Void, Never>] = []

    public init(identity: Identity, configuration: Configuration) throws {
        self.identity = identity
        self.configuration = configuration
        node = Node(
            identity: identity, device: configuration.device, name: configuration.name,
            usesBonjour: configuration.usesBonjour)
        library = try Library(directory: configuration.support)
        inbox = Inbox(folder: configuration.folder)
        (snapshots, publish) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public func run() throws {
        for person in library.load([Person].self, from: "people") ?? [] { people[person.id] = person }
        updateNames()
        for item in library.loadAll(Outgoing.self, in: "outgoing") where people[item.person] != nil {
            outgoing[item.offer.id] = item
        }
        // The list came from another Mac, so it is checked again even after it was stored.
        for item in library.loadAll(Incoming.self, in: "incoming")
        where people[item.person] != nil && item.offer.isSound {
            incoming[item.offer.id] = item
        }
        history = library.load([HistoryItem].self, from: "history") ?? []
        for (id, ending) in library.load([UUID: Ending].self, from: "endings") ?? [:] { remember(ending, of: id) }
        try inbox.clean(keeping: Set(incoming.values.filter(\.isAccepted).map(\.offer.id)))

        tasks.append(
            Task { [node] in
                for await event in node.events { self.handle(event) }
            })
        tasks.append(
            Task {
                while (try? await Task.sleep(for: .seconds(15))) != nil { self.dialEveryone() }
            })
        node.start(port: configuration.port)
        dialEveryone()
        changed()
    }

    public func stop() {
        node.stop()
        meetingTask?.cancel()
        for task in tasks + downloads.values { task.cancel() }
        for session in sessions.values { session.close() }
        publish.finish()
    }

    // MARK: - What the person does

    /// Offers files to someone. They wait on this Mac until the other person accepts.
    public func send(_ urls: [URL], to id: PeerID) async throws {
        let (offer, sources) = try await Self.pack(urls)
        guard people[id] != nil else { return }
        let item = Outgoing(offer: offer, person: id, sources: sources, created: .now)
        outgoing[offer.id] = item
        library.save(item, to: "outgoing/\(offer.id)")
        sessions[id]?.post(offer)
        changed()
    }

    /// Lists the files, which for a large folder takes a while: not on this actor.
    @concurrent
    private static func pack(_ urls: [URL]) async throws -> (offer: Offer, sources: [Source]) {
        try Packer.pack(urls)
    }

    public func answer(_ id: UUID, accept: Bool) {
        guard var item = incoming[id], !item.isAccepted else { return }
        guard accept else {
            finishIncoming(id, .declined)
            sessions[item.person]?.post(.answer(offer: id, isAccepted: false, have: 0))
            return changed()
        }
        item.isAccepted = true
        incoming[id] = item
        library.save(item, to: "incoming/\(id)")
        download(id)
        changed()
    }

    /// Takes back an offer or stops receiving it.
    public func cancel(_ id: UUID) {
        if let item = outgoing[id] {
            finishOutgoing(id)
            tell(item.person, .cancel(offer: id))
        } else if let item = incoming[id] {
            finishIncoming(id, .declined)
            tell(item.person, .cancel(offer: id))
        }
        changed()
    }

    public func dismiss(notice id: UUID) {
        notices.removeAll { $0.id == id }
        changed()
    }

    public func forget(_ id: PeerID) {
        guard people.removeValue(forKey: id) != nil else { return }
        savePeople()
        updateNames()
        for item in outgoing.values where item.person == id { finishOutgoing(item.offer.id) }
        for item in incoming.values where item.person == id { finishIncoming(item.offer.id, .declined) }
        presence[id] = nil
        sessions.removeValue(forKey: id)?.finish(with: .stranger)
        changed()
    }

    /// Changes how this person is called on other Macs. Those who are not online learn it at the next connection.
    public func introduce(as name: String) {
        let name = Hello.clean(name)
        guard !name.isEmpty, name != configuration.name else { return }
        configuration.name = name
        node.rename(name)
        for session in sessions.values where session.knowsNames { session.post(.introduce(name: name)) }
        updateNames()
        changed()
    }

    /// Calls someone otherwise on this Mac only. An empty name brings their own back.
    public func rename(_ id: PeerID, to alias: String) {
        let alias = Hello.clean(alias)
        guard let person = people[id] else { return }
        people[id]?.alias = alias.isEmpty || alias == ownName(of: person) ? nil : alias
        savePeople()
        updateNames()
        changed()
    }

    /// The Mac woke up or changed its network: old connections may be dead without knowing it.
    public func reconnect() {
        for session in sessions.values { session.post(.ping) }
        dialEveryone()
    }

    // MARK: - Connections

    private func handle(_ event: NodeEvent) {
        switch event {
        case .listening(let port): self.port = port
        case .blocked(let isBlocked):
            self.isBlocked = isBlocked
            isNetworkReady = !isBlocked
        case .nearby(let found):
            nearby = found
            for mac in found where people[mac.id] != nil && sessions[mac.id] == nil {
                // Both Macs see each other at the same moment. One of them waits a little, or there would be two
                // connections and one of them for nothing.
                dial(mac.id, after: identity.id < mac.id ? .zero : .seconds(2))
            }
        case .incoming(let channel):
            Task { await self.receive(channel) }
        }
        changed()
    }

    private func dialEveryone() {
        for id in people.keys { dial(id) }
    }

    private func dial(_ id: PeerID, after delay: Duration = .zero) {
        guard sessions[id] == nil, presence[id] != .stranger, !dialing.contains(id) else { return }
        dialing.insert(id)
        Task {
            defer { dialing.remove(id) }
            if delay > .zero { try? await Task.sleep(for: delay) }
            // By its service first: the address may have changed since the last time.
            let endpoints =
                nearby.filter { $0.id == id }.map(\.endpoint) + [people[id]?.address?.endpoint].compactMap(\.self)
            for endpoint in endpoints where sessions[id] == nil && people[id] != nil {
                do {
                    let channel = try await Channel.open(to: endpoint, as: identity, expecting: id)
                    try await channel.send(.message(.hello(hello(.share))))
                    guard let hello = try await Self.hello(from: channel) else { continue }
                    adopt(channel, hello)
                    return
                } catch {
                    Self.log.info("no connection to \(id, privacy: .public): \(error, privacy: .public)")
                }
            }
        }
    }

    private func receive(_ channel: Channel) async {
        guard let hello = try? await Self.hello(from: channel),
            (try? await channel.send(.message(.hello(self.hello(hello.purpose))))) != nil
        else { return channel.close() }
        switch hello.purpose {
        case .pair: await meet(channel, hello)
        case .share where people[channel.peer] != nil: adopt(channel, hello)
        case .share:
            try? await channel.send(.message(.stranger))
            channel.close()
        }
    }

    func hello(_ purpose: Hello.Purpose) -> Hello {
        Hello(
            purpose: purpose, session: start, device: configuration.device, name: configuration.name,
            port: port == 0 ? nil : port)
    }

    /// The first message of the other side. Who connects and says nothing is not waited for.
    static func hello(from channel: Channel) async throws -> Hello? {
        let timer = Task {
            try await Task.sleep(for: .seconds(10))
            channel.close()
        }
        defer { timer.cancel() }
        guard case .message(.hello(let hello)) = try await channel.next() else { return nil }
        return hello
    }

    /// Makes a connection the one used for its Mac.
    func adopt(_ channel: Channel, _ hello: Hello) {
        let id = channel.peer
        guard hello.version == Hello.currentProtocol else {
            presence[id] = .outdated
            channel.close()
            return changed()
        }
        guard var person = people[id] else { return channel.close() }
        if let old = sessions[id] {
            guard replaces(channel, hello, old) else { return channel.close() }
            old.close()
        }
        person.device = hello.deviceName
        if let name = hello.personName { person.name = name }
        if let host = channel.remoteHost, let port = hello.port { person.address = Address(host: host, port: port) }
        people[id] = person
        savePeople()
        updateNames()

        let session = Session(
            link: channel, peer: id, isOutgoing: channel.isOutgoing, remoteStart: hello.session,
            knowsNames: hello.name != nil, owner: self)
        sessions[id] = session
        presence[id] = .online
        Task { await session.run() }

        // Whatever was going on goes on: the sender repeats its offers, the receiver answers from memory.
        let offers = outgoing.values.filter { $0.person == id }.sorted { $0.created < $1.created }
        session.post(.standing(offers: offers.map(\.offer.id)))
        for item in offers { session.post(item.offer) }
        changed()
    }

    /// Whether a second connection to the same Mac takes the place of the first. Both Macs must decide alike.
    private func replaces(_ channel: Channel, _ hello: Hello, _ old: Session) -> Bool {
        // The other app was started again, or the same side connected again: the first connection is dead.
        guard hello.session == old.remoteStart, channel.isOutgoing != old.isOutgoing else { return true }
        // Both connected at once: the connection of the Mac with the lower ID stays.
        return channel.isOutgoing == (identity.id < channel.peer)
    }

    private func tell(_ id: PeerID, _ message: Message) {
        guard let session = sessions[id] else { return }
        session.post(message)
        if case .cancel(let offer) = message { Task { await session.stop(offer) } }
    }

    // MARK: - Receiving

    private func download(_ id: UUID) {
        guard let item = incoming[id], item.isAccepted, let session = sessions[item.person] else { return }
        downloads[id]?.cancel()
        let previous = downloads[id]
        downloads[id] = Task { [inbox] in
            // The same files are not written by two tasks at once.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                let (missing, have) = try await Self.prepare(item.offer, in: inbox)
                guard inbox.hasRoom(for: item.offer.size - have) else {
                    return fail(id, .noRoom)
                }
                done[id] = have
                session.post(.answer(offer: id, isAccepted: true, have: have))
                changed()
                try await session.fetch(missing, of: id, into: inbox)
                guard !Task.isCancelled, incoming[id] != nil, let person = names[item.person] else { return }
                let places = try inbox.finish(item.offer, from: person)
                finishIncoming(id, .received)
                session.post(.received(offer: id))
                log(id, .incoming, person, item.offer.items, places)
            } catch Session.Failure.ended {
                // The connection broke. Goes on when the sender repeats the offer.
            } catch Session.Failure.gone {
                // The sender knows which file it was and offers again if they like.
                fail(id, .changed(file: ""))
            } catch Session.Failure.damaged {
                fail(id, .damaged)
            } catch let error as POSIXError where error.code == .ENOSPC {
                fail(id, .noRoom)
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("receiving failed: \(error, privacy: .public)")
                fail(id, .failed(error.localizedDescription))
            }
            changed()
        }
    }

    @concurrent
    private static func prepare(_ offer: Offer, in inbox: Inbox) async throws -> (missing: [Inbox.Missing], have: Int64)
    {
        try inbox.prepare(offer)
    }

    /// Ends a transfer with a notice on this Mac.
    private func fail(_ id: UUID, _ reason: Snapshot.Notice.Reason) {
        if let item = incoming[id] {
            note(id, .incoming, item.person, item.offer, reason)
            finishIncoming(id, .declined)
            // For the sender it is over too, unless the sender is the reason.
            if case .changed = reason {} else { tell(item.person, .cancel(offer: id)) }
        } else if let item = outgoing[id] {
            note(id, .outgoing, item.person, item.offer, reason)
            finishOutgoing(id)
        }
        changed()
    }

    private func note(
        _ id: UUID, _ direction: Direction, _ person: PeerID, _ offer: Offer, _ reason: Snapshot.Notice.Reason
    ) {
        guard let name = names[person] else { return }
        notices.append(
            Snapshot.Notice(id: id, direction: direction, person: name, items: offer.items, reason: reason))
    }

    private func finishIncoming(_ id: UUID, _ ending: Ending) {
        guard incoming.removeValue(forKey: id) != nil else { return }
        if ending == .declined { downloads[id]?.cancel() }
        downloads[id] = nil
        done[id] = nil
        library.remove("incoming/\(id)")
        inbox.discard(id)
        remember(ending, of: id)
        library.save(endings, to: "endings")
    }

    private func finishOutgoing(_ id: UUID) {
        guard outgoing.removeValue(forKey: id) != nil else { return }
        done[id] = nil
        library.remove("outgoing/\(id)")
    }

    private func remember(_ ending: Ending, of id: UUID) {
        if endings.updateValue(ending, forKey: id) == nil { endingOrder.append(id) }
        while endingOrder.count > 500 { endings[endingOrder.removeFirst()] = nil }
    }

    private func log(_ id: UUID, _ direction: Direction, _ person: String, _ items: [String], _ places: [URL]) {
        history.insert(
            HistoryItem(id: id, direction: direction, person: person, items: items, places: places, date: .now), at: 0)
        history = Array(history.prefix(Self.maxHistory))
        library.save(history, to: "history")
    }

    /// One person's two Macs have one name; the Mac's name tells them apart.
    private func ownName(of person: Person) -> String {
        person.name == configuration.name || person.name.isEmpty ? person.device : person.name
    }

    /// Finds out what everyone is called now. A folder with someone's files follows their name.
    func updateNames() {
        var taken: Set<String> = []
        var new: [PeerID: String] = [:]
        for person in people.values.sorted(by: { $0.added < $1.added }) {
            let name = person.alias ?? ownName(of: person)
            var unique = name
            var attempt = 1
            while !taken.insert(unique.lowercased()).inserted {
                attempt += 1
                unique = "\(name) \(attempt)"
            }
            new[person.id] = unique
        }
        let old = names
        names = new
        for (id, name) in new {
            guard let before = old[id], before != name else { continue }
            let move = inbox.renameFolder(of: before, to: name)
            for index in history.indices where history[index].person == before {
                history[index].person = name
                if let move { history[index].places = history[index].places.map(move) }
            }
            library.save(history, to: "history")
        }
    }

    func savePeople() {
        library.save(people.values.sorted { $0.added < $1.added }, to: "people")
    }

    // MARK: - Showing

    /// Publishes the state soon. Many changes in a row make one picture.
    func changed() {
        guard !isPublishing else { return }
        isPublishing = true
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            isPublishing = false
            publish.yield(snapshot)
        }
    }

    public var snapshot: Snapshot {
        var snapshot = Snapshot()
        snapshot.people = people.values.sorted { $0.added < $1.added }.map {
            Snapshot.Person(
                id: $0.id, name: names[$0.id] ?? $0.name, device: $0.device,
                ownName: $0.alias == nil ? nil : ownName(of: $0), presence: presence[$0.id] ?? .offline)
        }
        snapshot.nearby = nearby.filter { people[$0.id] == nil }
        snapshot.meeting = meeting
        let asked = incoming.values.sorted { $0.created < $1.created }.map { item in
            transfer(item.offer, .incoming, item.person, isAccepted: item.isAccepted, unanswered: .asking)
        }
        let sent = outgoing.values.sorted { $0.created < $1.created }.map { item in
            transfer(item.offer, .outgoing, item.person, isAccepted: item.isAccepted, unanswered: .waitingForAnswer)
        }
        snapshot.transfers = asked + sent
        snapshot.notices = notices
        snapshot.history = history
        snapshot.isBlocked = isBlocked
        snapshot.isNetworkReady = isNetworkReady
        snapshot.address = port == 0 ? nil : Address.local(port: port)
        return snapshot
    }

    private func transfer(
        _ offer: Offer, _ direction: Direction, _ person: PeerID, isAccepted: Bool,
        unanswered: Snapshot.Transfer.Stage
    ) -> Snapshot.Transfer {
        let isOnline = sessions[person] != nil
        let stage: Snapshot.Transfer.Stage =
            if isAccepted {
                isOnline ? .moving(done: min(max(done[offer.id] ?? 0, 0), offer.size)) : .waitingForPerson
            } else {
                direction == .outgoing && !isOnline ? .waitingForPerson : unanswered
            }
        return Snapshot.Transfer(
            id: offer.id, direction: direction, person: names[person] ?? "", items: offer.items,
            size: offer.size, stage: stage)
    }
}

// MARK: - What the other Mac says

extension Hub: SessionOwner {
    func offered(_ offer: Offer, in session: Session) {
        guard sessions[session.peer] === session else { return }
        if let item = incoming[offer.id] {
            // Repeated after a reconnection: goes on from where it stopped.
            if item.person == session.peer, item.isAccepted { download(offer.id) }
            return
        }
        switch endings[offer.id] {
        case .received: return session.post(.received(offer: offer.id))
        case .declined: return session.post(.answer(offer: offer.id, isAccepted: false, have: 0))
        case nil: break
        }
        let waiting = incoming.values.count { $0.person == session.peer }
        guard offer.isSound, waiting < Self.maxOffersPerPerson else {
            Self.log.error("an offer of \(session.peer, privacy: .public) was refused")
            return session.post(.cancel(offer: offer.id))
        }
        let item = Incoming(offer: offer, person: session.peer, created: .now)
        incoming[offer.id] = item
        library.save(item, to: "incoming/\(offer.id)")
        changed()
    }

    func standing(_ offers: Set<UUID>, in session: Session) {
        for item in incoming.values where item.person == session.peer && !offers.contains(item.offer.id) {
            finishIncoming(item.offer.id, .declined)
        }
        changed()
    }

    func answered(_ offer: UUID, isAccepted: Bool, have: Int64, in session: Session) {
        guard var item = outgoing[offer], item.person == session.peer else { return }
        if isAccepted {
            done[offer] = have
            if !item.isAccepted {
                item.isAccepted = true
                outgoing[offer] = item
                library.save(item, to: "outgoing/\(offer)")
            }
            changed()
        } else {
            fail(offer, .declined)
        }
    }

    func delivered(_ offer: UUID, in session: Session) {
        guard let item = outgoing[offer], item.person == session.peer, let person = names[item.person] else { return }
        finishOutgoing(offer)
        log(offer, .outgoing, person, item.offer.items, [])
        changed()
    }

    func cancelled(_ offer: UUID, in session: Session) {
        if let item = outgoing[offer], item.person == session.peer {
            fail(offer, .cancelled)
        } else if let item = incoming[offer], item.person == session.peer {
            // An offer withdrawn before the answer leaves no trace.
            if item.isAccepted { note(offer, .incoming, item.person, item.offer, .cancelled) }
            finishIncoming(offer, .declined)
            changed()
        }
    }

    func becameStranger(in session: Session) {
        presence[session.peer] = .stranger
        changed()
    }

    func source(offer: UUID, file: Int, in session: Session) -> (url: URL, file: OfferedFile)? {
        guard let item = outgoing[offer], item.person == session.peer, item.isAccepted,
            item.offer.files.indices.contains(file)
        else { return nil }
        let file = item.offer.files[file]
        guard case .file = file.kind else { return nil }
        let parts = file.path.split(separator: "/", maxSplits: 1)
        guard let source = item.sources.first(where: { $0.name == parts[0] }) else { return nil }
        return (parts.count > 1 ? source.url.appending(path: String(parts[1])) : source.url, file)
    }

    func sourceChanged(_ offer: UUID, file: OfferedFile, in session: Session) {
        fail(offer, .changed(file: (file.path as NSString).lastPathComponent))
    }

    func moved(_ bytes: Int64, of offer: UUID, in session: Session) {
        guard sessions[session.peer] === session else { return }
        done[offer, default: 0] += bytes
        changed()
    }

    func introduced(_ name: String, in session: Session) {
        let name = Hello.clean(name)
        guard sessions[session.peer] === session, !name.isEmpty else { return }
        people[session.peer]?.name = name
        savePeople()
        updateNames()
        changed()
    }

    func ended(_ session: Session) {
        guard sessions[session.peer] === session else { return }
        sessions[session.peer] = nil
        if presence[session.peer] == .online { presence[session.peer] = .offline }
        changed()
    }
}
