import Foundation

struct ServerSettings: Codable, Hashable, Sendable {
    var host: String
    var port: Int
    var requestID: String

    var normalizedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayAddress: String { "\(normalizedHost):\(port)" }

    var baseURL: URL? {
        guard !normalizedHost.isEmpty, (1...65535).contains(port) else { return nil }
        let address = normalizedHost.contains("://") ? normalizedHost : "http://\(normalizedHost)"
        guard let parsed = URLComponents(string: address),
              let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parsed.host, !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }),
              parsed.user == nil, parsed.password == nil,
              parsed.path.isEmpty || parsed.path == "/",
              parsed.query == nil, parsed.fragment == nil,
              parsed.port == nil || parsed.port == port else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        return components.url
    }
}

@MainActor
final class ServerSettingsStore: ObservableObject {
    @Published private(set) var settings: ServerSettings?
    @Published private(set) var recentServers: [ServerSettings]
    @Published private(set) var validationMessage: String?

    private let defaults: UserDefaults
    private let key = "serverSettings"
    private let recentKey = "recentServers"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: key)
        let decoded = saved.flatMap { try? JSONDecoder().decode(ServerSettings.self, from: $0) }
        settings = decoded.flatMap { $0.baseURL == nil ? nil : $0 }
        if saved != nil, decoded?.baseURL == nil {
            validationMessage = "The saved server address is invalid. Enter the host and port again."
        }
        recentServers = (defaults.data(forKey: recentKey).flatMap {
            try? JSONDecoder().decode([ServerSettings].self, from: $0)
        } ?? []).filter { $0.baseURL != nil }
    }

    func save(host: String, port: Int) {
        let newSettings = ServerSettings(host: host, port: port, requestID: settings?.requestID ?? UUID().uuidString)
        guard newSettings.baseURL != nil else {
            validationMessage = "Enter a valid HTTP or HTTPS server host and port."
            return
        }
        validationMessage = nil
        settings = newSettings
        recentServers.removeAll { $0.baseURL == newSettings.baseURL }
        recentServers.insert(newSettings, at: 0)
        recentServers = Array(recentServers.prefix(6))
        if let encoded = try? JSONEncoder().encode(newSettings) {
            defaults.set(encoded, forKey: key)
        }
        if let encoded = try? JSONEncoder().encode(recentServers) {
            defaults.set(encoded, forKey: recentKey)
        }
    }

    func clear() {
        settings = nil
        validationMessage = nil
        defaults.removeObject(forKey: key)
    }
}
