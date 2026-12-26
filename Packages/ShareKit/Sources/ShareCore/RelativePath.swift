import Foundation

/// Rules for the paths of a transfer. A path from the other Mac is used only after `isSafe`.
public enum RelativePath {
    /// What ShareDocs itself keeps in its folder wears this prefix.
    public static let privatePrefix = ".sharedocs-"

    /// Whether a path stays inside the folder it is put into.
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 900, !path.utf8.contains(0) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.count <= 255 && !part.hasPrefix(privatePrefix)
        }
    }

    /// Whether a link's target is relative and stays inside the sent item that holds the link.
    public static func isSafe(target: String, ofLinkAt path: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), target.utf8.count <= 900, !target.utf8.contains(0) else {
            return false
        }
        // Folders between the item and the link: "App.app/Contents/link" may go up once and still be inside.
        var depth = path.split(separator: "/").count - 2
        guard depth >= 0 else { return false }
        for part in target.split(separator: "/") where part != "." {
            depth += part == ".." ? -1 : 1
            if depth < 0 { return false }
        }
        return true
    }

    /// The folder a path lies in, or nil at the top.
    public static func parent(of path: String) -> String? {
        path.lastIndex(of: "/").map { String(path[..<$0]) }
    }

    /// The name of the `attempt`-th copy: "Report.pdf", "Report 2.pdf", "Report 3.pdf".
    public static func numbered(_ name: String, attempt: Int, keepsExtension: Bool) -> String {
        guard attempt > 1 else { return name }
        let suffix = (name as NSString).pathExtension
        guard keepsExtension, !suffix.isEmpty else { return "\(name) \(attempt)" }
        return "\((name as NSString).deletingPathExtension) \(attempt).\(suffix)"
    }

    /// A person's name as a folder name.
    public static func folderName(for person: String) -> String {
        var name = String(person.map { "/:\0".contains($0) || $0.isNewline ? "-" : $0 })
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        while name.utf8.count > 200 { name.removeLast() }
        return name.isEmpty ? "Unknown" : name
    }
}
