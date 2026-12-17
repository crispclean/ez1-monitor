import Foundation

/// The background logger: `wattbar log`, run by launchd while you're logged in.
public enum LoggerService {
    public static let label = "local.wattbar.logger"
    static let domain = "gui/\(getuid())"

    public static var plist: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    public static var logFile: URL { Paths.dataDirectory.appendingPathComponent("logger.log") }

    /// The installed command, for starting the logger from the app: inside the app
    /// itself, where install.sh puts it, or Homebrew's bin (Apple silicon, then Intel).
    public static var installedCommand: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [bundledCommand, "\(home)/.local/bin/wattbar", "/opt/homebrew/bin/wattbar", "/usr/local/bin/wattbar"]
            .compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The command inside WattBar.app (release builds), which moves with the app.
    static var bundledCommand: String? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wattbar").path
    }

    /// A path for launchd that survives upgrades: Homebrew keeps each version in its own
    /// Cellar folder, so a command found there is started through Homebrew's bin instead.
    public static func stablePath(of executable: String) -> String {
        let resolved = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        guard let cellar = resolved.range(of: "/Cellar/") else { return resolved }
        let bin = resolved[..<cellar.lowerBound] + "/bin/" + URL(fileURLWithPath: resolved).lastPathComponent
        return FileManager.default.isExecutableFile(atPath: String(bin)) ? String(bin) : resolved
    }

    /// Written when you stop recording, so the logger isn't brought back unasked.
    static var stoppedMarker: URL { Paths.dataDirectory.appendingPathComponent("recording-stopped") }

    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: plist.path) }
    public static var isRunning: Bool { launchctl("print", "\(domain)/\(label)") == 0 }

    /// Install (or reinstall) the logger, running `program log -i interval`.
    /// Returns whether it replaced ez1-monitor's Python logger.
    @discardableResult
    public static func install(program: String, interval: Int = 60) throws -> Bool {
        let fm = FileManager.default
        try fm.createDirectory(at: Paths.dataDirectory, withIntermediateDirectories: true)
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key><string>\(label)</string>
              <key>ProgramArguments</key>
              <array><string>\(program)</string><string>log</string><string>-i</string><string>\(interval)</string></array>
              <key>RunAtLoad</key><true/>
              <key>KeepAlive</key><true/>
              <key>ProcessType</key><string>Background</string>
              <key>StandardOutPath</key><string>\(logFile.path)</string>
              <key>StandardErrorPath</key><string>\(logFile.path)</string>
            </dict>
            </plist>
            """
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try xml.write(to: plist, atomically: true, encoding: .utf8)
        try? fm.removeItem(at: stoppedMarker)
        launchctl("bootout", "\(domain)/\(label)")
        guard launchctl("bootstrap", domain, plist.path) == 0 else {
            throw DeviceError("launchctl could not start the logger")
        }
        let old = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/local.ez1.logger.plist")
        guard fm.fileExists(atPath: old.path) else { return false }
        launchctl("bootout", "\(domain)/local.ez1.logger")
        try? fm.removeItem(at: old)
        return true
    }

    public static func uninstall() {
        launchctl("bootout", "\(domain)/\(label)")
        try? FileManager.default.removeItem(at: plist)
        FileManager.default.createFile(atPath: stoppedMarker.path, contents: nil)
    }

    /// Brings the logger back when something other than WattBar removed it: Homebrew
    /// unloads it on every `brew upgrade`. Only if it recorded before (there is
    /// history) and you didn't stop it yourself. Returns whether it was restored.
    @discardableResult
    public static func restoreIfRemoved() -> Bool {
        let fm = FileManager.default
        guard !isInstalled, fm.fileExists(atPath: Paths.database.path),
              !fm.fileExists(atPath: stoppedMarker.path),
              let command = installedCommand else { return false }
        return (try? install(program: stablePath(of: command))) != nil
    }

    /// After the device list changes, so the logger records the new set.
    @discardableResult
    public static func restartIfInstalled() -> Bool {
        guard isInstalled else { return false }
        launchctl("kickstart", "-k", "\(domain)/\(label)")
        return true
    }

    @discardableResult
    static func launchctl(_ args: String...) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
