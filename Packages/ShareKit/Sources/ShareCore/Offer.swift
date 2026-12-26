import Foundation

/// One file, folder or link of a transfer.
public struct OfferedFile: Codable, Sendable, Hashable {
    public enum Kind: Codable, Sendable, Hashable {
        case file(size: Int64, executable: Bool)
        case folder
        /// A symbolic link inside a sent folder: bundles with frameworks do not work without them.
        case link(target: String)
    }

    /// Begins with the name of the item the person chose: "Photos/2026/a.jpg".
    public var path: String
    public var kind: Kind
    /// Nanoseconds since 1970.
    public var modified: Int64

    public init(path: String, kind: Kind, modified: Int64) {
        self.path = path
        self.kind = kind
        self.modified = modified
    }

    public var size: Int64 {
        if case .file(let size, _) = kind { size } else { 0 }
    }
}

/// What one person wants to send to another: a list, without a byte of the files themselves.
public struct Offer: Codable, Sendable, Hashable, Identifiable {
    public static let maxFiles = 200_000

    public let id: UUID
    public var files: [OfferedFile]

    public init(id: UUID = UUID(), files: [OfferedFile]) {
        self.id = id
        self.files = files
    }

    public var size: Int64 { files.reduce(0) { $0 + $1.size } }

    /// The files and folders the person chose, without what lies inside the folders.
    public var items: [String] { files.lazy.map(\.path).filter { !$0.contains("/") } }

    /// Whether the list can be carried out without leaving its folder. Checked by both sides: by the sender for a
    /// clear message, by the receiver because it comes from outside.
    public var isSound: Bool {
        guard !files.isEmpty, files.count <= Self.maxFiles else { return false }
        var folders: Set<String> = []
        var seen: Set<String> = []
        var total: Int64 = 0
        for file in files {
            // The usual Mac disk takes "a" and "A" for one name, and so does this.
            let key = file.path.precomposedStringWithCanonicalMapping.lowercased()
            guard RelativePath.isSafe(file.path), seen.insert(key).inserted else { return false }
            // The parent comes first and is a folder, not a link that leads elsewhere.
            if let parent = RelativePath.parent(of: file.path), !folders.contains(parent) { return false }
            switch file.kind {
            case .folder: folders.insert(file.path)
            case .link(let target):
                guard RelativePath.isSafe(target: target, ofLinkAt: file.path) else { return false }
            case .file(let size, _):
                let (sum, overflow) = total.addingReportingOverflow(size)
                guard size >= 0, !overflow else { return false }
                total = sum
            }
        }
        return true
    }
}
