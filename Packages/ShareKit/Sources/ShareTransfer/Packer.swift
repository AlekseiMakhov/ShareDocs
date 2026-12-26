import Darwin
import Foundation
import ShareCore

/// Where a sent item lies on this Mac. Nothing is copied: the file is read from its place when the other person has
/// accepted it, and the bookmark finds it even if it was renamed or moved by then.
struct Source: Codable, Sendable {
    /// The name in the offer.
    var name: String
    var path: String
    var bookmark: Data?

    var url: URL {
        if let bookmark {
            var isStale = false
            let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
            if let url = try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale) {
                return url
            }
        }
        return URL(filePath: path)
    }
}

public enum PackingError: Error, Equatable {
    case notFound(String)
    case notReadable(String)
    case tooManyFiles
    /// Names that another Mac could not write down.
    case badName
}

/// Turns the chosen files and folders into an offer.
enum Packer {
    static func pack(_ urls: [URL]) throws -> (offer: Offer, sources: [Source]) {
        var files: [OfferedFile] = []
        var sources: [Source] = []
        var taken: Set<String> = []
        for chosen in urls {
            // A link to a file means the file: the link itself is worth nothing on another Mac.
            let url = chosen.resolvingSymlinksInPath()
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0 else {
                throw errno == ENOENT
                    ? PackingError.notFound(chosen.lastPathComponent) : .notReadable(chosen.lastPathComponent)
            }
            // Files of one name from different folders may be chosen together.
            var name = chosen.lastPathComponent
            var attempt = 1
            while !taken.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                attempt += 1
                name = RelativePath.numbered(
                    chosen.lastPathComponent, attempt: attempt, keepsExtension: info.kind != S_IFDIR)
            }
            sources.append(
                Source(name: name, path: url.path(percentEncoded: false), bookmark: try? url.bookmarkData()))
            try add(url.path(percentEncoded: false), as: name, info, to: &files)
        }
        let offer = Offer(files: files)
        guard files.count <= Offer.maxFiles else { throw PackingError.tooManyFiles }
        guard offer.isSound else { throw PackingError.badName }
        return (offer, sources)
    }

    private static func add(_ path: String, as name: String, _ info: stat, to files: inout [OfferedFile]) throws {
        guard files.count <= Offer.maxFiles else { throw PackingError.tooManyFiles }
        switch info.kind {
        case S_IFREG:
            let kind = OfferedFile.Kind.file(size: info.st_size, executable: info.st_mode & S_IXUSR != 0)
            files.append(OfferedFile(path: name, kind: kind, modified: info.modified))
        case S_IFLNK:
            // Links that lead out of the sent folder are left out: they would point at nothing.
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path),
                RelativePath.isSafe(target: target, ofLinkAt: name)
            else { return }
            files.append(OfferedFile(path: name, kind: .link(target: target), modified: info.modified))
        case S_IFDIR:
            files.append(OfferedFile(path: name, kind: .folder, modified: info.modified))
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: path) else {
                throw PackingError.notReadable((path as NSString).lastPathComponent)
            }
            for child in children.sorted() where child != ".DS_Store" {
                var info = stat()
                guard lstat("\(path)/\(child)", &info) == 0 else { continue }
                try add("\(path)/\(child)", as: "\(name)/\(child)", info, to: &files)
            }
        default: break  // Sockets and pipes are not files to send.
        }
    }
}

extension stat {
    var kind: mode_t { st_mode & S_IFMT }

    /// Nanoseconds since 1970.
    var modified: Int64 { Int64(st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st_mtimespec.tv_nsec) }
}
