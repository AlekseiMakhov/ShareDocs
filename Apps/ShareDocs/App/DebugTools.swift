#if DEBUG
    import Foundation
    import ShareCore
    import ShareTransfer

    /// Drives debug copies of the app without a person, through environment variables. Not in release builds: there a
    /// code is confirmed only by a click.
    ///
    /// - `SD_PROFILE`: a name for a copy with its own key, people and folder.
    /// - `SD_NAME`, `SD_PORT`: how the copy introduces itself and where it listens.
    /// - `SD_MEET`: an address to meet at the start.
    /// - `SD_AUTO`: seconds after which codes are confirmed and files accepted.
    /// - `SD_SEND`: a file to send as soon as someone is online.
    /// - `SD_HIDDEN`: behaves as if the icon did not fit into the menu bar.
    /// - `SD_DEMO`: shows invented data instead of working; see `demo`.
    @MainActor
    enum DebugTools {
        private static let environment = ProcessInfo.processInfo.environment

        static let profile = environment["SD_PROFILE"].map { " \($0)" } ?? ""

        static let hidesIcon = environment["SD_HIDDEN"] != nil
        static var isAutomatic: Bool { environment["SD_AUTO"] != nil }

        static func adjust(_ configuration: inout Hub.Configuration) {
            if let name = environment["SD_NAME"] {
                configuration.name = name
                configuration.device = "\(name)'s Mac"
            }
            if let port = environment["SD_PORT"].flatMap(UInt16.init) { configuration.port = port }
        }

        static func run(_ model: AppModel) {
            Task {
                if let address = environment["SD_MEET"].flatMap(Address.init) {
                    try await Task.sleep(for: .seconds(1))
                    model.meet(at: address)
                }
                guard let delay = environment["SD_AUTO"].flatMap(Double.init) else { return }
                var file = environment["SD_SEND"].map { URL(filePath: $0) }
                while true {
                    try await Task.sleep(for: .milliseconds(100))
                    if case .code = model.state.meeting?.stage {
                        try await Task.sleep(for: .seconds(delay))
                        model.confirmCode(true)
                    }
                    for transfer in model.state.transfers where transfer.stage == .asking {
                        try await Task.sleep(for: .seconds(delay))
                        model.answer(transfer.id, accept: true)
                    }
                    if let item = file, let person = model.state.people.first, person.presence == .online {
                        file = nil
                        model.send([item], to: person.id)
                    }
                }
            }
        }

        static var demo: Snapshot? {
            guard let name = environment["SD_DEMO"] else { return nil }
            var state = Snapshot()
            let people = ["Anna", "Boris"].enumerated().map { index, name in
                Snapshot.Person(
                    id: PeerID(publicKey: Data([UInt8(index)])), name: name, device: "\(name)'s MacBook Air",
                    presence: index == 0 ? .online : .offline)
            }
            func transfer(_ stage: Snapshot.Transfer.Stage, _ direction: Direction, _ person: String, _ items: [String])
                -> Snapshot.Transfer
            {
                Snapshot.Transfer(
                    id: UUID(), direction: direction, person: person, items: items, size: 12_000_000, stage: stage)
            }
            let items = ["Report.pdf", "Beach.jpg", "Sources.zip"]
            if name != "empty" { state.people = people }
            switch name {
            case "asking": state.transfers = [transfer(.asking, .incoming, "Anna", items)]
            case "moving": state.transfers = [transfer(.moving(done: 5_400_000), .incoming, "Anna", items)]
            case "waiting":
                state.transfers = [
                    transfer(.waitingForAnswer, .outgoing, "Anna", ["Trip.mov"]),
                    transfer(.waitingForPerson, .outgoing, "Boris", ["Sources.zip"]),
                ]
            case "problem":
                state.notices = [
                    Snapshot.Notice(
                        id: UUID(), direction: .outgoing, person: "Anna", items: ["Trip.mov"], reason: .declined)
                ]
            case "code": state.meeting = Snapshot.Meeting(device: "Anna's MacBook Air", stage: .code("482913"))
            default: break
            }
            return state
        }
    }
#endif
