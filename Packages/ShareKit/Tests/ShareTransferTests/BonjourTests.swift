import Foundation
import ShareCore
import ShareNet
import Testing

/// Looks into the real local network, where the system may first ask for a permission. Runs on request only:
/// `make test-bonjour`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SHAREDOCS_BONJOUR"] != nil), .timeLimit(.minutes(1)))
struct BonjourTests {
    @Test func twoMacsSeeEachOther() async throws {
        let left = Node(identity: try Identity(), device: "ShareDocs test A")
        let other = try Identity()
        let right = Node(identity: other, device: "ShareDocs test B", name: "Анна")
        left.start(port: 0)
        right.start(port: 0)
        defer {
            left.stop()
            right.stop()
        }
        var isRenamed = false
        for await event in left.events {
            switch event {
            case .blocked(true):
                Issue.record("the local network is not allowed for this process")
                return
            case .nearby(let macs):
                guard let mac = macs.first(where: { $0.id == other.id }) else { continue }
                #expect(mac.device == "ShareDocs test B")
                guard isRenamed else {
                    #expect(mac.name == "Анна")
                    isRenamed = true
                    right.rename("Annie")
                    continue
                }
                guard mac.name == "Annie" else { continue }
                let channel = try await Channel.open(to: mac.endpoint, as: try Identity(), expecting: other.id)
                #expect(channel.peer == other.id)
                channel.close()
                return
            default: continue
            }
        }
    }
}
