import SwiftUI

/// Preferences window for servers, reconnect timing, and VPN check.
struct PreferencesView: View {
    @Bindable var supervisor: VNCSupervisor
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AppConfiguration
    @State private var selectedServerID: ServerConfig.ID?

    init(supervisor: VNCSupervisor) {
        self.supervisor = supervisor
        _draft = State(initialValue: supervisor.configuration)
        _selectedServerID = State(initialValue: supervisor.configuration.activeServer?.id)
    }

    var body: some View {
        Form {
            Section("Servers") {
                List(selection: $selectedServerID) {
                    ForEach($draft.servers) { $server in
                        TextField("Name", text: $server.name)
                            .tag(server.id)
                    }
                    .onDelete(perform: deleteServers)
                }
                .frame(minHeight: 80)

                HStack {
                    Button("Add Server") {
                        let server = ServerConfig(name: "Server \(draft.servers.count + 1)")
                        draft.servers.append(server)
                        selectedServerID = server.id
                    }
                    Button("Remove", role: .destructive) {
                        removeSelected()
                    }
                    .disabled(draft.servers.count <= 1 || selectedServerID == nil)
                }

                if let binding = selectedServerBinding {
                    serverEditor(binding)
                }
            }

            Section("Active Server") {
                Picker("Connect to", selection: activeServerIndexBinding) {
                    ForEach(Array(draft.servers.enumerated()), id: \.element.id) { index, server in
                        Text(server.name).tag(index)
                    }
                }
            }

            Section("Reconnect") {
                Toggle("Auto reconnect", isOn: $draft.autoReconnect)
                Stepper(value: $draft.retryInterval, in: 10...120, step: 5) {
                    Text("Retry interval: \(Int(draft.retryInterval))s")
                }
                Toggle("Exponential backoff", isOn: $draft.useBackoff)
                Stepper(value: $draft.maxRetryInterval, in: 30...300, step: 10) {
                    Text("Max interval: \(Int(draft.maxRetryInterval))s")
                }
                .disabled(!draft.useBackoff)
            }

            Section("VPN Check") {
                Toggle("Enable VPN check", isOn: $draft.vpnCheck.enabled)
                TextField("VPN host", text: $draft.vpnCheck.host)
                    .disabled(!draft.vpnCheck.enabled)
                TextField("VPN port", value: $draft.vpnCheck.port, format: .number)
                    .disabled(!draft.vpnCheck.enabled)
                    .help("TCP endpoint that is reachable only when VPN is up")
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 480, height: 580)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    supervisor.updateConfiguration(draft)
                    dismiss()
                }
                .disabled(draft.servers.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func serverEditor(_ server: Binding<ServerConfig>) -> some View {
        TextField("Host", text: server.host)
        TextField("Port", value: server.port, format: .number)
            .help("TCP port (e.g. 5901 for display :1, or 6101)")
        TextField("Password file", text: server.passwordFile)
            .help("Path to a TigerVNC password file (e.g. ~/.vnc/passwd)")
    }

    private var selectedServerBinding: Binding<ServerConfig>? {
        guard let id = selectedServerID,
              let index = draft.servers.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        return $draft.servers[index]
    }

    private var activeServerIndexBinding: Binding<Int> {
        Binding(
            get: { min(draft.activeServerIndex, max(draft.servers.count - 1, 0)) },
            set: { draft.activeServerIndex = $0 }
        )
    }

    private func deleteServers(at offsets: IndexSet) {
        guard draft.servers.count > offsets.count else { return }
        draft.servers.remove(atOffsets: offsets)
        selectedServerID = draft.servers.first?.id
        draft.activeServerIndex = min(draft.activeServerIndex, draft.servers.count - 1)
    }

    private func removeSelected() {
        guard let id = selectedServerID,
              let index = draft.servers.firstIndex(where: { $0.id == id }),
              draft.servers.count > 1 else { return }
        draft.servers.remove(at: index)
        selectedServerID = draft.servers.first?.id
        draft.activeServerIndex = min(draft.activeServerIndex, draft.servers.count - 1)
    }
}
