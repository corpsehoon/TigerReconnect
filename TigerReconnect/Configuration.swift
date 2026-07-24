import Foundation

/// A single VNC server endpoint managed by TigerReconnect.
struct ServerConfig: Codable, Identifiable, Equatable, Hashable {
    var id: UUID
    var name: String
    var host: String
    /// Absolute TCP port (e.g. 5901 for display :1, or 6101).
    var port: Int
    var passwordFile: String

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, display, passwordFile
    }

    init(
        id: UUID = UUID(),
        name: String = "Office",
        host: String = "192.168.0.131",
        port: Int = 5101,
        passwordFile: String = "~/.vnc/passwd"
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.passwordFile = passwordFile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Server"
        host = try container.decode(String.self, forKey: .host)
        if let port = try container.decodeIfPresent(Int.self, forKey: .port) {
            self.port = port
        } else if let display = try container.decodeIfPresent(Int.self, forKey: .display) {
            self.port = 5900 + display
        } else {
            self.port = 5901
        }
        passwordFile = try container.decodeIfPresent(String.self, forKey: .passwordFile)
            ?? "~/.vnc/passwd"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(passwordFile, forKey: .passwordFile)
    }

    var tcpPort: UInt16 {
        UInt16(clamping: port)
    }

    /// TigerVNC treats values > 99 as an absolute TCP port.
    var hostDisplayArgument: String {
        "\(host):\(port)"
    }

    var expandedPasswordFile: String {
        NSString(string: passwordFile).expandingTildeInPath
    }
}

/// Optional VPN reachability probe target.
struct VPNCheckConfig: Codable, Equatable {
    var enabled: Bool
    var host: String
    var port: Int

    init(enabled: Bool = false, host: String = "10.20.30.1", port: Int = 443) {
        self.enabled = enabled
        self.host = host
        self.port = port
    }
}

/// Persistent application configuration stored as JSON.
struct AppConfiguration: Codable, Equatable {
    var servers: [ServerConfig]
    var retryInterval: TimeInterval
    var useBackoff: Bool
    var maxRetryInterval: TimeInterval
    var activeServerIndex: Int
    var autoReconnect: Bool
    var vpnCheck: VPNCheckConfig

    enum CodingKeys: String, CodingKey {
        case servers, retryInterval, useBackoff, maxRetryInterval
        case activeServerIndex, autoReconnect, vpnCheck
    }

    init(
        servers: [ServerConfig] = [ServerConfig()],
        retryInterval: TimeInterval = 15,
        useBackoff: Bool = true,
        maxRetryInterval: TimeInterval = 60,
        activeServerIndex: Int = 0,
        autoReconnect: Bool = true,
        vpnCheck: VPNCheckConfig = VPNCheckConfig()
    ) {
        self.servers = servers
        self.retryInterval = retryInterval
        self.useBackoff = useBackoff
        self.maxRetryInterval = maxRetryInterval
        self.activeServerIndex = activeServerIndex
        self.autoReconnect = autoReconnect
        self.vpnCheck = vpnCheck
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        servers = try container.decode([ServerConfig].self, forKey: .servers)
        retryInterval = try container.decodeIfPresent(TimeInterval.self, forKey: .retryInterval) ?? 15
        useBackoff = try container.decodeIfPresent(Bool.self, forKey: .useBackoff) ?? true
        maxRetryInterval = try container.decodeIfPresent(TimeInterval.self, forKey: .maxRetryInterval) ?? 60
        activeServerIndex = try container.decodeIfPresent(Int.self, forKey: .activeServerIndex) ?? 0
        autoReconnect = try container.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        vpnCheck = try container.decodeIfPresent(VPNCheckConfig.self, forKey: .vpnCheck) ?? VPNCheckConfig()
    }

    var activeServer: ServerConfig? {
        guard !servers.isEmpty else { return nil }
        let index = min(max(activeServerIndex, 0), servers.count - 1)
        return servers[index]
    }
}

/// Loads and saves `AppConfiguration` under Application Support.
@MainActor
final class ConfigurationStore {
    static let shared = ConfigurationStore()

    private let fileName = "config.json"
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private let decoder = JSONDecoder()

    private var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let directory = support.appendingPathComponent("TigerReconnect", isDirectory: true)
        return directory.appendingPathComponent(fileName)
    }

    func load() -> AppConfiguration {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaults = AppConfiguration()
            save(defaults)
            AppLogger.config.info("Created default configuration at \(url.path, privacy: .public)")
            return defaults
        }

        do {
            let data = try Data(contentsOf: url)
            let config = try decoder.decode(AppConfiguration.self, from: data)
            AppLogger.config.info("Loaded configuration (\(config.servers.count, privacy: .public) server(s))")
            return config
        } catch {
            AppLogger.config.error("Failed to load configuration: \(error.localizedDescription, privacy: .public)")
            return AppConfiguration()
        }
    }

    func save(_ configuration: AppConfiguration) {
        let url = fileURL
        let directory = url.deletingLastPathComponent()

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(configuration)
            try data.write(to: url, options: [.atomic])
            AppLogger.config.info("Saved configuration to \(url.path, privacy: .public)")
        } catch {
            AppLogger.config.error("Failed to save configuration: \(error.localizedDescription, privacy: .public)")
        }
    }
}
