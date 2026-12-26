import ShareCore
import ShareNet
import ShareTransfer
import SwiftUI

/// The panel under the menu bar icon, as drawn in Figma: docs/design.md.
struct PanelView: View {
    @Environment(AppModel.self) private var model
    @State private var menuItem = FinderMenuItem()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isMisplaced {
                MisplacedView()
            } else if model.isSettingUp {
                WelcomeView()
            } else if let meeting = model.state.meeting {
                MeetingView(meeting: meeting)
            } else if let renaming = model.renaming {
                NameView(renaming: renaming)
            } else if model.isAddingPerson {
                AddPersonView()
            } else {
                main
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear(perform: menuItem.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            menuItem.refresh()
        }
    }

    @ViewBuilder private var main: some View {
        let state = model.state
        HStack {
            Text(verbatim: model.name)
                .font(.headline)
            Spacer(minLength: 12)
            Button {
                model.renaming = .me
            } label: {
                Label(model.personName, systemImage: "pencil")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
            .help("Others see you as \(model.personName). Click to change.")
        }
        if let problem = model.problem {
            Notice(text: problem, dismiss: model.dismissProblem)
        }
        if state.isBlocked { BlockedCard() }
        ForEach(state.notices) { notice in
            Notice(text: Words.text(of: notice)) { model.dismiss(notice: notice.id) }
        }
        ForEach(state.transfers) { transfer in
            if transfer.stage == .asking {
                AskingCard(transfer: transfer)
            } else {
                TransferCard(transfer: transfer)
            }
        }
        if !menuItem.isEnabled, !model.isDemo {
            HStack {
                Text("Finder menu item")
                Spacer()
                Button("Turn On", action: menuItem.openSystemSettings)
            }
            .card()
        }
        if state.people.isEmpty {
            NoPeople(files: model.unaddressed)
        } else {
            PeopleList()
        }
        if !state.history.isEmpty { RecentList() }
        Divider()
        HStack {
            Button("Open Folder") { model.openFolder() }
            Spacer()
            if !model.unaddressed.isEmpty { Button("Cancel", action: model.dropUnaddressed) }
        }
    }
}

// MARK: - Cards

/// "Accept files from Anna?"
private struct AskingCard: View {
    @Environment(AppModel.self) private var model
    let transfer: Snapshot.Transfer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Accept files from \(transfer.person)?")
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(Words.items(transfer.items)), \(Words.size(transfer.size))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(transfer.items.joined(separator: "\n"))
            HStack {
                Spacer()
                Button("Decline") { model.answer(transfer.id, accept: false) }
                Button("Accept") { model.answer(transfer.id, accept: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .card()
    }
}

private struct TransferCard: View {
    @Environment(AppModel.self) private var model
    let transfer: Snapshot.Transfer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: Words.items(transfer.items))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                CloseButton(title: "Cancel") { model.cancel(transfer.id) }
            }
            if case .moving(let done) = transfer.stage {
                ProgressBar(part: transfer.size > 0 ? Double(done) / Double(transfer.size) : 1)
            }
            Text(verbatim: Words.detail(of: transfer))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .card()
    }
}

/// The system's bar turns grey when another app is in front, and the panel is mostly seen just then.
private struct ProgressBar: View {
    let part: Double

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    Capsule()
                        .fill(.blue)
                        .frame(width: space.size.width * min(max(part, 0), 1))
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue(Text(part, format: .percent.precision(.fractionLength(0))))
    }
}

private struct Notice: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            CloseButton(title: "Dismiss", action: dismiss)
        }
        .card()
    }
}

/// Without the permission the Macs do not see each other, and the system does not ask twice.
private struct BlockedCard: View {
    var body: some View {
        HStack {
            Text("Local network is off")
            Spacer()
            Button("Settings…", action: SystemSettings.openLocalNetwork)
        }
        .card()
    }
}

private struct CloseButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: "xmark", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(title)
    }
}

// MARK: - Lists

private struct NoPeople: View {
    @Environment(AppModel.self) private var model
    let files: [URL]

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder.badge.person.crop")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text("No people yet")
                .font(.headline)
                .foregroundStyle(.secondary)
            if !files.isEmpty {
                Text("Add someone to send \(Words.items(files.map(\.lastPathComponent)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Add Person") { model.isAddingPerson = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }
}

/// The people. A click sends files to a person: those already chosen, or those to be chosen now.
private struct PeopleList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Add") { model.isAddingPerson = true }
                    .buttonStyle(.link)
            }
            .font(.subheadline)
            ForEach(model.state.people) { person in
                PersonRow(name: person.name, status: status(of: person), isOnline: person.presence == .online) {
                    if person.presence == .stranger {
                        model.meetAgain(person.id)
                    } else if model.unaddressed.isEmpty {
                        model.chooseFiles(for: person.id)
                    } else {
                        model.send(model.unaddressed, to: person.id)
                    }
                }
                .help(person.ownName.map { "\($0), \(person.device)" } ?? person.device)
                .contextMenu {
                    Button("Send Files…") { model.chooseFiles(for: person.id) }
                    Button("Show Files from \(person.name)") { model.openFolder(of: person.name) }
                    Button("Rename…") { model.renaming = .person(person) }
                    Divider()
                    Button("Forget \(person.name)", role: .destructive) { model.forget(person.id) }
                }
                .dropDestination(for: URL.self) { items, _ in
                    model.send(items.filter(\.isFileURL), to: person.id)
                    return true
                }
            }
        }
    }

    private var title: String {
        model.unaddressed.isEmpty
            ? "People" : "Send \(Words.items(model.unaddressed.map(\.lastPathComponent))) to"
    }

    private func status(of person: Snapshot.Person) -> String {
        switch person.presence {
        case .online: "Online"
        case .offline: "Offline"
        case .stranger: "Connect again"
        case .outdated: "Needs an update"
        }
    }
}

private struct PersonRow: View {
    let name: String
    /// A second line, where the name alone may not say enough.
    var detail: String?
    let status: String
    let isOnline: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: String(name.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.blue, in: .circle)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: name)
                    if let detail {
                        Text(verbatim: detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 8)
                if isOnline {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)
                }
                Text(verbatim: status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
    }
}

private struct RecentList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Recent")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(model.state.history.prefix(4)) { item in
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(item.places)
                } label: {
                    HStack(spacing: 8) {
                        Image(nsImage: icon(of: item))
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(verbatim: Words.items(item.items))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(verbatim: "\(item.direction == .incoming ? "from" : "to") \(item.person)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 3)
                // Sent files lie where they always were; the app does not follow them.
                .allowsHitTesting(!item.places.isEmpty)
            }
        }
    }

    private func icon(of item: HistoryItem) -> NSImage {
        if let place = item.places.first { return NSWorkspace.shared.icon(forFile: place.path(percentEncoded: false)) }
        let suffix = ((item.items.first ?? "") as NSString).pathExtension
        return NSWorkspace.shared.icon(for: .init(filenameExtension: suffix) ?? .data)
    }
}

// MARK: - Names

/// Changes what this person is called on other Macs, or what someone is called on this one.
private struct NameView: View {
    @Environment(AppModel.self) private var model
    let renaming: AppModel.Renaming
    @State private var name = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        Text(title)
            .font(.headline)
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(save)
            Text(note)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            model.needsKeyboard()
            name = current
            isFocused = true
        }
        Divider()
        HStack {
            Button("Cancel") { model.renaming = nil }
            Spacer()
            Button("Save", action: save)
                .buttonStyle(.borderedProminent)
        }
    }

    private var current: String {
        switch renaming {
        case .me: model.personName
        case .person(let person): person.name
        }
    }

    private var title: String {
        switch renaming {
        case .me: "Your Name"
        case .person(let person): "Rename \(person.name)"
        }
    }

    private var placeholder: String {
        switch renaming {
        case .me: NSFullUserName()
        case .person(let person): person.ownName ?? person.name
        }
    }

    private var note: String {
        switch renaming {
        case .me: "Other people see it, also those who already know you."
        case .person: "Only you see it. Leave it empty to use their own name."
        }
    }

    private func save() {
        switch renaming {
        case .me: model.setName(name)
        case .person(let person): model.rename(person.id, to: name)
        }
        model.renaming = nil
    }
}

// MARK: - Meeting

private struct AddPersonView: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""

    var body: some View {
        Text("Add Person")
            .font(.headline)
        if model.state.isBlocked { BlockedCard() }
        VStack(alignment: .leading, spacing: 2) {
            Text("Nearby")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if model.state.nearby.isEmpty {
                Text("Open ShareDocs on the other Mac")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(model.state.nearby) { mac in
                PersonRow(
                    name: mac.name ?? mac.device, detail: mac.name == nil ? nil : mac.device, status: "Connect",
                    isOnline: false
                ) { model.meet(mac) }
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("By address")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                TextField("192.168.1.5", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(connect)
                Button("Connect", action: connect)
                    .disabled(Address(text) == nil)
            }
            .onAppear(perform: model.needsKeyboard)
            if let address = model.state.address {
                Text("This Mac: \(address.description)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        Divider()
        Button("Back") { model.isAddingPerson = false }
    }

    private func connect() {
        guard let address = Address(text) else { return }
        model.meet(at: address)
    }
}

/// The same six digits on both screens.
private struct MeetingView: View {
    @Environment(AppModel.self) private var model
    let meeting: Snapshot.Meeting

    var body: some View {
        Text(verbatim: model.name)
            .font(.headline)
        VStack(spacing: 10) {
            VStack(spacing: 2) {
                Text(verbatim: meeting.name)
                    .font(.headline)
                if meeting.name != meeting.device {
                    Text(verbatim: meeting.device)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            switch meeting.stage {
            case .connecting:
                ProgressView()
                    .controlSize(.small)
            case .code(let code):
                digits(code)
                Text("Same code on the other Mac?")
                    .foregroundStyle(.secondary)
            case .waiting(let code):
                digits(code)
                Text("Confirm on the other Mac too")
                    .foregroundStyle(.secondary)
            case .failed(let failure):
                Text(verbatim: Words.text(of: failure))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        Divider()
        HStack {
            switch meeting.stage {
            case .code:
                Button("No") { model.confirmCode(false) }
                Spacer()
                Button("Yes") { model.confirmCode(true) }
                    .buttonStyle(.borderedProminent)
            case .connecting, .waiting: Button("Cancel", action: model.endMeeting)
            case .failed: Button("Close", action: model.endMeeting)
            }
        }
    }

    private func digits(_ code: String) -> some View {
        Text(verbatim: "\(code.prefix(3)) \(code.suffix(3))")
            .font(.system(size: 34, weight: .medium))
            .monospacedDigit()
            .textSelection(.enabled)
    }
}

extension View {
    /// A quiet rounded background for what stands out in the panel.
    fileprivate func card() -> some View {
        padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: .rect(cornerRadius: 8))
    }
}
