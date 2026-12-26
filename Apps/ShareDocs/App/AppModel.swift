import AppKit
import Observation
import ShareCore
import ShareNet
import ShareTransfer
import os

/// What the interface shows and what a person can do in it. The work itself is done by the `Hub`.
@MainActor @Observable
final class AppModel {
    enum Renaming: Equatable {
        case me
        case person(Snapshot.Person)
    }

    private static let log = Logger(subsystem: "inco.sharedocs", category: "app")

    let name = AppModel.displayName
    let folder: URL
    private(set) var state = Snapshot()
    /// Files that wait for the person to choose whom to send them to.
    private(set) var unaddressed: [URL] = []
    /// Why files could not be offered, or why the app does not work at all.
    private(set) var problem: String?
    /// A transfer has just finished.
    private(set) var isDone = false
    var isAddingPerson = false
    /// Whose name is being changed.
    var renaming: Renaming?
    /// What this person is called on other Macs.
    private(set) var personName = AppModel.storedName
    /// The first start: the person is told what the app needs before the system asks.
    private(set) var isSettingUp = false
    private(set) var isNetworkStarted = false
    let isMisplaced = AppLocation.isTemporary
    let login = LoginItem()
    let notifications = Notifications()

    /// Something needs an answer now: the panel opens by itself.
    @ObservationIgnored var needsAttention: () -> Void = {}
    /// There is something to type: the panel needs the keyboard, which it does not take when it opens by itself.
    @ObservationIgnored var needsKeyboard: () -> Void = {}
    /// Everything was answered: a panel that opened by itself may close.
    @ObservationIgnored var isAnswered: () -> Void = {}
    @ObservationIgnored private static let setUpKey = "isSetUp"
    @ObservationIgnored private static let nameKey = "personName"

    @ObservationIgnored private var hub: Hub?
    /// Files sent from Finder before the people are known: Finder may start the app for them.
    @ObservationIgnored private var early: [(items: [URL], person: PeerID?)] = []
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private let group = AppModel.info("SDGroup")
    @ObservationIgnored private var doneTimer: Task<Void, Never>?
    @ObservationIgnored private var wakefulness: (any NSObjectProtocol)?

    init() {
        folder = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: name + Self.profile, directoryHint: .isDirectory)
    }

    func launch() {
        // Without this the system slows down an app that has no windows, and connections with it.
        _ = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Waiting for other Macs")
        #if DEBUG
            if let demo = DebugTools.demo {
                state = demo
                isSettingUp = DebugTools.showsWelcome
                isAddingPerson = !demo.nearby.isEmpty
                renaming = DebugTools.renames ? .me : nil
                Task {
                    if let file = DebugTools.shot {
                        try await DebugTools.shoot(self, to: file)
                        exit(0)
                    }
                    try await Task.sleep(for: .milliseconds(500))
                    needsAttention()
                }
                return
            }
        #endif
        isSettingUp = !UserDefaults.standard.bool(forKey: Self.setUpKey) && !isUnattended
        if isMisplaced || isSettingUp {
            Task {
                // The icon needs a moment to find its place in the menu bar.
                try await Task.sleep(for: .milliseconds(500))
                needsAttention()
            }
        } else {
            startNetwork()
        }
        guard !isMisplaced else { return }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.act { await $0.reconnect() } }
        }
        RequestSignal.observe(group: group) { [weak self] in self?.takeRequests() }
        takeRequests()
        #if DEBUG
            DebugTools.run(self)
        #endif
    }

    /// Opens the app to the network. The first time, the system asks for the permission here.
    func startNetwork() {
        guard !isNetworkStarted, !isMisplaced else { return }
        isNetworkStarted = true
        do {
            let hub = try Hub(
                identity: KeychainKey(service: Self.identifier + Self.profile).identity(), configuration: configuration)
            self.hub = hub
            Task {
                for await state in hub.snapshots { show(state) }
            }
            Task {
                do {
                    try await hub.run()
                } catch {
                    fail(error)
                }
            }
        } catch {
            fail(error)
        }
    }

    func finishSetUp(opensAtLogin: Bool) {
        UserDefaults.standard.set(true, forKey: Self.setUpKey)
        login.set(opensAtLogin)
        isSettingUp = false
        startNetwork()
    }

    private var configuration: Hub.Configuration {
        let support = URL.applicationSupportDirectory.appending(path: Self.identifier + Self.profile)
        let device = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        var configuration = Hub.Configuration(
            name: personName, device: device, folder: folder, support: support)
        #if DEBUG
            DebugTools.adjust(&configuration)
        #endif
        return configuration
    }

    // MARK: - What the person does

    /// Offers files to a person, or asks whom they are for.
    func send(_ items: [URL], to person: PeerID? = nil) {
        guard !items.isEmpty else { return }
        guard isReady else {
            early.append((items, person))
            if isSettingUp || isMisplaced { needsAttention() }
            return
        }
        problem = nil
        let person = person ?? (state.people.count == 1 ? state.people.first?.id : nil)
        guard let person, state.people.contains(where: { $0.id == person }) else {
            unaddressed = items
            return needsAttention()
        }
        unaddressed = []
        Task {
            do {
                try await hub?.send(items, to: person)
            } catch {
                Self.log.error("offering files failed: \(error, privacy: .public)")
                problem = Words.reason(error)
                needsAttention()
            }
        }
    }

    func chooseFiles(for person: PeerID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Send"
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        send(panel.urls, to: person)
    }

    func dropUnaddressed() { unaddressed = [] }
    func dismissProblem() { problem = nil }
    func answer(_ id: UUID, accept: Bool) {
        if accept, !isUnattended { Task { await notifications.ask() } }
        act { await $0.answer(id, accept: accept) }
    }
    func cancel(_ id: UUID) { act { await $0.cancel(id) } }
    func dismiss(notice id: UUID) { act { await $0.dismiss(notice: id) } }
    func meet(_ mac: Nearby) { act { await $0.meet(mac) } }
    func meet(at address: Address) { act { await $0.meet(at: address) } }
    func meetAgain(_ id: PeerID) { act { await $0.meetAgain(id) } }
    func confirmCode(_ matches: Bool) { act { await $0.confirmCode(matches) } }
    func endMeeting() { act { await $0.endMeeting() } }
    func forget(_ id: PeerID) { act { await $0.forget(id) } }

    /// Changes the name others see. An empty one brings back the name of the user account.
    func setName(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(name.isEmpty ? nil : name, forKey: Self.nameKey)
        personName = Self.storedName
        let new = personName
        act { await $0.introduce(as: new) }
    }

    func rename(_ id: PeerID, to name: String) { act { await $0.rename(id, to: name) } }

    #if DEBUG
        /// Changes the name for this start only, without touching the settings.
        func introduceForTest(as name: String) {
            personName = name
            act { await $0.introduce(as: name) }
        }
    #endif

    private static var storedName: String {
        #if DEBUG
            if let name = DebugTools.name { return name }
        #endif
        let name = UserDefaults.standard.string(forKey: nameKey) ?? NSFullUserName()
        return name.isEmpty ? NSUserName() : name
    }

    /// The files received from a person, or the whole folder when there are none yet.
    func openFolder(of person: String? = nil) {
        let place = person.map { folder.appending(path: RelativePath.folderName(for: $0)) }
        let isThere = place.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false
        NSWorkspace.shared.open(isThere ? place ?? folder : folder)
    }

    private func act(_ action: @escaping @Sendable (Hub) async -> Void) {
        guard let hub else { return }
        Task { await action(hub) }
    }

    // MARK: - What happened

    private func show(_ new: Snapshot) {
        let old = state
        let isFirst = !isReady
        state = new
        isReady = true

        if new.people != old.people || isFirst {
            // The menu of the Finder extension shows the same people.
            let people = new.people.map { MenuPerson(id: $0.id, name: $0.name) }
            do {
                try RequestBox(group: group)?.publish(people)
            } catch {
                Self.log.error("publishing the people failed: \(error, privacy: .public)")
            }
            if new.people.count > old.people.count { isAddingPerson = false }
        }
        let known = Set(old.history.map(\.id))
        let fresh = new.history.filter { !known.contains($0.id) }
        // The first picture brings the history of earlier days.
        if !fresh.isEmpty, !isFirst {
            flashDone()
            for item in fresh where item.direction == .incoming { notifications.received(item) }
        }
        let asked = Set(old.questions)
        if new.questions.contains(where: { !asked.contains($0) }) || new.notices.count > old.notices.count {
            needsAttention()
        } else if new.isCalm, !old.isCalm, !isSettingUp, problem == nil, unaddressed.isEmpty {
            isAnswered()
        }
        stayAwake(new.isMoving)

        for request in early { send(request.items, to: request.person) }
        early = []
    }

    private func flashDone() {
        isDone = true
        doneTimer?.cancel()
        doneTimer = Task {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isDone = false
        }
    }

    /// The Mac does not fall asleep by itself in the middle of a transfer.
    private func stayAwake(_ isNeeded: Bool) {
        if isNeeded, wakefulness == nil {
            wakefulness = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Transferring files")
        } else if !isNeeded, let activity = wakefulness {
            ProcessInfo.processInfo.endActivity(activity)
            wakefulness = nil
        }
    }

    private func takeRequests() {
        do {
            guard let box = RequestBox(group: group) else { throw CocoaError(.fileNoSuchFile) }
            for request in try box.take() {
                send(request.urls, to: request.person)
            }
        } catch {
            Self.log.error("reading the requests failed: \(error, privacy: .public)")
        }
    }

    private func fail(_ error: any Error) {
        Self.log.error("starting failed: \(error, privacy: .public)")
        problem = "ShareDocs could not start: \(error.localizedDescription)"
        needsAttention()
    }

    // MARK: - Which copy of the app this is

    private static let identifier = Bundle.main.bundleIdentifier ?? "inco.sharedocs.app"

    /// Lets several debug copies run side by side, each with its own key, people and folder.
    private static var profile: String {
        #if DEBUG
            DebugTools.profile
        #else
            ""
        #endif
    }

    /// The debug copy has a name of its own, except in pictures.
    private static var displayName: String {
        #if DEBUG
            if DebugTools.isDemo { return "ShareDocs" }
        #endif
        return info("SDFolderName")
    }

    /// Invented data for pictures.
    var isDemo: Bool {
        #if DEBUG
            DebugTools.isDemo
        #else
            false
        #endif
    }

    /// Nobody is there to answer the system's questions.
    private var isUnattended: Bool {
        #if DEBUG
            DebugTools.isAutomatic
        #else
            false
        #endif
    }

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
}

extension Snapshot {
    /// What waits for an answer: offered files and codes to compare.
    fileprivate var questions: [String] {
        var questions = transfers.filter { $0.stage == .asking }.map(\.id.uuidString)
        if case .code(let code) = meeting?.stage { questions.append(code) }
        return questions
    }

    var isMoving: Bool {
        transfers.contains { if case .moving = $0.stage { true } else { false } }
    }

    /// Nothing waits for the person.
    fileprivate var isCalm: Bool { questions.isEmpty && notices.isEmpty && meeting == nil }
}
