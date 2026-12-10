import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject private var settingsStore: ServerSettingsStore
    @State private var host = ""
    @State private var port = "8080"
    @State private var isTesting = false
    @State private var errorMessage: String?
    @State private var serverSummary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("BackIssueReader")
                .font(.largeTitle.weight(.semibold))

            VStack(alignment: .leading, spacing: 12) {
                TextField("Server host or IP", text: $host)
                    .textFieldStyle(.roundedBorder)
                TextField("Port", text: $port)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)

                if let errorMessage = errorMessage ?? settingsStore.validationMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let serverSummary {
                    Label(serverSummary, systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                        .font(.callout)
                }
            }

            HStack {
                Button {
                    Task { await connect() }
                } label: {
                    if isTesting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Connect")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isTesting || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !settingsStore.recentServers.isEmpty {
                Divider()
                    .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent Servers")
                        .font(.headline)

                    ForEach(settingsStore.recentServers, id: \.displayAddress) { server in
                        Button {
                            guard !isTesting else { return }
                            host = server.host
                            port = String(server.port)
                            Task { await connect() }
                        } label: {
                            HStack {
                                Image(systemName: "clock.arrow.circlepath")
                                Text(server.displayAddress)
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                    }
                }
            }
            Text("Allow local network access when macOS asks. You can change this in System Settings → Privacy & Security → Local Network.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(width: 440)
    }

    @MainActor
    private func connect() async {
        guard !isTesting else { return }
        guard let portNumber = Int(port), (1...65535).contains(portNumber) else {
            errorMessage = "Enter a valid port."
            return
        }
        isTesting = true
        errorMessage = nil
        serverSummary = nil
        defer { isTesting = false }

        let candidate = ServerSettings(host: host, port: portNumber, requestID: UUID().uuidString)
        do {
            let client = try YACReaderClient(settings: candidate)
            let version = try await client.version().trimmingCharacters(in: .whitespacesAndNewlines)
            let libraries = try await client.libraries()
            serverSummary = "Connected to server \(version.isEmpty ? "unknown version" : version), \(libraries.count) libraries."
            settingsStore.save(host: candidate.host, port: candidate.port)
        } catch {
            errorMessage = error.yacReaderDisplayMessage
        }
    }
}
