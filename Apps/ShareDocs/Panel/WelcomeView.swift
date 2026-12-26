import SwiftUI

/// The first start: what the app needs and why, before the system asks. Every step may be skipped.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var menuItem = FinderMenuItem()
    @State private var notifications = Notifications.Permission.notAsked
    @State private var opensAtLogin = true
    @State private var name = ""

    var body: some View {
        Text("Welcome to ShareDocs")
            .font(.headline)
        VStack(alignment: .leading, spacing: 6) {
            Text("Your name")
            TextField(NSFullUserName(), text: $name)
                .textFieldStyle(.roundedBorder)
            Text("Other people see it. You can change it later.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            name = model.personName
            model.needsKeyboard()
        }
        VStack(alignment: .leading, spacing: 14) {
            Step(symbol: "network", title: "Local network", reason: "Finds other Macs and sends files") {
                if model.state.isNetworkReady {
                    Done()
                } else if model.state.isBlocked {
                    Button("Settings…", action: SystemSettings.openLocalNetwork)
                } else {
                    Button("Allow") {
                        // From here on the name is seen in the network.
                        model.setName(name)
                        model.startNetwork()
                    }
                    .disabled(model.isNetworkStarted)
                }
            }
            Step(
                symbol: "contextualmenu.and.cursorarrow", title: "Finder menu",
                reason: "Sends files by right-click"
            ) {
                if menuItem.isEnabled { Done() } else { Button("Turn On", action: menuItem.openSystemSettings) }
            }
            Step(symbol: "bell", title: "Notifications", reason: "Tell you when files arrive") {
                switch notifications {
                case .allowed: Done()
                case .denied: Button("Settings…", action: SystemSettings.openNotifications)
                case .notAsked:
                    Button("Allow") {
                        Task {
                            await model.notifications.ask()
                            notifications = await model.notifications.permission
                        }
                    }
                }
            }
            Step(symbol: "power", title: "Open at login", reason: "Others can always reach you") {
                Toggle("Open at login", isOn: $opensAtLogin)
                    .toggleStyle(PanelSwitch())
            }
        }
        .task {
            // The person comes back from System Settings: nothing tells the app what they changed there.
            while !Task.isCancelled {
                menuItem.refresh()
                notifications = await model.notifications.permission
                try? await Task.sleep(for: .seconds(1))
            }
        }
        Divider()
        HStack {
            Spacer()
            Button("Continue") {
                model.setName(name)
                model.finishSetUp(opensAtLogin: opensAtLogin)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

/// Shown instead of everything else when the app runs from its disk image.
struct MisplacedView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.right.to.line.square")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text("Move ShareDocs to Applications")
                .font(.headline)
            Text("Quit it, drag it to the Applications folder and open it there.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        Divider()
        HStack {
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderedProminent)
        }
    }
}

private struct Step<Action: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    let reason: LocalizedStringKey
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(.blue)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            action
        }
    }
}

/// The system's switch turns grey when another app is in front, and then "on" looks like "off".
private struct PanelSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { configuration.isOn.toggle() }
        } label: {
            Capsule()
                .fill(configuration.isOn ? AnyShapeStyle(.blue) : AnyShapeStyle(.tertiary))
                .frame(width: 34, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(radius: 0.5, y: 0.5)
                        .padding(2)
                }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

private struct Done: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .accessibilityLabel("Done")
    }
}
