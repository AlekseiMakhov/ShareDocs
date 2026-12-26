import Foundation
import Network
import ShareCore
import ShareNet

/// Getting to know another Mac: one meeting at a time.
extension Hub {
    public func meet(_ mac: Nearby) {
        ask(mac.endpoint, expecting: mac.id, Partner(name: mac.name ?? mac.device, device: mac.device))
    }

    /// For a Mac that is not seen in the network, by its address.
    public func meet(at address: Address) {
        ask(
            address.endpoint, expecting: nil, Partner(name: address.description, device: address.description))
    }

    /// Someone whose app has forgotten this Mac.
    public func meetAgain(_ id: PeerID) {
        guard let person = people[id] else { return }
        let partner = Partner(name: person.alias ?? person.name, device: person.device)
        if let mac = nearby.first(where: { $0.id == id }) {
            meet(mac)
        } else if let address = person.address {
            ask(address.endpoint, expecting: id, partner)
        } else {
            meeting = Snapshot.Meeting(name: partner.name, device: partner.device, stage: .failed(.unreachable))
            changed()
        }
    }

    /// The person compared the codes.
    public func confirmCode(_ matches: Bool) {
        guard let answer = codeAnswer else { return }
        codeAnswer = nil
        if matches, let current = meeting, case .code(let code) = current.stage {
            meeting = Snapshot.Meeting(name: current.name, device: current.device, stage: .waiting(code))
        }
        answer.resume(returning: matches)
        changed()
    }

    /// Leaves the meeting at any stage and closes its message.
    public func endMeeting() {
        confirmCode(false)
        meetingTask?.cancel()
        meetingTask = nil
        meeting = nil
        changed()
    }

    private func ask(_ endpoint: NWEndpoint, expecting: PeerID?, _ partner: Partner) {
        guard meetingTask == nil else { return }
        meeting = Snapshot.Meeting(name: partner.name, device: partner.device, stage: .connecting)
        changed()
        meetingTask = Task {
            let channel: Channel
            let hello: Hello
            do {
                channel = try await Channel.open(to: endpoint, as: identity, expecting: expecting)
                try await channel.send(.message(.hello(self.hello(.pair))))
                guard let answer = try await Self.hello(from: channel) else { throw Channel.Failure.closed }
                hello = answer
            } catch {
                Self.log.info("the other Mac was not reached: \(error, privacy: .public)")
                return endMeeting(with: .unreachable, partner)
            }
            await talk(over: channel, hello, asks: true)
        }
    }

    /// Another Mac wants to meet.
    func meet(_ channel: Channel, _ hello: Hello) async {
        let isTooSoon = refused[channel.peer].map { ContinuousClock.now - $0 < .seconds(60) } ?? false
        let isFree = meetingTask == nil && (meeting == nil || meeting?.isOver == true)
        guard isFree, !isTooSoon, channel.peer != identity.id else {
            try? await channel.send(.message(.pairReject))
            return channel.close()
        }
        meeting = Snapshot.Meeting(
            name: Partner(hello).name, device: hello.deviceName, stage: .connecting)
        meetingTask = Task { await talk(over: channel, hello, asks: false) }
    }

    private func talk(over channel: Channel, _ hello: Hello, asks: Bool) async {
        guard hello.version == Hello.currentProtocol else {
            channel.close()
            return endMeeting(with: .outdated, Partner(hello))
        }
        // Nobody compares codes for longer than this.
        let timer = Task {
            try await Task.sleep(for: .seconds(180))
            channel.close()
        }
        defer { timer.cancel() }
        do {
            let name = try await withTaskCancellationHandler {
                try await Pairing.meet(
                    over: channel, me: identity.id, other: channel.peer, asks: asks, name: configuration.name
                ) { code in await self.compare(code, Partner(hello)) }
            } onCancel: {
                channel.close()
            }
            meet(name, channel, hello)
        } catch {
            channel.close()
            if !asks { refused[channel.peer] = .now }
            guard !Task.isCancelled else { return }
            endMeeting(
                with: error as? Pairing.Failure == .dishonest ? .dishonest : .rejected, Partner(hello))
        }
    }

    private func meet(_ name: String, _ channel: Channel, _ hello: Hello) {
        // Someone met again keeps the name they were given here.
        let alias = people[channel.peer]?.alias
        people[channel.peer] = Person(
            id: channel.peer, name: Hello.clean(name), alias: alias, device: hello.deviceName, address: nil,
            added: people[channel.peer]?.added ?? .now)
        savePeople()
        meeting = nil
        meetingTask = nil
        refused[channel.peer] = nil
        adopt(channel, hello)
    }

    /// Shows the code and waits for the person.
    private func compare(_ code: String, _ partner: Partner) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                guard !Task.isCancelled else { return answer.resume(returning: false) }
                codeAnswer = answer
                meeting = Snapshot.Meeting(name: partner.name, device: partner.device, stage: .code(code))
                changed()
            }
        } onCancel: {
            Task { await self.confirmCode(false) }
        }
    }

    private func endMeeting(with failure: Snapshot.Meeting.Failure, _ partner: Partner) {
        confirmCode(false)
        meeting = Snapshot.Meeting(name: partner.name, device: partner.device, stage: .failed(failure))
        meetingTask = nil
        changed()
    }
}

/// Who is on the other side while the two do not know each other yet.
private struct Partner {
    let name: String
    let device: String

    init(name: String, device: String) {
        self.name = name
        self.device = device
    }

    init(_ hello: Hello) {
        self.init(name: hello.personName ?? hello.deviceName, device: hello.deviceName)
    }
}

extension Snapshot.Meeting {
    fileprivate var isOver: Bool {
        if case .failed = stage { true } else { false }
    }
}
