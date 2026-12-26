import Foundation
import ShareCore

/// The talk of two Macs that meet. Both screens show the same six digits, both people confirm them.
public enum Pairing {
    public enum Failure: Error {
        /// One of the people said no, or the other side left.
        case rejected
        /// The other side did not keep to the rules, or revealed another number than it had promised.
        case dishonest
    }

    /// Runs the talk after `hello` and returns what the other person is called.
    ///
    /// - Parameters:
    ///   - asks: whether this Mac asked to meet.
    ///   - confirm: shows the code and returns the person's answer. Cancelled when the other side says no.
    public static func meet(
        over link: any Link, me: PeerID, other: PeerID, asks: Bool, name: String,
        confirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> String {
        let mine = PairingCode.nonce()
        let theirs: Data
        if asks {
            try await link.send(.message(.pairCommit(PairingCode.commitment(to: mine, from: me))))
            guard case .pairNonce(let nonce) = try await message(from: link) else { throw Failure.dishonest }
            theirs = nonce
            try await link.send(.message(.pairReveal(mine)))
        } else {
            guard case .pairCommit(let commitment) = try await message(from: link) else { throw Failure.dishonest }
            try await link.send(.message(.pairNonce(mine)))
            guard case .pairReveal(let nonce) = try await message(from: link),
                PairingCode.commitment(to: nonce, from: other) == commitment
            else { throw Failure.dishonest }
            theirs = nonce
        }
        guard mine.count == theirs.count else { throw Failure.dishonest }
        let code =
            asks
            ? PairingCode.code(first: me, firstNonce: mine, second: other, secondNonce: theirs)
            : PairingCode.code(first: other, firstNonce: theirs, second: me, secondNonce: mine)

        // The other person may answer first, so both answers are awaited at once.
        return try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask {
                let isConfirmed = await confirm(code)
                guard isConfirmed, !Task.isCancelled else {
                    try? await link.send(.message(.pairReject))
                    throw Failure.rejected
                }
                try await link.send(.message(.pairConfirm(name: name)))
                return nil
            }
            group.addTask {
                guard case .pairConfirm(let name) = try await message(from: link) else { throw Failure.rejected }
                return name
            }
            var name: String?
            do {
                for try await answer in group {
                    name = answer ?? name
                }
            } catch {
                group.cancelAll()
                // Ends the reading that would otherwise wait for the other person.
                link.close()
                throw error
            }
            guard let name else { throw Failure.rejected }
            return name
        }
    }

    private static func message(from link: any Link) async throws -> Message {
        guard case .message(let message) = try await link.next() else { throw Failure.rejected }
        return message
    }
}
