import Foundation
import Network

/// Watches general network path availability via `NWPathMonitor`.
///
/// Intentionally does **not** open TCP connections to the VNC port.
/// Bare connect-and-drop probes look like failed handshakes to many VNC
/// servers and trigger “Too many security failures” lockouts.
@MainActor
final class NetworkMonitor {
    typealias PathHandler = (Bool) -> Void

    private var pathMonitor: NWPathMonitor?
    private var pathQueue = DispatchQueue(label: "com.tigervnc.TigerReconnect.path")

    private(set) var isPathSatisfied = false

    var onPathChanged: PathHandler?

    func start() {
        stop()

        let monitor = NWPathMonitor()
        pathMonitor = monitor

        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let satisfied = path.status == .satisfied
                let changed = self.isPathSatisfied != satisfied
                self.isPathSatisfied = satisfied
                AppLogger.network.info(
                    "Path update: \(String(describing: path.status), privacy: .public) satisfied=\(satisfied, privacy: .public)"
                )
                if changed {
                    self.onPathChanged?(satisfied)
                }
            }
        }

        monitor.start(queue: pathQueue)
        AppLogger.network.info("Started path monitor (no VNC TCP probes)")
    }

    func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil
        isPathSatisfied = false
    }
}
