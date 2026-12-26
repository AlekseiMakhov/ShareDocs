import Foundation
import ShareCore
import ShareNet
import Testing

@testable import ShareTransfer

/// Two hubs on one Mac, connected through real TLS.
struct TransferTests {
    private func pair() async throws -> (anna: Mac, boris: Mac) {
        let anna = try await Mac("Anna")
        let boris = try await Mac("Boris")
        try await anna.meet(boris)
        return (anna, boris)
    }

    @Test func peopleMeetAndFindEachOtherAgain() async throws {
        let (anna, boris) = try await pair()
        #expect(await anna.hub.snapshot.people.map(\.name) == ["Boris"])
        #expect(await boris.hub.snapshot.people.map(\.name) == ["Anna"])
        #expect(await anna.hub.snapshot.meeting == nil)

        await boris.stop()
        try await anna.wait("absence") { $0.people.first?.presence == .offline }
        try await boris.restart()
        try await boris.wait("reunion") { $0.people.first?.presence == .online }
        try await anna.wait("reunion") { $0.people.first?.presence == .online }
    }

    @Test func whoSaysNoStaysAStranger() async throws {
        let anna = try await Mac("Anna")
        let boris = try await Mac("Boris")
        await anna.hub.meet(at: boris.address)
        try await boris.wait("code") { if case .code = $0.meeting?.stage { true } else { false } }
        await boris.hub.confirmCode(false)
        try await anna.wait("refusal") { $0.meeting?.stage == .failed(.rejected) }
        #expect(await anna.hub.snapshot.people.isEmpty)
        #expect(await boris.hub.snapshot.people.isEmpty)
    }

    @Test func anUnknownMacGetsNothing() async throws {
        let (_, boris) = try await pair()
        let stranger = try Identity()
        let channel = try await Channel.open(to: boris.address.endpoint, as: stranger, expecting: boris.id)
        try await channel.send(.message(.hello(Hello(purpose: .share, session: UUID(), device: "x", port: nil))))
        guard case .message(.hello) = try await channel.next() else { return #expect(Bool(false)) }
        #expect(try await channel.next() == .message(.stranger))
        #expect(await boris.hub.snapshot.people.count == 1)
    }

    @Test func filesArriveAfterConsent() async throws {
        let (anna, boris) = try await pair()
        let report = noise(3_000_000)
        let file = try anna.file("Отчёт.pdf", report)
        let tool = try anna.file("App/bin/tool", Data("#!/bin/sh".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        _ = try anna.file("App/.DS_Store", Data([1]))
        _ = try anna.file("App/empty", Data())
        let app = tool.deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(
            atPath: app.appending(path: "link").path, withDestinationPath: "bin/tool")
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)

        try await anna.hub.send([file, app], to: boris.id)
        let asked = try await boris.wait("offer") { $0.transfers.first?.stage == .asking }
        #expect(asked.transfers.first?.items == ["Отчёт.pdf", "App"])
        #expect(asked.transfers.first?.person == "Anna")
        try await anna.wait("question") { $0.transfers.first?.stage == .waitingForAnswer }
        // Nothing is written before the person agrees.
        #expect(boris.received.isEmpty)

        try await boris.answer(true)
        let done = try await boris.wait("files") { $0.history.count == 1 }
        #expect(
            boris.received == [
                "Anna", "Anna/App", "Anna/App/bin", "Anna/App/bin/tool", "Anna/App/empty", "Anna/App/link",
                "Anna/Отчёт.pdf",
            ])
        let copy = boris.folder.appending(path: "Anna/Отчёт.pdf")
        #expect(try Data(contentsOf: copy) == report)
        #expect(done.history.first?.places.map(\.lastPathComponent) == ["Отчёт.pdf", "App"])
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attributes[.modificationDate] as? Date == date)
        #expect(try copy.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)
        #expect(FileManager.default.isExecutableFile(atPath: boris.folder.appending(path: "Anna/App/bin/tool").path))
        #expect(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: boris.folder.appending(path: "Anna/App/link").path) == "bin/tool")

        try await anna.wait("receipt") { $0.transfers.isEmpty && $0.history.first?.direction == .outgoing }
        // The sender keeps the original and no second copy.
        #expect(anna.received.isEmpty)
    }

    @Test func aTakenNameGetsANumber() async throws {
        let (anna, boris) = try await pair()
        for text in ["one", "two"] {
            let count = await boris.hub.snapshot.history.count
            try await anna.hub.send([anna.file("Report.pdf", Data(text.utf8))], to: boris.id)
            try await boris.answer(true)
            try await boris.wait("file") { $0.history.count == count + 1 }
        }
        #expect(boris.received == ["Anna", "Anna/Report 2.pdf", "Anna/Report.pdf"])
        #expect(try Data(contentsOf: boris.folder.appending(path: "Anna/Report.pdf")) == Data("one".utf8))
    }

    @Test func aRefusalReachesTheSender() async throws {
        let (anna, boris) = try await pair()
        try await anna.hub.send([anna.file("a.txt", Data("a".utf8))], to: boris.id)
        try await boris.answer(false)
        let snapshot = try await anna.wait("refusal") { $0.notices.first?.reason == .declined }
        #expect(snapshot.transfers.isEmpty)
        #expect(boris.received.isEmpty)
        await anna.hub.dismiss(notice: try #require(snapshot.notices.first).id)
        #expect(await anna.hub.snapshot.notices.isEmpty)
    }

    @Test func anOfferWaitsForAMacThatIsOff() async throws {
        let (anna, boris) = try await pair()
        await boris.stop()
        try await anna.wait("absence") { $0.people.first?.presence == .offline }
        let file = try anna.file("a.txt", Data("later".utf8))
        try await anna.hub.send([file], to: boris.id)
        #expect(await anna.hub.snapshot.transfers.first?.stage == .waitingForPerson)
        // The sender's app may be started again meanwhile, and the file renamed.
        await anna.stop()
        try FileManager.default.moveItem(at: file, to: anna.root.appending(path: "renamed.txt"))
        try await anna.restart()
        try await boris.restart()
        try await boris.answer(true)
        try await boris.wait("file") { $0.history.count == 1 }
        #expect(boris.received == ["Anna", "Anna/a.txt"])
    }

    @Test func aBrokenTransferGoesOnFromWhereItStopped() async throws {
        let (anna, boris) = try await pair()
        let movie = noise(400_000_000)
        try await anna.hub.send([anna.file("movie.mov", movie)], to: boris.id)
        try await boris.answer(true)
        try await boris.wait("a part of the file") {
            if case .moving(let done) = $0.transfers.first?.stage { done > 20_000_000 } else { false }
        }
        await boris.stop()
        #expect(!boris.received.contains("Anna/movie.mov"))
        try await anna.wait("break") { $0.transfers.first?.stage == .waitingForPerson }

        try await boris.restart()
        // The first thing seen after the break is at least what was there, not zero.
        let snapshot = try await boris.wait("continuation") {
            if case .moving(let done) = $0.transfers.first?.stage { done > 0 } else { !$0.history.isEmpty }
        }
        if case .moving(let done) = snapshot.transfers.first?.stage { #expect(done >= 20_000_000) }
        try await boris.wait("file", seconds: 20) { $0.history.count == 1 }
        #expect(try Data(contentsOf: boris.folder.appending(path: "Anna/movie.mov")) == movie)
        #expect(boris.received == ["Anna", "Anna/movie.mov"])
    }

    @Test func aFileChangedAfterTheOfferIsNotSent() async throws {
        let (anna, boris) = try await pair()
        let file = try anna.file("a.txt", Data("offered".utf8))
        try await anna.hub.send([file], to: boris.id)
        try await boris.wait("offer") { $0.transfers.first?.stage == .asking }
        try Data("something else".utf8).write(to: file)
        try await boris.answer(true)
        try await anna.wait("notice") { $0.notices.first?.reason == .changed(file: "a.txt") }
        try await boris.wait("notice") { $0.notices.count == 1 && $0.transfers.isEmpty }
        #expect(boris.received.isEmpty)
    }

    @Test func anOfferCanBeTakenBack() async throws {
        let (anna, boris) = try await pair()
        try await anna.hub.send([anna.file("a.txt", Data("a".utf8))], to: boris.id)
        let snapshot = try await boris.wait("offer") { $0.transfers.first?.stage == .asking }
        await boris.stop()
        try await anna.wait("absence") { $0.people.first?.presence == .offline }
        // Taken back while the other Mac is off: it learns about it when it is back.
        await anna.hub.cancel(try #require(snapshot.transfers.first).id)
        try await boris.restart()
        try await boris.wait("nothing to answer") { $0.people.first?.presence == .online && $0.transfers.isEmpty }
        #expect(await boris.hub.snapshot.notices.isEmpty)
    }

    @Test func aTransferCanBeStoppedMidway() async throws {
        let (anna, boris) = try await pair()
        try await anna.hub.send([anna.file("movie.mov", noise(400_000_000))], to: boris.id)
        try await boris.answer(true)
        let snapshot = try await boris.wait("a part of the file") {
            if case .moving(let done) = $0.transfers.first?.stage { done > 1_000_000 } else { false }
        }
        await boris.hub.cancel(try #require(snapshot.transfers.first).id)
        try await anna.wait("notice") { $0.notices.first?.reason == .cancelled }
        #expect(boris.received.isEmpty)
        // The connection stays good for the next file.
        try await anna.hub.send([anna.file("b.txt", Data("b".utf8))], to: boris.id)
        try await boris.answer(true)
        try await boris.wait("file") { $0.history.count == 1 }
    }

    @Test func manySmallFilesDoNotCrawl() async throws {
        let (anna, boris) = try await pair()
        for index in 0..<2_000 { _ = try anna.file("Many/\(index % 20)/\(index).txt", Data("\(index)".utf8)) }
        try await anna.hub.send([anna.root.appending(path: "Files/Many")], to: boris.id)
        let start = ContinuousClock.now
        try await boris.answer(true)
        try await boris.wait("files", seconds: 30) { $0.history.count == 1 }
        // The sender's folder, the sent folder, 20 folders in it and the files.
        #expect(boris.received.count == 2_022)
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func bothSidesSendAtOnce() async throws {
        let (anna, boris) = try await pair()
        let left = noise(60_000_000)
        let right = noise(60_000_000)
        try await anna.hub.send([anna.file("left", left)], to: boris.id)
        try await boris.hub.send([boris.file("right", right)], to: anna.id)
        try await boris.answer(true)
        try await anna.answer(true)
        for mac in [anna, boris] { try await mac.wait("both files", seconds: 20) { $0.history.count == 2 } }
        #expect(try Data(contentsOf: boris.folder.appending(path: "Anna/left")) == left)
        #expect(try Data(contentsOf: anna.folder.appending(path: "Boris/right")) == right)
    }

    @Test func aForgottenMacHasToMeetAgain() async throws {
        let (anna, boris) = try await pair()
        await boris.hub.forget(anna.id)
        try await anna.wait("news") { $0.people.first?.presence == .stranger }
        #expect(await boris.hub.snapshot.people.isEmpty)
        await anna.hub.meetAgain(boris.id)
        for mac in [anna, boris] {
            try await mac.wait("code") { if case .code = $0.meeting?.stage { true } else { false } }
            await mac.hub.confirmCode(true)
        }
        try await anna.wait("person") { $0.people.first?.presence == .online }
    }

    /// Boris has a file from Anna in the folder "Anna".
    private func pairWithAFile() async throws -> (anna: Mac, boris: Mac) {
        let (anna, boris) = try await pair()
        try await anna.hub.send([anna.file("a.txt", Data("a".utf8))], to: boris.id)
        try await boris.answer(true)
        try await boris.wait("file") { $0.history.count == 1 }
        return (anna, boris)
    }

    @Test func aNewNameReachesThoseWhoKnowMe() async throws {
        let (anna, boris) = try await pairWithAFile()
        await anna.hub.introduce(as: "Anna Work")
        let snapshot = try await boris.wait("new name") { $0.people.first?.name == "Anna Work" }
        // The files stay together, and the list of recent transfers still finds them.
        #expect(boris.received == ["Anna Work", "Anna Work/a.txt"])
        #expect(snapshot.history.first?.person == "Anna Work")
        let place = try #require(snapshot.history.first?.places.first)
        #expect(FileManager.default.fileExists(atPath: place.path))

        // Who was away learns the name at the next connection.
        await boris.stop()
        try await anna.wait("absence") { $0.people.first?.presence == .offline }
        await anna.hub.introduce(as: "Annie")
        try await boris.restart()
        try await boris.wait("newer name") { $0.people.first?.name == "Annie" }
        #expect(boris.received == ["Annie", "Annie/a.txt"])
    }

    @Test func aNameGivenHereStaysHere() async throws {
        let (anna, boris) = try await pairWithAFile()
        await boris.hub.rename(anna.id, to: "Sister")
        #expect(await boris.hub.snapshot.people.first?.name == "Sister")
        #expect(await boris.hub.snapshot.people.first?.ownName == "Anna")
        #expect(boris.received == ["Sister", "Sister/a.txt"])

        await anna.hub.introduce(as: "Annie")
        try await boris.wait("own name") { $0.people.first?.ownName == "Annie" }
        await boris.stop()
        try await boris.restart()
        #expect(await boris.hub.snapshot.people.first?.name == "Sister")
        #expect(await anna.hub.snapshot.people.first?.name == "Boris")

        await boris.hub.rename(anna.id, to: " ")
        #expect(await boris.hub.snapshot.people.first?.name == "Annie")
        #expect(await boris.hub.snapshot.people.first?.ownName == nil)
        #expect(boris.received == ["Annie", "Annie/a.txt"])
    }

    @Test func aFolderOfSomeoneElseIsNotTakenOver() async throws {
        let (anna, boris) = try await pairWithAFile()
        let other = boris.folder.appending(path: "Clara")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: other.appending(path: "b.txt"))
        await boris.hub.rename(anna.id, to: "Clara")
        #expect(boris.received == ["Anna", "Anna/a.txt", "Clara", "Clara/b.txt"])
        // Only the case differs: that is the same folder.
        await boris.hub.rename(anna.id, to: "")
        await boris.hub.rename(anna.id, to: "ANNA")
        #expect(boris.received == ["ANNA", "ANNA/a.txt", "Clara", "Clara/b.txt"])
    }

    @Test func twoMacsOfOnePersonAreToldApart() async throws {
        let one = try await Mac("Anna")
        let two = try await Mac("Anna", device: "MacBook Pro")
        try await one.meet(two)
        #expect(await one.hub.snapshot.people.first?.name == "MacBook Pro")
        await two.hub.introduce(as: "Anna Home")
        try await one.wait("name") { $0.people.first?.name == "Anna Home" }
    }

    /// Version 0.1.0 sends no name and ends the connection at a message it does not know.
    @Test func theFirstVersionIsNotDisturbed() async throws {
        let (anna, boris) = try await pair()
        await boris.stop()
        try await anna.wait("absence") { $0.people.first?.presence == .offline }
        let channel = try await Channel.open(to: anna.address.endpoint, as: boris.identity, expecting: anna.id)
        try await channel.send(.message(.hello(Hello(purpose: .share, session: UUID(), device: "Old Mac", port: nil))))
        guard case .message(.hello) = try await channel.next(), case .message(.standing) = try await channel.next()
        else { return #expect(Bool(false)) }
        #expect(await anna.hub.snapshot.people.first?.name == "Boris")

        await anna.hub.introduce(as: "Annie")
        try await anna.hub.send([anna.file("a.txt", Data("a".utf8))], to: boris.id)
        // The offer is the next thing said, with nothing about the name before it.
        guard case .message(.offer) = try await channel.next() else {
            Issue.record("something else came before the offer")
            return
        }
    }

    @Test func aDishonestPersonGetsNeitherFilesNorPlaces() async throws {
        let (anna, boris) = try await pair()
        try await anna.hub.send([anna.file("secret.txt", Data("secret".utf8))], to: boris.id)
        let offer = try #require(try await boris.wait("offer") { $0.transfers.count == 1 }.transfers.first).id
        await boris.stop()
        try await anna.wait("absence") { $0.people.first?.presence == .offline }

        // Boris's key with a program that does not keep to the rules.
        let channel = try await Channel.open(to: anna.address.endpoint, as: boris.identity, expecting: anna.id)
        try await channel.send(.message(.hello(Hello(purpose: .share, session: UUID(), device: "x", port: nil))))
        // The file was offered but not accepted, and the other number does not exist.
        try await channel.send(.message(.get(request: 1, offer: offer, file: 0, offset: 0)))
        try await channel.send(.message(.get(request: 2, offer: UUID(), file: 9, offset: -1)))
        let escape = UUID()
        let files = [OfferedFile(path: "../../escape.txt", kind: .file(size: 1, executable: false), modified: 0)]
        try await channel.send(.message(.offer(id: escape, files: files, last: true)))
        var gone: Set<UInt32> = []
        var isRefused = false
        while gone.count < 2 || !isRefused {
            switch try await channel.next() {
            case .message(.gone(let id)): gone.insert(id)
            case .message(.cancel(let id)): isRefused = id == escape
            case .data, nil:
                Issue.record("got bytes or was cut off")
                return
            default: continue
            }
        }
        #expect(await !anna.hub.snapshot.transfers.contains { $0.direction == .incoming })
    }

    @Test(arguments: [
        ("192.168.1.5", "192.168.1.5", 48_620), ("mac.local:5000", "mac.local", 5000),
        (" 10.0.0.1 ", "10.0.0.1", 48_620),
        ("fe80::1", "fe80::1", 48_620),
    ])
    func readsTypedAddresses(text: String, host: String, port: UInt16) {
        #expect(Address(text) == Address(host: host, port: port))
    }

    @Test(arguments: ["", "a b", "host:", "host:99999", ":5", "http://host"])
    func refusesOtherText(text: String) {
        #expect(Address(text) == nil)
    }
}
