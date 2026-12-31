import AppKit
import Foundation

struct ShellResult {
    let status: Int32
    let output: String
}

@discardableResult
func runProcess(_ path: String, _ arguments: [String]) -> ShellResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return ShellResult(status: -1, output: error.localizedDescription)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    return ShellResult(status: process.terminationStatus, output: text)
}

enum SupportPaths {
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DynamicEnabler", isDirectory: true)
    }
    static var logsDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs", isDirectory: true)
    }
    static var appLog: URL { logsDirectory.appendingPathComponent("dynamic_island_app.log") }
    static var autostartLog: URL { logsDirectory.appendingPathComponent("dynamic_island_autostart.log") }
    static var stateFile: URL { supportDirectory.appendingPathComponent("state.json") }
    static var launchAgent: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("local.dynamic-island.autostart.plist")
    }
    static var installedApp: URL { supportDirectory.appendingPathComponent("DynamicEnabler.app", isDirectory: true) }
}

enum Log {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func write(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        let url = SupportPaths.appLog
        try? FileManager.default.createDirectory(at: SupportPaths.logsDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
    }
}

enum SIPStatus {
    private static let cachedDescription: String = compute()

    static func describe() -> String {
        cachedDescription
    }

    private static func compute() -> String {
        let result = runProcess("/usr/bin/csrutil", ["status"])
        let lowered = result.output.lowercased()
        let lines = lowered.split(separator: "\n").map(String.init)
        let mainLine = lines.first(where: { $0.contains("system integrity protection status") }) ?? lowered
        let debugLine = lines.first(where: { $0.contains("debugging restrictions") }) ?? ""
        if mainLine.contains("disabled") {
            return "已关闭"
        }
        if debugLine.contains("disabled") {
            return "已开启（调试限制已解除）"
        }
        if mainLine.contains("enabled") {
            return "已开启"
        }
        return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : "未知"
    }

    static var isFullyEnabled: Bool {
        cachedDescription == "已开启"
    }
}

enum StateFile {
    static func write(model: IslandModel, specs: [CGDirectDisplayID: WindowSpec]? = nil, pid: Int32 = getpid()) {
        var screens: [[String: Any]] = []
        for s in model.screenInfos {
            var item: [String: Any] = [
                "id": s.id,
                "x": s.frame.minX,
                "y": s.frame.minY,
                "width": s.frame.width,
                "height": s.frame.height,
                "menuBarHeight": s.menuBarHeight,
                "isMain": s.isMain,
                "hasNotch": s.hasNotch
            ]
            if let nw = s.notchWidth { item["notchWidth"] = nw }
            item["notchHeight"] = s.notchHeight
            screens.append(item)
        }
        var windows: [[String: Any]] = []
        let effectiveSpecs = specs ?? model.specs
        for spec in effectiveSpecs.values {
            windows.append([
                "screenID": spec.screenID,
                "presentation": String(describing: spec.presentation),
                "expandedKind": spec.expandedKind?.rawValue ?? "",
                "x": spec.frame.minX,
                "y": spec.frame.minY,
                "width": spec.frame.width,
                "height": spec.frame.height,
                "layout": String(describing: spec.effectiveLayout)
            ])
        }
        let payload: [String: Any] = [
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
            "pid": Int(pid),
            "sip": SIPStatus.describe(),
            "layout": model.layout.rawValue,
            "displays": model.displaysMode.rawValue,
            "enabled": model.enabled,
            "expanded": model.isExpanded,
            "expandedKind": model.expandedKind.rawValue,
            "presentation": String(describing: model.presentation),
            "compactKind": model.compactKind?.rawValue ?? "",
            "transientKind": model.activeTransient()?.expandedKind.rawValue ?? "",
            "brightness": model.brightness,
            "brightnessAvailable": model.brightnessAvailable,
            "hasMedia": model.media.hasInfo,
            "mediaPlaying": model.media.isPlaying,
            "mediaTitle": model.media.title,
            "mediaArtworkID": model.media.artworkID,
            "mediaHasArtwork": model.media.artwork != nil,
            "mediaElapsed": model.media.elapsed,
            "mediaDuration": model.media.duration,
            "mediaRate": model.media.rate,
            "lyricsStatus": model.lyricsStatus.rawValue,
            "lyricsCount": model.lyrics.count,
            "lyricCurrent": {
                let index = model.currentLyricIndex(at: model.media.elapsed)
                return index >= 0 ? model.lyrics[index].text : ""
            }(),
            "timerActive": model.timer.isActive,
            "volume": model.volume,
            "muted": model.muted,
            "batteryLevel": model.battery.level,
            "batteryCharging": model.battery.isCharging,
            "batteryPluggedIn": model.battery.isPluggedIn,
            "batteryCharged": model.battery.isCharged,
            "projectionActive": model.projectionActive,
            "notificationAccess": model.notificationPermission.rawValue,
            "accessibilityAccess": model.accessibilityAccess.rawValue,
            "notificationCount": model.notifications.count,
            "notificationApp": model.notifications.first?.appName ?? "",
            "notificationTitle": model.notifications.first?.title ?? "",
            "updatePhase": String(describing: model.update.phase),
            "updateCurrent": model.update.currentVersion,
            "updateLatest": model.update.latestVersion,
            "updateProgress": model.update.progress,
            "updateDownloadedPath": model.update.downloadedPath ?? "",
            "screens": screens,
            "windows": windows
        ]
        do {
            try FileManager.default.createDirectory(at: SupportPaths.supportDirectory, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: SupportPaths.stateFile, options: .atomic)
        } catch {
            // 状态文件仅用于诊断，写入失败不影响运行
        }
    }

    static func markStopped() {
        guard let data = try? Data(contentsOf: SupportPaths.stateFile),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        object["running"] = false
        object["pid"] = 0
        object["presentation"] = "hidden"
        object["windows"] = []
        object["updatedAt"] = ISO8601DateFormatter().string(from: Date())
        if let out = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: SupportPaths.stateFile, options: .atomic)
        }
    }
}

func openFullDiskAccessSettings() -> Bool {
    let targets = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    ]
    for target in targets {
        let result = runProcess("/usr/bin/open", [target])
        if result.status == 0 { return true }
    }
    return false
}

func openAccessibilitySettings() -> Bool {
    let targets = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    ]
    for target in targets {
        let result = runProcess("/usr/bin/open", [target])
        if result.status == 0 { return true }
    }
    return false
}

func revealInstalledApp() {
    let fm = FileManager.default
    let current = Bundle.main.bundleURL.standardizedFileURL
    if current.path.hasPrefix("/Applications/") || !current.path.contains("/build/") {
        runProcess("/usr/bin/open", ["-R", current.path])
    } else if fm.fileExists(atPath: SupportPaths.installedApp.path) {
        runProcess("/usr/bin/open", ["-R", SupportPaths.installedApp.path])
    } else if fm.fileExists(atPath: SupportPaths.supportDirectory.path) {
        runProcess("/usr/bin/open", [SupportPaths.supportDirectory.path])
    }
}

enum Settings {
    static let suiteName = "local.dynamic-island.enabler.prefs"
    static let defaults = UserDefaults(suiteName: suiteName) ?? UserDefaults.standard

    static var layout: IslandLayout {
        get { IslandLayout(rawValue: defaults.string(forKey: "layout") ?? "") ?? .notch }
        set { defaults.set(newValue.rawValue, forKey: "layout"); defaults.synchronize() }
    }

    static var displays: DisplaysMode {
        get { DisplaysMode(rawValue: defaults.string(forKey: "displays") ?? "") ?? .main }
        set { defaults.set(newValue.rawValue, forKey: "displays"); defaults.synchronize() }
    }
}

enum LoginItem {
    static let label = "local.dynamic-island.autostart"

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: SupportPaths.launchAgent.path)
    }

    static func ensureInstalled() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: SupportPaths.supportDirectory, withIntermediateDirectories: true)
        let source = Bundle.main.bundleURL.standardizedFileURL
        let dest = SupportPaths.installedApp.standardizedFileURL
        if source.path == dest.path {
            return dest
        }
        // 应用已放在“应用程序”文件夹时直接使用原位应用，避免产生第二份副本导致权限混乱
        if source.path.hasPrefix("/Applications/") || source.path.hasPrefix(NSHomeDirectory() + "/Applications/") {
            return source
        }
        let srcExec = source.appendingPathComponent("Contents/MacOS/DynamicEnabler")
        let dstExec = dest.appendingPathComponent("Contents/MacOS/DynamicEnabler")
        if fm.fileExists(atPath: dstExec.path),
           let srcDate = try? fm.attributesOfItem(atPath: srcExec.path)[.modificationDate] as? Date,
           let dstDate = try? fm.attributesOfItem(atPath: dstExec.path)[.modificationDate] as? Date,
           srcDate <= dstDate {
            return dest
        }
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: source, to: dest)
        return dest
    }

    static func enable() throws {
        let app = try ensureInstalled()
        let executable = app.appendingPathComponent("Contents/MacOS/DynamicEnabler")
        let fm = FileManager.default
        try fm.createDirectory(at: SupportPaths.launchAgent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: SupportPaths.logsDirectory, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable.path, "--agent"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "StandardOutPath": SupportPaths.autostartLog.path,
            "StandardErrorPath": SupportPaths.autostartLog.path
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: SupportPaths.launchAgent, options: .atomic)
    }

    static func disable() {
        runProcess("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: SupportPaths.launchAgent)
    }
}
