import CryptoKit
import Darwin
import Foundation
import ShareCore

/// Reads an offered file and watches that it is still the one that was offered.
final class FileReader {
    struct Changed: Error {}

    static let chunk = 256 << 10

    private let descriptor: Int32
    private let file: OfferedFile
    private var hasher = SHA256()
    private var position: Int64 = 0

    init(_ url: URL, offered file: OfferedFile) throws {
        descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        self.file = file
        guard descriptor >= 0 else { throw Changed() }
        try check()
    }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    /// Reads up to `offset`, only to count these bytes in the hash: the other Mac has them already.
    func skip(to offset: Int64) throws {
        guard offset >= 0, offset <= file.size else { throw Changed() }
        while position < offset {
            _ = try read(Int(min(Int64(Self.chunk), offset - position)))
        }
    }

    /// The next bytes, or nil at the end.
    func next() throws -> Data? {
        guard position < file.size else { return nil }
        return try read(Int(min(Int64(Self.chunk), file.size - position)))
    }

    /// The hash of the whole file, if nobody changed it meanwhile.
    func finish() throws -> Data {
        try check()
        return Data(hasher.finalize())
    }

    private func read(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let length = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, count) }
        guard length > 0 else { throw Changed() }
        data.count = length
        hasher.update(data: data)
        position += Int64(length)
        return data
    }

    private func check() throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.kind == S_IFREG, info.st_size == file.size,
            info.modified == file.modified
        else { throw Changed() }
    }
}
