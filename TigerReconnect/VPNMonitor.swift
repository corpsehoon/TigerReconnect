import Foundation

/// Optional VPN availability via TCP to a VPN-only endpoint (not interface names).
@MainActor
final class VPNMonitor {
    func isAvailable(config: VPNCheckConfig) async -> Bool {
        guard config.enabled else { return true }
        let port = UInt16(clamping: config.port)
        let ok = await TCPProbe.isReachable(host: config.host, port: port)
        AppLogger.vpn.info(
            "VPN probe \(config.host, privacy: .public):\(config.port, privacy: .public) reachable=\(ok, privacy: .public)"
        )
        return ok
    }
}
