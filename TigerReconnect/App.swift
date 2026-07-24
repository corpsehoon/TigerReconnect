import AppKit
import SwiftUI

@main
struct TigerReconnectApp: App {
    @State private var supervisor = VNCSupervisor()

    var body: some Scene {
        WindowGroup("TigerReconnect", id: "preferences") {
            PreferencesView(supervisor: supervisor)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 480, height: 580)

        MenuBarExtra {
            MenuBarContent(supervisor: supervisor)
        } label: {
            MenuBarLabel(supervisor: supervisor)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MenuBarLabel: View {
    @Bindable var supervisor: VNCSupervisor

    var body: some View {
        Text(emoji)
            .accessibilityLabel(Text(accessibilityTitle))
    }

    private var emoji: String {
        switch supervisor.state {
        case .connected:
            return "🟢"
        case .connecting, .waitingNetwork, .waitingVPN, .waitingServer:
            return "🟡"
        case .stopped:
            return "🔴"
        }
    }

    private var accessibilityTitle: String {
        switch supervisor.state {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .waitingNetwork: "Waiting Network"
        case .waitingVPN: "Waiting VPN"
        case .waitingServer: "Waiting Server"
        case .stopped: "Stopped"
        }
    }
}

private struct MenuBarContent: View {
    @Bindable var supervisor: VNCSupervisor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusTitle)
        Text(supervisor.statusDetail)
            .font(.caption)

        Divider()

        if supervisor.state == .stopped {
            Button("Connect") {
                supervisor.connect()
            }
            .keyboardShortcut("c")
        } else {
            Button("Reconnect Now") {
                supervisor.reconnectNow()
            }
            .keyboardShortcut("r")
        }

        Button("Disconnect") {
            supervisor.disconnect()
        }
        .disabled(supervisor.state == .stopped)
        .keyboardShortcut("d")

        Divider()

        Toggle(
            "Auto Reconnect",
            isOn: Binding(
                get: { supervisor.configuration.autoReconnect },
                set: { supervisor.setAutoReconnect($0) }
            )
        )

        Toggle(
            "Enable VPN Check",
            isOn: Binding(
                get: { supervisor.configuration.vpnCheck.enabled },
                set: { supervisor.setVPNCheckEnabled($0) }
            )
        )

        Divider()

        Button("Preferences…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "preferences")
        }
        .keyboardShortcut(",")

        Divider()

        Button("Quit TigerReconnect") {
            supervisor.quitSupervisor()
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var statusTitle: String {
        switch supervisor.state {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .waitingNetwork: "Waiting Network"
        case .waitingVPN: "Waiting VPN"
        case .waitingServer: "Waiting Server"
        case .stopped: "Stopped"
        }
    }
}
