import AppKit
import Foundation
import Observation

/// High-level connection lifecycle for a supervised TigerVNC session.
enum SupervisorState: String, Sendable {
    case stopped
    case connecting
    case connected
    case waiting
}

/// Supervises TigerVNC Viewer: launch, drop detection, and auto-reconnect.
///
/// Reconnects sparingly: no VNC-port TCP probes (those cause server lockouts),
/// and exponential backoff after drops / quick auth failures.
///
/// Use **Disconnect** / **Quit TigerReconnect** to stop. Closing TigerVNC while
/// the network path is still up is treated as an intentional stop.
@MainActor
@Observable
final class VNCSupervisor {
    /// Exits faster than this after launch are treated as auth/lockout failures.
    private static let quickFailureThreshold: TimeInterval = 8
    /// Extra cool-down so VNC “Too many security failures” can clear.
    private static let lockoutCoolDown: TimeInterval = 20

    private(set) var state: SupervisorState = .stopped
    private(set) var lastError: String?
    private(set) var statusDetail: String = "Idle"
    private(set) var configuration: AppConfiguration

    private let launcher = TigerLauncher()
    private let network = NetworkMonitor()
    private let configStore: ConfigurationStore

    private var retryTask: Task<Void, Never>?
    private var currentBackoff: TimeInterval = 15
    private var userRequestedStop = false
    private var sessionHadNetworkFailure = false
    private var launchDate: Date?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    init(store: ConfigurationStore = .shared) {
        self.configStore = store
        self.configuration = store.load()
        self.currentBackoff = max(configuration.retryInterval, 10)

        launcher.onTermination = { [weak self] status in
            self?.handleProcessTermination(status: status)
        }

        network.onPathChanged = { [weak self] satisfied in
            self?.handlePathChanged(satisfied)
        }

        registerSleepWakeObservers()
    }

    // MARK: - Public API

    func connect() {
        userRequestedStop = false
        sessionHadNetworkFailure = false
        lastError = nil
        guard configuration.activeServer != nil else {
            lastError = "No server configured."
            state = .stopped
            statusDetail = lastError ?? ""
            return
        }

        network.start()
        guard let server = configuration.activeServer else { return }
        attemptLaunch(server: server)
    }

    func disconnect() {
        userRequestedStop = true
        cancelRetry()
        network.stop()
        launcher.terminate(notify: false)
        transition(to: .stopped, detail: "Disconnected")
        AppLogger.supervisor.info("User disconnected")
    }

    func reconnectNow() {
        userRequestedStop = false
        sessionHadNetworkFailure = false
        cancelRetry()
        lastError = nil
        guard let server = configuration.activeServer else { return }

        if launcher.isRunning {
            launcher.terminate(notify: false)
        }
        network.start()
        attemptLaunch(server: server)
    }

    func updateConfiguration(_ config: AppConfiguration) {
        configuration = config
        configStore.save(config)
        currentBackoff = max(config.retryInterval, 10)

        if state != .stopped {
            network.start()
            if state == .waiting {
                scheduleRetry()
            }
        }
    }

    func quitSupervisor() {
        disconnect()
        removeSleepWakeObservers()
    }

    // MARK: - State transitions

    private func transition(to newState: SupervisorState, detail: String) {
        state = newState
        statusDetail = detail
        AppLogger.supervisor.info("State → \(newState.rawValue, privacy: .public): \(detail, privacy: .public)")
    }

    private func attemptLaunch(server: ServerConfig) {
        transition(to: .connecting, detail: "Connecting to \(server.hostDisplayArgument)…")
        do {
            try launcher.launch(server: server)
            launchDate = Date()
            // Reset backoff only after a successful *stable* session; keep current until then.
            sessionHadNetworkFailure = false
            transition(to: .connected, detail: "Connected to \(server.name)")
        } catch {
            lastError = error.localizedDescription
            AppLogger.supervisor.error("Launch failed: \(error.localizedDescription, privacy: .public)")
            applyLockoutBackoff()
            enterWaiting(reason: error.localizedDescription)
        }
    }

    private func handleProcessTermination(status: Int32) {
        if userRequestedStop {
            transition(to: .stopped, detail: "Stopped")
            return
        }

        if state == .waiting {
            AppLogger.supervisor.info("TigerVNC exited while waiting (status \(status, privacy: .public))")
            return
        }

        let lived = launchDate.map { Date().timeIntervalSince($0) } ?? 0
        AppLogger.supervisor.warning(
            "Unexpected TigerVNC exit (status \(status, privacy: .public), lived \(Int(lived), privacy: .public)s)"
        )

        // Auth lockout / bad password: viewer dies almost immediately.
        if lived < Self.quickFailureThreshold {
            applyLockoutBackoff()
            enterWaiting(reason: "Connection failed quickly — cooling down before retry")
            return
        }

        // Path still up and no prior network loss → user closed the viewer.
        if !sessionHadNetworkFailure && network.isPathSatisfied {
            AppLogger.supervisor.info("Path healthy after long-lived exit → treating as user close")
            userRequestedStop = true
            cancelRetry()
            transition(to: .stopped, detail: "TigerVNC closed by user")
            return
        }

        enterWaiting(reason: "Connection lost — will reconnect")
    }

    private func handlePathChanged(_ satisfied: Bool) {
        if userRequestedStop { return }

        if !satisfied {
            switch state {
            case .connected, .connecting:
                handleNetworkLostWhileConnected()
            case .waiting, .stopped:
                break
            }
            return
        }

        // Path restored: do not launch immediately — let backoff timer fire
        // so we do not hammer the VNC server.
        if state == .waiting, retryTask == nil {
            scheduleRetry()
        }
    }

    private func handleNetworkLostWhileConnected() {
        sessionHadNetworkFailure = true
        AppLogger.supervisor.warning("Network path lost — terminating viewer for reconnect")
        launcher.terminate(notify: false)
        currentBackoff = max(configuration.retryInterval, 10)
        enterWaiting(reason: "Network lost — waiting to reconnect")
    }

    private func enterWaiting(reason: String) {
        transition(to: .waiting, detail: reason)
        scheduleRetry()
    }

    // MARK: - Retry / backoff

    private func scheduleRetry() {
        cancelRetry()
        guard !userRequestedStop else { return }
        guard let server = configuration.activeServer else { return }

        let interval = currentBackoff
        statusDetail = "Waiting — retry in \(Int(interval))s"
        AppLogger.supervisor.info("Scheduling retry in \(interval, privacy: .public)s")

        retryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.userRequestedStop else { return }

            // Wait for a usable path; do not TCP-probe the VNC port.
            if !self.network.isPathSatisfied {
                AppLogger.supervisor.info("Path still down — extending wait")
                self.advanceBackoff()
                self.scheduleRetry()
                return
            }

            self.attemptLaunch(server: server)
        }
    }

    private func applyLockoutBackoff() {
        currentBackoff = max(currentBackoff, Self.lockoutCoolDown)
        advanceBackoff()
        AppLogger.supervisor.info("Applied lockout cool-down → \(self.currentBackoff, privacy: .public)s")
    }

    private func advanceBackoff() {
        guard configuration.useBackoff else {
            currentBackoff = max(configuration.retryInterval, 10)
            return
        }
        let maxInterval = max(configuration.maxRetryInterval, 60)
        currentBackoff = min(max(currentBackoff, 10) * 2, maxInterval)
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    // MARK: - Sleep / wake

    private func registerSleepWakeObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        sleepObserver = workspace.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                AppLogger.supervisor.info("System will sleep")
                self?.cancelRetry()
            }
        }
        wakeObserver = workspace.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                AppLogger.supervisor.info("System did wake")
                guard !self.userRequestedStop else { return }

                if self.state == .connected {
                    // Give the interface time to settle, then assume session may be dead.
                    self.sessionHadNetworkFailure = true
                    self.launcher.terminate(notify: false)
                    self.currentBackoff = max(self.configuration.retryInterval, 10)
                    self.enterWaiting(reason: "Resuming after wake")
                } else if self.state == .waiting {
                    self.currentBackoff = max(self.configuration.retryInterval, 10)
                    self.scheduleRetry()
                }
            }
        }
    }

    private func removeSleepWakeObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        if let sleepObserver {
            workspace.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            workspace.removeObserver(wakeObserver)
        }
        sleepObserver = nil
        wakeObserver = nil
    }
}
