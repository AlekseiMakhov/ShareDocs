/// A connection to the other Mac, already encrypted, with the other side known.
public protocol Link: Sendable {
    /// Returns when the bytes are handed to the network, so a sender cannot outrun it.
    func send(_ frame: Frame) async throws
    /// The next frame, or nil when the other side closed. For one reader: reading slowly slows the sender down.
    func next() async throws -> Frame?
    func close()
}
