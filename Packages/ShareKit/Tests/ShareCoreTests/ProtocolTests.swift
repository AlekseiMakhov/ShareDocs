import Foundation
import Testing

@testable import ShareCore

struct ProtocolTests {
    @Test func framesSurviveTheWire() throws {
        let file = OfferedFile(path: "Фото/й.jpg", kind: .file(size: 9, executable: true), modified: 7)
        let frames: [Frame] = [
            .message(.offer(id: UUID(), files: [file], last: true)), .message(.ping),
            .data(id: 70_000, bytes: Data([0, 1, 255])),
            .data(id: 0, bytes: Data()),
        ]
        for frame in frames {
            let data = try frame.encoded()
            let header = try Frame.header(data.prefix(Frame.headerSize))
            #expect(header.length == data.count - Frame.headerSize)
            #expect(try Frame(kind: header.kind, body: Data(data.dropFirst(Frame.headerSize))) == frame)
        }
    }

    @Test func understandsAHelloOfTheFirstVersion() throws {
        let text = #"{"hello":{"_0":{"version":1,"purpose":"share","session":"\#(UUID())","device":"Mac"}}}"#
        guard case .hello(let hello) = try JSONDecoder().decode(Message.self, from: Data(text.utf8)) else {
            return #expect(Bool(false))
        }
        #expect(hello.personName == nil && hello.deviceName == "Mac")
    }

    @Test func refusesHeadersItCannotTrust() {
        #expect(throws: Frame.FormatError.tooLarge) { try Frame.header(Data([1, 255, 255, 255, 255])) }
        #expect(throws: Frame.FormatError.unknownKind) { try Frame.header(Data([9, 0, 0, 0, 1])) }
        #expect(throws: Frame.FormatError.damaged) { try Frame(kind: 2, body: Data([1])) }
    }

    @Test(arguments: [
        "", "/etc/passwd", "../a", "a/../../b", "a//b", "a/", ".", "a/./b", "a\0b", ".sharedocs-x/a", "a/.sharedocs-x",
        String(repeating: "й", count: 128), String(repeating: "a/", count: 500) + "a",
    ])
    func refusesUnsafePaths(path: String) {
        #expect(!RelativePath.isSafe(path))
    }

    @Test(arguments: ["a", "a/b.txt", "Фото с дачи/й.jpg", "..a", "a..b", ".env", ".DS_Store"])
    func acceptsOrdinaryPaths(path: String) {
        #expect(RelativePath.isSafe(path))
    }

    @Test func linksStayInsideTheItem() {
        #expect(RelativePath.isSafe(target: "Versions/Current/App", ofLinkAt: "App.framework/App"))
        #expect(RelativePath.isSafe(target: "../b", ofLinkAt: "a/c/link"))
        #expect(!RelativePath.isSafe(target: "../b", ofLinkAt: "a/link"))
        #expect(!RelativePath.isSafe(target: "b/../../../c", ofLinkAt: "a/c/link"))
        #expect(!RelativePath.isSafe(target: "/etc/passwd", ofLinkAt: "a/link"))
        #expect(!RelativePath.isSafe(target: "b", ofLinkAt: "link"))
    }

    @Test(arguments: [
        ("Report.pdf", true, "Report 2.pdf"), ("README", true, "README 2"), ("v1.2", false, "v1.2 2"),
        (".env", true, ".env 2"),
    ])
    func numbersNamesAsFinderDoes(name: String, keepsExtension: Bool, expected: String) {
        #expect(RelativePath.numbered(name, attempt: 1, keepsExtension: keepsExtension) == name)
        #expect(RelativePath.numbered(name, attempt: 2, keepsExtension: keepsExtension) == expected)
    }

    @Test func makesFolderNamesOfPeople() {
        #expect(RelativePath.folderName(for: "Анна Иванова") == "Анна Иванова")
        #expect(RelativePath.folderName(for: "../a/b:c") == "-a-b-c")
        #expect(RelativePath.folderName(for: " .. ") == "Unknown")
    }

    private func offer(_ files: [(String, OfferedFile.Kind)]) -> Offer {
        Offer(files: files.map { OfferedFile(path: $0.0, kind: $0.1, modified: 0) })
    }

    @Test func acceptsAnOrdinaryOffer() {
        let file = OfferedFile.Kind.file(size: 5, executable: false)
        let sound = offer([("a", .folder), ("a/b", file), ("a/c", .link(target: "b")), ("d.txt", file)])
        #expect(sound.isSound)
        #expect(sound.items == ["a", "d.txt"])
        #expect(sound.size == 10)
    }

    @Test func refusesOffersThatWouldLeaveTheirFolder() {
        let file = OfferedFile.Kind.file(size: 5, executable: false)
        #expect(!offer([]).isSound)
        #expect(!offer([("../a", file)]).isSound)
        #expect(!offer([("a/b", file)]).isSound)
        #expect(!offer([("a", .folder), ("a/l", .link(target: "../..")), ("b", file)]).isSound)
        // A file "inside" a link would be written wherever the link leads.
        #expect(!offer([("a", .folder), ("a/l", .link(target: "x")), ("a/l/b", file)]).isSound)
        #expect(!offer([("a", file), ("A", file)]).isSound)
        #expect(!offer([("a", .file(size: -1, executable: false))]).isSound)
        #expect(
            !offer([("a", .file(size: .max, executable: false)), ("b", .file(size: 1, executable: false))]).isSound)
    }

    @Test func bothSidesSeeOneCodeAndAStrangerInTheMiddleSpoilsIt() {
        let a = PeerID(publicKey: Data([1]))
        let b = PeerID(publicKey: Data([2]))
        let stranger = PeerID(publicKey: Data([3]))
        let x = PairingCode.nonce()
        let y = PairingCode.nonce()
        let code = PairingCode.code(first: a, firstNonce: x, second: b, secondNonce: y)
        #expect(code.count == 6)
        #expect(code == PairingCode.code(first: a, firstNonce: x, second: b, secondNonce: y))
        // With the stranger's keys in between, even the same numbers give each side another code.
        let left = PairingCode.code(first: a, firstNonce: x, second: stranger, secondNonce: y)
        let right = PairingCode.code(first: stranger, firstNonce: x, second: b, secondNonce: y)
        #expect(Set([code, left, right]).count > 1)
        #expect(PairingCode.commitment(to: x, from: a) != PairingCode.commitment(to: x, from: stranger))
    }

    @Test func readsOnlyRealPeerIDs() throws {
        let id = PeerID(publicKey: Data([1]))
        #expect(try JSONDecoder().decode([PeerID].self, from: JSONEncoder().encode([id])) == [id])
        #expect(PeerID(hex: "../../etc") == nil)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([PeerID].self, from: Data(#"["abc"]"#.utf8)) }
    }
}
