import Foundation
import Testing

@testable import ShareCore

struct RequestBoxTests {
    private let temporary: TemporaryDirectory
    private let box: RequestBox
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        temporary = try TemporaryDirectory()
        box = RequestBox(directory: temporary.url)
    }

    @Test func handsOverRequestsOnceOldestFirst() throws {
        let second = SendRequest(
            paths: ["/b.txt"], person: PeerID(publicKey: Data([1])), date: now.addingTimeInterval(-1))
        let first = SendRequest(paths: ["/Отчёт за май.pdf", "/a.txt"], date: now.addingTimeInterval(-2))
        try box.post(second)
        try box.post(first)
        #expect(try box.take(now: now) == [first, second])
        #expect(try box.take(now: now).isEmpty)
    }

    @Test func forgetsOldRequests() throws {
        try box.post(SendRequest(paths: ["/a.txt"], date: now.addingTimeInterval(-RequestBox.maxAge - 1)))
        #expect(try box.take(now: now).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.url.path).isEmpty)
    }

    @Test func showsPeopleToTheExtension() throws {
        #expect(box.people.isEmpty)
        let people = [MenuPerson(id: PeerID(publicKey: Data([1])), name: "Анна")]
        try box.publish(people)
        #expect(box.people == people)
        // The list is not a request.
        #expect(try box.take(now: now).isEmpty)
        #expect(box.people == people)
    }

    @Test func anUnreadableRequestDoesNotStopTheOthers() throws {
        _ = try temporary.file("broken.json", "{")
        let request = SendRequest(paths: ["/a.txt"], date: now)
        try box.post(request)
        #expect(try box.take(now: now) == [request])
    }
}
