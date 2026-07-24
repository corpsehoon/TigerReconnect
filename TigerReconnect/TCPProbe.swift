import Foundation
import Network

/// One-shot TCP connect probe using `NWConnection`.
///
/// Used sparingly (reconnect evaluation only). Do not heartbeat VNC ports —
/// connect-and-drop can trigger server “Too many security failures” lockouts.
enum TCPProbe {
    static func isReachable(host: String, port: UInt16, timeout: TimeInterval = 3) async -> Bool {
        guard !host.isEmpty, port > 0 else { return false }

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )
        let connection = NWConnection(to: endpoint, using: .tcp)

        let reachable = await waitForReady(connection, timeout: timeout)
        connection.cancel()
        return reachable
    }

    private static func waitForReady(_ connection: NWConnection, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            var resumed = false
            let finish: (Bool) -> Void = { value in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: value)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: .global(qos: .utility))

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                finish(false)
                connection.cancel()
            }
        }
    }
}
