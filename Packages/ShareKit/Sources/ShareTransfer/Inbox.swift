import CoreServices
import CryptoKit
import Darwin
import Foundation
import ShareCore

/// The folder for received files. A transfer is put together in a hidden folder beside them and appears whole, under
/// the sender's name.
struct Inbox: Sendable {
    let folder: URL

    /// What is still to be fetched of one file.
    struct Missing: Sendable, Equatable {
        let index: Int
        let file: OfferedFile
    }

    /// Removes the remains of transfers that will not go on.
    func clean(keeping offers: Set<UUID>) throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = Set(offers.map { staging($0).lastPathComponent })
        for name in try files.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        where name.hasPrefix(RelativePath.privatePrefix) && !kept.contains(name) {
            try files.removeItem(at: folder.appending(path: name))
        }
    }

    /// Gives a person's folder their new name and returns how the places in it change. Nil when there was no folder or
    /// the new name is taken: then the old files stay where they are and new ones come to the new folder.
    func renameFolder(of person: String, to name: String) -> ((URL) -> URL)? {
        let old = folder.appending(path: RelativePath.folderName(for: person), directoryHint: .isDirectory)
        let new = folder.appending(path: RelativePath.folderName(for: name), directoryHint: .isDirectory)
        let (from, to) = (old.path(percentEncoded: false), new.path(percentEncoded: false))
        // "anna" and "Anna" are one folder for the disk, so the new name is not taken by anyone else.
        let flags = from.lowercased() == to.lowercased() ? 0 : UInt32(RENAME_EXCL)
        guard from != to, renamex_np(String(from.dropLast()), String(to.dropLast()), flags) == 0 else { return nil }
        return { place in
            let path = place.path(percentEncoded: false)
            return path.hasPrefix(from) ? URL(filePath: to + path.dropFirst(from.count)) : place
        }
    }

    func discard(_ offer: UUID) {
        try? FileManager.default.removeItem(at: staging(offer))
    }

    /// Makes the folders of the transfer and returns the files that have not arrived yet. `have` counts the bytes
    /// that arrived before, those of unfinished files too.
    func prepare(_ offer: Offer) throws -> (missing: [Missing], have: Int64) {
        let files = FileManager.default
        try files.createDirectory(at: parts(offer.id), withIntermediateDirectories: true)
        try files.createDirectory(at: whole(offer.id), withIntermediateDirectories: true)
        var missing: [Missing] = []
        var have: Int64 = 0
        for (index, file) in offer.files.enumerated() {
            let place = whole(offer.id).appending(path: file.path)
            switch file.kind {
            case .folder: try files.createDirectory(at: place, withIntermediateDirectories: true)
            case .link: break
            case .file(let size, _):
                // A file gets to its place only after its hash was checked.
                if Self.size(of: place) == size {
                    have += size
                } else {
                    missing.append(Missing(index: index, file: file))
                    have += min(Self.size(of: part(offer.id, index)) ?? 0, size)
                }
            }
        }
        return (missing, have)
    }

    /// Whether the disk has room for what is still to come.
    func hasRoom(for bytes: Int64) -> Bool {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
        // Some room stays for everything else on the Mac.
        return free > bytes + 200 << 20
    }

    func openPart(_ offer: UUID, _ missing: Missing) throws -> PartFile {
        try PartFile(part(offer, missing.index), size: missing.file.size)
    }

    /// Puts a checked file to its place in the hidden folder.
    func complete(_ offer: UUID, _ missing: Missing) throws {
        let part = part(offer, missing.index)
        if case .file(_, let executable) = missing.file.kind {
            guard chmod(part.path(percentEncoded: false), executable ? 0o755 : 0o644) == 0 else {
                throw POSIXError.last
            }
        }
        try Self.quarantine(part)
        try Self.setModified(missing.file.modified, of: part)
        let place = whole(offer).appending(path: missing.file.path)
        guard rename(part.path(percentEncoded: false), place.path(percentEncoded: false)) == 0 else {
            throw POSIXError.last
        }
    }

    /// Shows the finished transfer in the sender's folder and returns where the items are.
    func finish(_ offer: Offer, from person: String) throws -> [URL] {
        let files = FileManager.default
        for file in offer.files {
            if case .link(let target) = file.kind {
                let place = whole(offer.id).appending(path: file.path).path(percentEncoded: false)
                try? files.removeItem(atPath: place)
                try files.createSymbolicLink(atPath: place, withDestinationPath: target)
            }
        }
        // Inner folders first: putting anything into a folder changes its date.
        for file in offer.files.reversed() where file.kind == .folder {
            let place = whole(offer.id).appending(path: file.path)
            try Self.quarantine(place)
            try Self.setModified(file.modified, of: place)
        }
        let home = folder.appending(path: RelativePath.folderName(for: person), directoryHint: .isDirectory)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        let places = try offer.files.filter { !$0.path.contains("/") }.map { try move($0, of: offer.id, to: home) }
        discard(offer.id)
        return places
    }

    /// Moves to the first free name. Trying the move, rather than looking first, leaves no moment for another file to
    /// take the name.
    private func move(_ item: OfferedFile, of offer: UUID, to home: URL) throws -> URL {
        let source = whole(offer).appending(path: item.path)
        let isPackage = (try? source.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        var attempt = 1
        while true {
            let name = RelativePath.numbered(
                item.path, attempt: attempt, keepsExtension: item.kind != .folder || isPackage)
            let target = home.appending(path: name)
            do {
                try FileManager.default.moveItem(at: source, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                attempt += 1
            }
        }
    }

    private func staging(_ offer: UUID) -> URL {
        folder.appending(path: RelativePath.privatePrefix + offer.uuidString, directoryHint: .isDirectory)
    }

    private func parts(_ offer: UUID) -> URL { staging(offer).appending(path: "parts", directoryHint: .isDirectory) }
    private func whole(_ offer: UUID) -> URL { staging(offer).appending(path: "files", directoryHint: .isDirectory) }
    private func part(_ offer: UUID, _ index: Int) -> URL { parts(offer).appending(path: "\(index)") }

    private static func size(of url: URL) -> Int64? {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.kind == S_IFREG else { return nil }
        return info.st_size
    }

    /// The mark of files that came from elsewhere: Gatekeeper checks a program with it before the first start.
    private static func quarantine(_ url: URL) throws {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "ShareDocs",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        var url = url
        try url.setResourceValues(values)
    }

    private static func setModified(_ nanoseconds: Int64, of url: URL) throws {
        // Dates before 1970 are negative, their fraction of a second is not.
        let rest = ((nanoseconds % 1_000_000_000) + 1_000_000_000) % 1_000_000_000
        let time = timespec(tv_sec: Int((nanoseconds - rest) / 1_000_000_000), tv_nsec: Int(rest))
        guard utimensat(AT_FDCWD, url.path(percentEncoded: false), [time, time], 0) == 0 else { throw POSIXError.last }
    }
}

/// A file on its way in. What is there from the last time is kept and only the rest is asked for.
final class PartFile: @unchecked Sendable {
    // One request writes to a part, and the session hands it the bytes one after another.
    private let descriptor: Int32
    private let size: Int64
    private var hasher = SHA256()
    private(set) var offset: Int64 = 0

    struct TooLong: Error {}

    fileprivate init(_ url: URL, size: Int64) throws {
        self.size = size
        descriptor = open(url.path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError.last }
        while true {
            var data = Data(count: FileReader.chunk)
            let count = data.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, FileReader.chunk) }
            guard count >= 0 else { throw POSIXError.last }
            guard count > 0 else { break }
            data.count = count
            hasher.update(data: data)
            offset += Int64(count)
        }
        if offset > size { try restart() }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    func write(_ data: Data) throws {
        guard offset + Int64(data.count) <= size else { throw TooLong() }
        var written = 0
        while written < data.count {
            let count = data.withUnsafeBytes { bytes in
                Darwin.write(descriptor, bytes.baseAddress?.advanced(by: written), data.count - written)
            }
            guard count > 0 else { throw POSIXError.last }
            written += count
        }
        hasher.update(data: data)
        offset += Int64(data.count)
    }

    func matches(_ hash: Data) -> Bool {
        offset == size && Data(hasher.finalize()) == hash
    }

    /// Forgets everything that arrived.
    func restart() throws {
        guard ftruncate(descriptor, 0) == 0, lseek(descriptor, 0, SEEK_SET) == 0 else { throw POSIXError.last }
        hasher = SHA256()
        offset = 0
    }
}

extension POSIXError {
    static var last: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
