import Foundation
import ShareCore
import os

/// What a session asks of the rest of the app and tells it.
protocol SessionOwner: Sendable {
    func offered(_ offer: Offer, in session: Session) async
    func standing(_ offers: Set<UUID>, in session: Session) async
    func answered(_ offer: UUID, isAccepted: Bool, have: Int64, in session: Session) async
    func delivered(_ offer: UUID, in session: Session) async
    func cancelled(_ offer: UUID, in session: Session) async
    /// The other side no longer knows this Mac.
    func becameStranger(in session: Session) async
    /// Where the bytes of a file are, if the other side may have them.
    func source(offer: UUID, file: Int, in session: Session) async -> (url: URL, file: OfferedFile)?
    func sourceChanged(_ offer: UUID, file: OfferedFile, in session: Session) async
    /// Bytes that went through since the last call.
    func moved(_ bytes: Int64, of offer: UUID, in session: Session) async
    func introduced(_ name: String, in session: Session) async
    func ended(_ session: Session) async
}

/// One connection to a person's Mac, from its beginning to its end. Sends and receives files both ways at once.
actor Session {
    enum Failure: Error {
        /// The sender changed or deleted the file.
        case gone(String)
        /// The bytes did not match their hash twice in a row.
        case damaged
        case ended
        case notAllowed
    }

    private static let log = Logger(subsystem: "inco.sharedocs", category: "session")
    /// How many files are asked for ahead, so that small files do not wait for each other's answers.
    private static let requestsAhead = 4
    private static let maxQueuedRequests = 64
    private static let progressStep: Duration = .milliseconds(100)

    nonisolated let link: any Link
    nonisolated let peer: PeerID
    nonisolated let isOutgoing: Bool
    /// The start of the other app this connection belongs to.
    nonisolated let remoteStart: UUID
    /// Whether the other app understands a change of the name.
    nonisolated let knowsNames: Bool
    private nonisolated let messages: AsyncStream<Message>
    private nonisolated let outbox: AsyncStream<Message>.Continuation
    private nonisolated let wanted: AsyncStream<Request>
    private nonisolated let requests: AsyncStream<Request>.Continuation
    private let owner: any SessionOwner

    private struct Request {
        let id: UInt32
        let offer: UUID
        let file: Int
        let offset: Int64
    }

    private struct Fetch {
        let offer: UUID
        let part: PartFile
        let done: CheckedContinuation<Data, any Error>
    }

    private var fetches: [UInt32: Fetch] = [:]
    private var lastRequest: UInt32 = 0
    private var queuedRequests = 0
    private var arriving: [UUID: [OfferedFile]] = [:]
    private var stopped: Set<UUID> = []
    private var progress: [UUID: (bytes: Int64, reported: ContinuousClock.Instant)] = [:]
    private var lastHeard = ContinuousClock.now
    private var isOver = false

    init(
        link: any Link, peer: PeerID, isOutgoing: Bool, remoteStart: UUID, knowsNames: Bool, owner: any SessionOwner
    ) {
        self.knowsNames = knowsNames
        self.link = link
        self.peer = peer
        self.isOutgoing = isOutgoing
        self.remoteStart = remoteStart
        self.owner = owner
        (messages, outbox) = AsyncStream.makeStream()
        (wanted, requests) = AsyncStream.makeStream()
    }

    /// Queues a message. Never waits, so the reader of the connection may answer without a risk that both sides stop
    /// and wait for each other.
    nonisolated func post(_ message: Message) {
        outbox.yield(message)
    }

    /// Queues the list of an offer in parts small enough for a frame.
    nonisolated func post(_ offer: Offer) {
        let step = 2_000
        for start in stride(from: 0, to: offer.files.count, by: step) {
            let end = min(start + step, offer.files.count)
            post(.offer(id: offer.id, files: Array(offer.files[start..<end]), last: end == offer.files.count))
        }
    }

    /// Sends what is queued, then ends the session.
    nonisolated func finish(with message: Message) {
        post(message)
        outbox.finish()
    }

    nonisolated func close() {
        link.close()
    }

    /// Serves the connection until it ends.
    func run() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.write() }
            group.addTask { await self.serve() }
            group.addTask { await self.watch() }
            do {
                while let frame = try await link.next() {
                    lastHeard = .now
                    try await handle(frame)
                }
            } catch {
                Self.log.info("the connection to \(self.peer, privacy: .public) broke: \(error, privacy: .public)")
            }
            isOver = true
            link.close()
            outbox.finish()
            requests.finish()
            group.cancelAll()
        }
        for fetch in fetches.values { fetch.done.resume(throwing: Failure.ended) }
        fetches = [:]
        await owner.ended(self)
    }

    // MARK: - Receiving files

    /// Fetches the files of an accepted offer. Throws when the connection ends; what has arrived stays for next time.
    func fetch(_ missing: [Inbox.Missing], of offer: UUID, into inbox: Inbox) async throws {
        stopped.remove(offer)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var rest = missing.makeIterator()
            for _ in 0..<Self.requestsAhead {
                guard let next = rest.next() else { break }
                group.addTask { try await self.fetch(next, of: offer, into: inbox) }
            }
            while try await group.next() != nil {
                guard let next = rest.next() else { continue }
                group.addTask { try await self.fetch(next, of: offer, into: inbox) }
            }
        }
        await report(offer, force: true)
    }

    private func fetch(_ missing: Inbox.Missing, of offer: UUID, into inbox: Inbox) async throws {
        for _ in 0..<2 {
            let part = try await Self.openPart(offer, missing, in: inbox)
            let before = part.offset
            let hash: Data = try await withCheckedThrowingContinuation { done in
                guard !isOver, !stopped.contains(offer), !Task.isCancelled else {
                    return done.resume(throwing: Failure.ended)
                }
                lastRequest &+= 1
                fetches[lastRequest] = Fetch(offer: offer, part: part, done: done)
                post(.get(request: lastRequest, offer: offer, file: missing.index, offset: before))
            }
            if part.matches(hash) {
                return try inbox.complete(offer, missing)
            }
            // The part from the last time may be the damaged one, so the second attempt starts from nothing.
            count(-part.offset, of: offer)
            try part.restart()
        }
        throw Failure.damaged
    }

    /// Counts the hash of what is there already, which may be gigabytes: not on this actor.
    @concurrent
    private static func openPart(_ offer: UUID, _ missing: Inbox.Missing, in inbox: Inbox) async throws -> PartFile {
        try inbox.openPart(offer, missing)
    }

    /// Ends the transfer of an offer in both directions.
    func stop(_ offer: UUID) {
        stopped.insert(offer)
        for (id, fetch) in fetches where fetch.offer == offer {
            fetches[id] = nil
            fetch.done.resume(throwing: Failure.ended)
        }
        progress[offer] = nil
    }

    private func handle(_ frame: Frame) async throws {
        switch frame {
        case .data(let id, let bytes):
            // Bytes of a stopped transfer may still be on their way.
            guard let fetch = fetches[id] else { return }
            do {
                try fetch.part.write(bytes)
            } catch {
                fetches[id] = nil
                return fetch.done.resume(throwing: error)
            }
            count(Int64(bytes.count), of: fetch.offer)
            await report(fetch.offer)
        case .message(let message): try await handle(message)
        }
    }

    private func handle(_ message: Message) async throws {
        switch message {
        case .ping: break
        case .introduce(let name): await owner.introduced(name, in: self)
        case .offer(let id, let files, let last):
            // A half of a list is worth nothing, so at most one list arrives at a time.
            arriving = arriving.filter { $0.key == id }
            arriving[id, default: []] += files
            guard arriving[id, default: []].count <= Offer.maxFiles else { throw Failure.notAllowed }
            if last, let files = arriving.removeValue(forKey: id) {
                await owner.offered(Offer(id: id, files: files), in: self)
            }
        case .standing(let offers): await owner.standing(Set(offers), in: self)
        case .answer(let offer, let isAccepted, let have):
            if isAccepted { stopped.remove(offer) }
            await owner.answered(offer, isAccepted: isAccepted, have: have, in: self)
        case .get(let id, let offer, let file, let offset):
            guard queuedRequests < Self.maxQueuedRequests else { throw Failure.notAllowed }
            queuedRequests += 1
            requests.yield(Request(id: id, offer: offer, file: file, offset: offset))
        case .end(let id, let hash):
            fetches.removeValue(forKey: id)?.done.resume(returning: hash)
        case .gone(let id):
            fetches.removeValue(forKey: id)?.done.resume(throwing: Failure.gone(""))
        case .received(let offer): await owner.delivered(offer, in: self)
        case .cancel(let offer):
            stop(offer)
            await owner.cancelled(offer, in: self)
        case .stranger:
            await owner.becameStranger(in: self)
            throw Failure.ended
        case .hello, .pairCommit, .pairNonce, .pairReveal, .pairConfirm, .pairReject:
            throw Failure.notAllowed
        }
    }

    // MARK: - Sending

    private func write() async {
        for await message in messages {
            do {
                try await link.send(.message(message))
            } catch {
                break
            }
        }
        link.close()
    }

    /// Sends the files the other side asks for, one after another.
    private func serve() async {
        for await request in wanted {
            queuedRequests -= 1
            guard !stopped.contains(request.offer),
                let source = await owner.source(offer: request.offer, file: request.file, in: self)
            else {
                post(.gone(request: request.id))
                continue
            }
            do {
                try await send(source.file, at: source.url, for: request)
            } catch is FileReader.Changed {
                post(.gone(request: request.id))
                await owner.sourceChanged(request.offer, file: source.file, in: self)
            } catch {
                break
            }
        }
    }

    @concurrent
    private func send(_ file: OfferedFile, at url: URL, for request: Request) async throws {
        let reader = try FileReader(url, offered: file)
        try reader.skip(to: request.offset)
        while let bytes = try reader.next() {
            guard await !isStopped(request.offer) else { return }
            try await link.send(.data(id: request.id, bytes: bytes))
            await count(Int64(bytes.count), of: request.offer)
            await report(request.offer)
        }
        try await link.send(.message(.end(request: request.id, hash: try reader.finish())))
        await report(request.offer, force: true)
    }

    private func isStopped(_ offer: UUID) -> Bool { stopped.contains(offer) }

    // MARK: - Progress and silence

    private func count(_ bytes: Int64, of offer: UUID) {
        progress[offer, default: (0, .now)].bytes += bytes
    }

    private func report(_ offer: UUID, force: Bool = false) async {
        guard let current = progress[offer], current.bytes != 0,
            force || ContinuousClock.now - current.reported > Self.progressStep
        else { return }
        progress[offer] = (0, .now)
        await owner.moved(current.bytes, of: offer, in: self)
    }

    /// A Mac that fell asleep does not say goodbye. Both sides say something every ten seconds, so half a minute of
    /// silence means there is nobody there.
    private func watch() async {
        while (try? await Task.sleep(for: .seconds(10))) != nil {
            guard ContinuousClock.now - lastHeard < .seconds(30) else { return link.close() }
            post(.ping)
        }
    }
}
