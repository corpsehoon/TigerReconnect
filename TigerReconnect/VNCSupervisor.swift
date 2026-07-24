import AppKit
import Foundation
import Observation

/// Connection lifecycle for a supervised TigerVNC session.
enum SupervisorState: String, Sendable {
    case stopped
    case connecting
    case connected
    case waitingNetwork
    case waitingVPN
    case waitingServer

    var isWaiting: Bool {
        switch self {
        case .waitingNetwork, .waitingVPN, .waitingServer: true
        default: false
        }
    }
}

/// Supervises TigerVNC: path → server TCP → optional VPN → launch/adopt, with backoff.
@MainActor
@Observable
final class VNCSupervisor {
    private static let quickFailureThreshold: TimeInterval = 8
    private static let lockoutCoolDown: TimeInterval = 20

    private(set) var state: SupervisorState = .stopped
    private(set) var lastError: String?
    private(set) var statusDetail: String = "Idle"
    private(set) var configuration: AppConfiguration

    private let launcher = TigerLauncher()
    private let network = NetworkMonitor()
    private let vpn = VPNMonitor()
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
            transition(to: .stopped, detail: lastError ?? "")
            return
        }

        network.start()
        Task {
            await self.evaluateConnection(manual: true)
            if self.state.isWaiting {
                self.scheduleRetry()
            }
        }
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
        guard configuration.activeServer != nil else { return }

        if launcher.isRunning {
            launcher.terminate(notify: false)
        }
        network.start()
        Task {
            await self.evaluateConnection(manual: true)
            if self.state.isWaiting {
                self.scheduleRetry()
            }
        }
    }

    func updateConfiguration(_ config: AppConfiguration) {
        configuration = config
        configStore.save(config)
        currentBackoff = max(config.retryInterval, 10)

        if state != .stopped {
            network.start()
            if state.isWaiting, config.autoReconnect {
                scheduleRetry()
            }
        }
    }

    func setAutoReconnect(_ enabled: Bool) {
        configuration.autoReconnect = enabled
        configStore.save(configuration)
        AppLogger.supervisor.info("Auto reconnect=\(enabled, privacy: .public)")
        if enabled, state.isWaiting, !userRequestedStop {
            scheduleRetry()
        } else if !enabled {
            cancelRetry()
            if state.isWaiting {
                statusDetail = "Auto reconnect off — use Reconnect Now"
            }
        }
    }

    func setVPNCheckEnabled(_ enabled: Bool) {
        configuration.vpnCheck.enabled = enabled
        configStore.save(configuration)
        AppLogger.vpn.info("VPN check enabled=\(enabled, privacy: .public)")
        if state.isWaiting, configuration.autoReconnect, !userRequestedStop {
            scheduleRetry()
        }
    }

    func quitSupervisor() {
        disconnect()
        removeSleepWakeObservers()
    }

    // MARK: - Evaluation (connection strategy)

    /// Implements: path → server TCP → optional VPN → launch.
    private func evaluateConnection(manual: Bool) async {
        guard !userRequestedStop else { return }
        guard let server = configuration.activeServer else {
            transition(to: .stopped, detail: "No server configured")
            return
        }

        if !manual && !configuration.autoReconnect {
            statusDetail = "Auto reconnect off — use Reconnect Now"
            AppLogger.supervisor.info("Skipping auto evaluate (autoReconnect off)")
            return
        }

        if !network.isPathSatisfied {
            enterWaiting(.waitingNetwork, detail: "Waiting for network…")
            return
        }

        transition(to: .connecting, detail: "Checking server \(server.hostDisplayArgument)…")
        let serverUp = await TCPProbe.isReachable(host: server.host, port: server.tcpPort)
        AppLogger.network.info(
            "Server \(server.host, privacy: .public):\(server.port, privacy: .public) reachable=\(serverUp, privacy: .public)"
        )

        if serverUp {
            await attemptLaunch(server: server)
            return
        }

        if configuration.vpnCheck.enabled {
            let vpnUp = await vpn.isAvailable(config: configuration.vpnCheck)
            if !vpnUp {
                enterWaiting(.waitingVPN, detail: "Waiting for VPN…")
                return
            }
        }

        enterWaiting(.waitingServer, detail: "Waiting for server \(server.hostDisplayArgument)…")
    }

    // MARK: - State transitions

    private func transition(to newState: SupervisorState, detail: String) {
        state = newState
        statusDetail = detail
        AppLogger.supervisor.info("State → \(newState.rawValue, privacy: .public): \(detail, privacy: .public)")
    }

    private func enterWaiting(_ waiting: SupervisorState, detail: String) {
        transition(to: waiting, detail: detail)
    }

    private func attemptLaunch(server: ServerConfig) async {
        transition(to: .connecting, detail: "Connecting to \(server.hostDisplayArgument)…")
        do {
            try await launcher.launchOrAdopt(server: server)
            launchDate = Date()
            sessionHadNetworkFailure = false
            currentBackoff = max(configuration.retryInterval, 10)
            transition(to: .connected, detail: "Connected to \(server.name)")
        } catch {
            lastError = error.localizedDescription
            AppLogger.supervisor.error("Launch failed: \(error.localizedDescription, privacy: .public)")
            applyLockoutBackoff()
            enterWaiting(.waitingServer, detail: error.localizedDescription)
        }
    }

    private func handleProcessTermination(status: Int32) {
        if userRequestedStop {
            transition(to: .stopped, detail: "Stopped")
            return
        }

        if state.isWaiting {
            AppLogger.supervisor.info("TigerVNC exited while waiting (status \(status, privacy: .public))")
            return
        }

        let lived = launchDate.map { Date().timeIntervalSince($0) } ?? 0
        AppLogger.supervisor.warning(
            "Unexpected TigerVNC exit (status \(status, privacy: .public), lived \(Int(lived), privacy: .public)s)"
        )

        if lived < Self.quickFailureThreshold {
            applyLockoutBackoff()
            enterWaiting(.waitingServer, detail: "Connection failed quickly — cooling down")
            scheduleRetry()
            return
        }

        if !sessionHadNetworkFailure && network.isPathSatisfied {
            AppLogger.supervisor.info("Path healthy after long-lived exit → user close")
            userRequestedStop = true
            cancelRetry()
            transition(to: .stopped, detail: "TigerVNC closed by user")
            return
        }

        enterWaiting(.waitingServer, detail: "Connection lost — will reconnect")
        scheduleRetry()
    }

    private func handlePathChanged(_ satisfied: Bool) {
        if userRequestedStop { return }

        if !satisfied {
            switch state {
            case .connected, .connecting:
                handleNetworkLostWhileConnected()
            case .waitingServer, .waitingVPN:
                enterWaiting(.waitingNetwork, detail: "Waiting for network…")
            case .waitingNetwork, .stopped:
                break
            }
            return
        }

        if state.isWaiting, configuration.autoReconnect, retryTask == nil {
            scheduleRetry()
        }
    }

    private func handleNetworkLostWhileConnected() {
        sessionHadNetworkFailure = true
        AppLogger.supervisor.warning("Network path lost — terminating viewer for reconnect")
        launcher.terminate(notify: false)
        currentBackoff = max(configuration.retryInterval, 10)
        enterWaiting(.waitingNetwork, detail: "Network lost — waiting to reconnect")
        scheduleRetry()
    }

    // MARK: - Retry / backoff

    private func scheduleRetry() {
        cancelRetry()
        guard !userRequestedStop else { return }
        guard configuration.autoReconnect else {
            statusDetail = "\(statusDetail) (auto reconnect off)"
            return
        }
        guard configuration.activeServer != nil else { return }

        let interval = currentBackoff
        let base = statusDetail.components(separatedBy: " — retry").first ?? statusDetail
        statusDetail = "\(base) — retry in \(Int(interval))s"
        AppLogger.supervisor.info("Scheduling retry in \(interval, privacy: .public)s")

        retryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.userRequestedStop else { return }

            if !self.network.isPathSatisfied {
                self.enterWaiting(.waitingNetwork, detail: "Waiting for network…")
                self.advanceBackoff()
                self.scheduleRetry()
                return
            }

            await self.evaluateConnection(manual: false)
            guard !Task.isCancelled, !self.userRequestedStop else { return }
            if self.state.isWaiting {
                self.advanceBackoff()
                self.scheduleRetry()
            }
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
                    self.sessionHadNetworkFailure = true
                    self.launcher.terminate(notify: false)
                    self.currentBackoff = max(self.configuration.retryInterval, 10)
                    self.enterWaiting(.waitingNetwork, detail: "Resuming after wake")
                    self.scheduleRetry()
                } else if self.state.isWaiting {
                    self.currentBackoff = max(self.configuration.retryInterval, 10)
                    self.scheduleRetry()
                }
            }
        }
    }

    private func removeSleepWakeObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        if let sleepObserver { workspace.removeObserver(sleepObserver) }
        if let wakeObserver { workspace.removeObserver(wakeObserver) }
        sleepObserver = nil
        wakeObserver = nil
    }
}
