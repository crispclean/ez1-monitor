import AppKit
import Observation
import UserNotifications
import WattCore

/// Looks for a newer WattBar once a day, says so once in a notification, and keeps
/// an "Update" bar in the panel until it's installed.
@MainActor @Observable
final class Updater: NSObject {
    static let automaticKey = "checkForUpdates"
    private static let notifiedKey = "notifiedVersion"

    /// A newer version than this one, when there is one.
    private(set) var available: Release?
    /// After "Check for Updates…" found nothing newer.
    private(set) var upToDate = false
    private(set) var checking = false

    /// Opens the panel, for a click on the notification.
    @ObservationIgnored var onOpen: () -> Void = {}
    @ObservationIgnored private var task: Task<Void, Never>?

    var automatic: Bool {
        get { access(keyPath: \.automatic); return UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true }
        set {
            withMutation(keyPath: \.automatic) { UserDefaults.standard.set(newValue, forKey: Self.automaticKey) }
            if newValue { start() }
        }
    }

    func start() {
        if Notifier.available { UNUserNotificationCenter.current().delegate = self }
        guard task == nil else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))   // not in the way at login
            while !Task.isCancelled {
                guard let self, self.automatic else { break }
                await self.check()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
            self?.task = nil
        }
    }

    /// Ask GitHub; `manual` for the menu item, which also reports "up to date".
    func check(manual: Bool = false) async {
        checking = true
        upToDate = false
        let latest = await Updates.latest()
        checking = false
        guard let latest else { return }
        if Updates.isNewer(latest.version, than: wattBarVersion) {
            available = latest
            if manual || UserDefaults.standard.string(forKey: Self.notifiedKey) != latest.version {
                UserDefaults.standard.set(latest.version, forKey: Self.notifiedKey)
                if !manual {
                    await Notifier.post(id: "update-\(latest.version)", title: "WattBar \(latest.version) is available",
                                        body: Self.summary(of: latest.notes) ?? "Click to see what's new and update.")
                }
            }
        } else {
            available = nil
            if manual {
                upToDate = true
                try? await Task.sleep(for: .seconds(6))
                upToDate = false
            }
        }
    }

    /// The first change in the release notes, without Markdown.
    static func summary(of notes: String) -> String? {
        let line = notes.split(separator: "\n").first { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        return line?.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
    }

    /// Homebrew installs: `brew upgrade` in Terminal, then WattBar opens again. Otherwise
    /// the release page, with the download.
    func update() {
        guard let release = available else { return }
        guard let brew = Updates.homebrew else {
            NSWorkspace.shared.open(release.page)
            return
        }
        let script = """
            #!/bin/zsh
            echo "Updating WattBar to \(release.version)…"
            echo
            # Homebrew refreshes taps at most once a day: on release day it may not
            # know the new version yet.
            \(brew) update --quiet
            if \(brew) upgrade --cask crispclean/wattbar/wattbar; then
              echo
              echo "Done. If macOS says WattBar can't be opened: Done, then System Settings →"
              echo "Privacy & Security → Open Anyway."
              open -a WattBar
            fi
            """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Update WattBar.command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)   // runs in Terminal
        } catch {
            NSWorkspace.shared.open(release.page)
        }
    }
}

extension Updater: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { onOpen() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

/// macOS notifications. Permission is asked the first time there's something to say.
enum Notifier {
    /// Notifications need an app bundle; `swift run` has none.
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func post(id: String, title: String, body: String) async {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
