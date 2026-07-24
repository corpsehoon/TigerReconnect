import AppKit
import Darwin
import Foundation

/// Launches / terminates TigerVNC Viewer via NSWorkspace (so the UI actually appears).
@MainActor
final class TigerLauncher {
    static let defaultAppPath = "/Applications/TigerVNC.app"
    static let bundleIdentifier = "com.tigervnc.tigervnc"

    private(set) var supervisedPID: pid_t?
    private var terminateObserver: NSObjectProtocol?

    /// Invoked on the main actor when the supervised Viewer exits.
    var onTermination: ((Int32) -> Void)?

    var isRunning: Bool {
        guard let supervisedPID else { return false }
        if let app = NSRunningApplication(processIdentifier: supervisedPID), !app.isTerminated {
            return true
        }
        return kill(supervisedPID, 0) == 0
    }

    var processIdentifier: Int32? {
        isRunning ? supervisedPID : nil
    }

    /// Opens TigerVNC.app with server arguments and brings it to the front.
    func launchOrAdopt(server: ServerConfig, appPath: String = TigerLauncher.defaultAppPath) async throws {
        let appURL = URL(fileURLWithPath: appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw LauncherError.appNotFound(appPath)
        }

        // Already supervising a live Viewer — activate instead of spawning another.
        if let pid = supervisedPID,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            AppLogger.launcher.info("Activated supervised TigerVNC pid=\(pid, privacy: .public)")
            return
        }

        // Quit stray instances so we never report Connected by adopting a dead/hidden process.
        await quitAllTigerVNCInstances()

        var arguments: [String] = []
        let passwordPath = server.expandedPasswordFile
        if FileManager.default.fileExists(atPath: passwordPath) {
            arguments += ["-passwd", passwordPath]
        } else {
            AppLogger.launcher.warning(
                "Password file missing at \(passwordPath, privacy: .public); launching without -passwd"
            )
        }
        arguments.append(server.hostDisplayArgument)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.activates = true
        configuration.allowsRunningApplicationSubstitution = false

        AppLogger.launcher.info(
            "Opening \(appPath, privacy: .public) \(arguments.joined(separator: " "), privacy: .public)"
        )

        let app: NSRunningApplication
        do {
            app = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        } catch {
            AppLogger.launcher.error("NSWorkspace open failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }

        supervisedPID = app.processIdentifier
        watchApplication(pid: app.processIdentifier)
        app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        AppLogger.launcher.info("TigerVNC running pid=\(app.processIdentifier, privacy: .public)")
    }

    func terminate(notify: Bool = true) {
        guard let pid = supervisedPID else {
            Task { await quitAllTigerVNCInstances() }
            return
        }

        AppLogger.launcher.info("Terminating TigerVNC pid=\(pid, privacy: .public)")
        if !notify {
            clearObserver()
            supervisedPID = nil
        }

        if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            app.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if let still = NSRunningApplication(processIdentifier: pid), !still.isTerminated {
                    AppLogger.launcher.warning("Force-killing TigerVNC pid=\(pid, privacy: .public)")
                    still.forceTerminate()
                }
            }
        } else {
            kill(pid, SIGTERM)
        }

        if !notify {
            supervisedPID = nil
        }
    }

    // MARK: - Private

    private func quitAllTigerVNCInstances() async {
        let apps = NSWorkspace.shared.runningApplications.filter { isTigerVNC($0) }
        for app in apps {
            AppLogger.launcher.info("Quitting existing TigerVNC pid=\(app.processIdentifier, privacy: .public)")
            app.terminate()
        }
        guard !apps.isEmpty else {
            clearObserver()
            supervisedPID = nil
            return
        }

        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            let still = NSWorkspace.shared.runningApplications.contains { isTigerVNC($0) && !$0.isTerminated }
            if !still { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        for app in NSWorkspace.shared.runningApplications where isTigerVNC(app) && !app.isTerminated {
            app.forceTerminate()
        }
        clearObserver()
        supervisedPID = nil
    }

    private func isTigerVNC(_ app: NSRunningApplication) -> Bool {
        if app.bundleIdentifier == Self.bundleIdentifier { return true }
        if let path = app.bundleURL?.path, path == Self.defaultAppPath { return true }
        return false
    }

    private func watchApplication(pid: pid_t) {
        clearObserver()
        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard
                let terminated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                terminated.processIdentifier == pid
            else { return }

            Task { @MainActor in
                guard let self else { return }
                AppLogger.launcher.info("TigerVNC terminated pid=\(pid, privacy: .public)")
                self.clearObserver()
                if self.supervisedPID == pid {
                    self.supervisedPID = nil
                }
                self.onTermination?(0)
            }
        }
    }

    private func clearObserver() {
        if let terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminateObserver)
        }
        terminateObserver = nil
    }
}

enum LauncherError: LocalizedError {
    case appNotFound(String)

    var errorDescription: String? {
        switch self {
        case .appNotFound(let path):
            return "TigerVNC not found at \(path)."
        }
    }
}
