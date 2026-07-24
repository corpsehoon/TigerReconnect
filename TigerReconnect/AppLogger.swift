import Foundation
import OSLog

/// Centralized logging for TigerReconnect.
enum AppLogger {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.tigervnc.TigerReconnect"

    static let app = Logger(subsystem: subsystem, category: "App")
    static let supervisor = Logger(subsystem: subsystem, category: "Supervisor")
    static let launcher = Logger(subsystem: subsystem, category: "Launcher")
    static let network = Logger(subsystem: subsystem, category: "Network")
    static let vpn = Logger(subsystem: subsystem, category: "VPN")
    static let config = Logger(subsystem: subsystem, category: "Config")
}
