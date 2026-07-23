import Darwin
import Foundation

/// Launches and terminates TigerVNC Viewer as an external process.
@MainActor
final class TigerLauncher {
    /// Default install location of TigerVNC Viewer.
    static let defaultAppPath = "/Applications/TigerVNC.app"

    private(set) var process: Process?

    /// Invoked on the main actor when the supervised process exits.
    var onTermination: ((Int32) -> Void)?

    var isRunning: Bool {
        process?.isRunning == true
    }

    var processIdentifier: Int32? {
        guard let process, process.isRunning else { return nil }
        return process.processIdentifier
    }

    /// Launches TigerVNC Viewer with password file and host:port arguments.
    @discardableResult
    func launch(server: ServerConfig, appPath: String = TigerLauncher.defaultAppPath) throws -> Process {
        terminate(notify: false)

        let executable = resolveExecutable(appPath: appPath)
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw LauncherError.appNotFound(appPath)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)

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
        process.arguments = arguments

        // Inherit a quiet stdio; TigerVNC UI still runs normally.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                AppLogger.launcher.info(
                    "TigerVNC terminated pid=\(finished.processIdentifier, privacy: .public) status=\(status, privacy: .public)"
                )
                if self.process === finished {
                    self.process = nil
                }
                self.onTermination?(status)
            }
        }

        AppLogger.launcher.info(
            "Launching \(executable, privacy: .public) \(arguments.joined(separator: " "), privacy: .public)"
        )

        try process.run()
        self.process = process
        return process
    }

    /// Stops TigerVNC. When `notify` is false, the termination handler is cleared first
    /// so intentional Disconnect does not look like an unexpected exit.
    func terminate(notify: Bool = true) {
        guard let process, process.isRunning else {
            self.process = nil
            return
        }

        let pid = process.processIdentifier
        AppLogger.launcher.info("Terminating TigerVNC pid=\(pid, privacy: .public)")

        if !notify {
            process.terminationHandler = nil
        }

        process.terminate()

        // Fallback if the process ignores SIGTERM.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let current = self.process, current.processIdentifier == pid, current.isRunning else {
                return
            }
            AppLogger.launcher.warning("Force-killing TigerVNC pid=\(pid, privacy: .public)")
            kill(pid, SIGKILL)
            self.process = nil
        }

        if !notify {
            self.process = nil
        }
    }

    private func resolveExecutable(appPath: String) -> String {
        if let url = Bundle(path: appPath)?.executableURL {
            return url.path
        }
        return (appPath as NSString).appendingPathComponent("Contents/MacOS/TigerVNC Viewer")
    }
}

enum LauncherError: LocalizedError {
    case appNotFound(String)

    var errorDescription: String? {
        switch self {
        case .appNotFound(let path):
            return "TigerVNC Viewer not found at \(path)."
        }
    }
}
