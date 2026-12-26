import Foundation
import ShareTransfer

/// Sentences put together from data. The app speaks English only.
enum Words {
    private static let locale = Locale(identifier: "en_US")

    /// "Report.pdf", "Report.pdf and 1 more".
    static func items(_ items: [String]) -> String {
        guard let first = items.first else { return "Files" }
        return items.count == 1 ? first : "\(first) and \(items.count - 1) more"
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    static func detail(of transfer: Snapshot.Transfer) -> String {
        let isIncoming = transfer.direction == .incoming
        switch transfer.stage {
        case .asking: return size(transfer.size)
        case .waitingForAnswer: return "Waiting for \(transfer.person) to accept"
        case .waitingForPerson:
            return isIncoming ? "Goes on when \(transfer.person) is online" : "Waits until \(transfer.person) is online"
        case .moving(let done):
            let progress = "\(size(done)) of \(size(transfer.size))"
            return isIncoming ? "From \(transfer.person), \(progress)" : "To \(transfer.person), \(progress)"
        }
    }

    static func text(of notice: Snapshot.Notice) -> String {
        let items = items(notice.items)
        let isIncoming = notice.direction == .incoming
        switch notice.reason {
        case .declined: return "\(notice.person) declined \(items)"
        case .cancelled: return "\(notice.person) cancelled \(items)"
        case .changed(let file):
            return isIncoming
                ? "\(items) was changed or deleted on \(notice.person)'s Mac"
                : "\(file) was changed or deleted. Send it again."
        case .noRoom: return "Not enough free space for \(items)"
        case .damaged: return "\(items) arrived damaged. Ask \(notice.person) to send it again."
        case .failed(let reason): return "\(items): \(reason)"
        }
    }

    static func text(of failure: Snapshot.Meeting.Failure) -> String {
        switch failure {
        case .unreachable: "This Mac does not answer. Check that ShareDocs is open on it."
        case .rejected: "The code was not confirmed."
        case .dishonest: "The connection is not safe. Someone may be interfering."
        case .outdated: "One of the Macs needs a newer version of ShareDocs."
        }
    }

    static func reason(_ error: any Error) -> String {
        switch error as? PackingError {
        case .notFound(let name): "\(name) was not found"
        case .notReadable(let name): "No permission to read \(name)"
        case .tooManyFiles: "Too many files at once. Compress the folder first."
        case .badName: "Some file names cannot be sent. Compress the folder first."
        case nil: error.localizedDescription
        }
    }
}
