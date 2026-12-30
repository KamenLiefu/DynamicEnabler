import AppKit
import ApplicationServices
import Foundation

/// 通过辅助功能（Accessibility）直接读取系统通知横幅。
/// macOS 通知中心会在横幅出现约 5 秒后才把记录写入数据库，
/// 因此实时同步需要直接读取横幅内容，数据库只作为无权限时的回退与内容校验。
final class NotificationBannerMonitor {
    var onNotification: ((NotificationItem) -> Void)?
    var onAccessChanged: ((Bool) -> Void)?

    private struct BannerData {
        let id: String
        let title: String
        let subtitle: String
        let body: String
        let description: String
    }

    private struct ResolvedApp {
        let bundleIdentifier: String
        let name: String
        let icon: NSImage?
    }

    private let queue = DispatchQueue(label: "local.dynamic-island.banner-ax", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var lastTrusted: Bool?
    private var ncPID: pid_t = 0
    private var axApp: AXUIElement?
    private var seenBanners: [String: Date] = [:]
    private var historyBannerIDs = Set<String>()
    private var appCache: [String: ResolvedApp] = [:]

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            source.schedule(deadline: .now(), repeating: 0.08, leeway: .milliseconds(10))
            source.setEventHandler { [weak self] in self?.poll() }
            self.timer = source
            source.resume()
        }
    }

    /// 将数据库里已存在的通知 UUID 作为历史记录，避免通知中心历史列表被当成新消息
    func seedExistingBannerIDs(_ ids: [String]) {
        queue.async { [weak self] in
            guard let self else { return }
            for id in ids {
                let normalized = self.normalizeBannerID(id)
                if !normalized.isEmpty { self.historyBannerIDs.insert(normalized) }
            }
        }
    }

    private func normalizeBannerID(_ id: String) -> String {
        id.uppercased().replacingOccurrences(of: "-", with: "")
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil
            self.axApp = nil
            self.ncPID = 0
        }
    }

    // MARK: - 轮询通知中心横幅

    private func poll() {
        let trusted = AXIsProcessTrusted()
        if trusted != lastTrusted {
            lastTrusted = trusted
            DispatchQueue.main.async { [weak self] in
                self?.onAccessChanged?(trusted)
            }
        }
        guard trusted else { return }

        if axApp == nil {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            if let app = apps.first {
                ncPID = app.processIdentifier
                axApp = AXUIElementCreateApplication(ncPID)
            } else {
                return
            }
        }
        guard let axApp else { return }
        guard let windows = attribute(axApp, "AXWindows") as? [AXUIElement] else {
            self.axApp = nil
            self.ncPID = 0
            return
        }
        for window in windows {
            let subrole = stringAttribute(window, "AXSubrole")
            let title = stringAttribute(window, "AXTitle")
            guard subrole == "AXSystemDialog" || title == "Notification Center" else { continue }
            for banner in findBanners(in: window, depth: 0) {
                deliverIfNew(banner)
            }
        }
    }

    private func deliverIfNew(_ banner: BannerData) {
        let now = Date()
        seenBanners = seenBanners.filter { now.timeIntervalSince($0.value) < 120 }
        let normalizedID = normalizeBannerID(banner.id)
        if historyBannerIDs.contains(normalizedID) { return }
        if seenBanners[banner.id] != nil { return }
        seenBanners[banner.id] = now
        historyBannerIDs.insert(normalizedID)

        let appName = parseAppName(description: banner.description, title: banner.title)
        let resolved = resolveApp(appName)
        let title = banner.title.isEmpty ? "新消息" : banner.title
        let item = NotificationItem(id: "ax-\(banner.id)",
                                    bundleIdentifier: resolved.bundleIdentifier,
                                    appName: resolved.name,
                                    title: title,
                                    subtitle: banner.subtitle,
                                    body: banner.body,
                                    deliveredAt: now,
                                    appIcon: resolved.icon)
        DispatchQueue.main.async { [weak self] in
            self?.onNotification?(item)
        }
    }

    private func findBanners(in element: AXUIElement, depth: Int) -> [BannerData] {
        if depth > 10 { return [] }
        if stringAttribute(element, "AXSubrole") == "AXNotificationCenterBanner" {
            if let banner = parseBanner(element) { return [banner] }
            return []
        }
        guard let children = attribute(element, "AXChildren") as? [AXUIElement] else { return [] }
        var result: [BannerData] = []
        for child in children {
            result.append(contentsOf: findBanners(in: child, depth: depth + 1))
        }
        return result
    }

    private func parseBanner(_ element: AXUIElement) -> BannerData? {
        let bannerID = stringAttribute(element, "AXIdentifier")
        let desc = stringAttribute(element, "AXDescription")
        var title = ""
        var subtitle = ""
        var body = ""

        func collect(_ el: AXUIElement, depth: Int) {
            if depth > 3 { return }
            if stringAttribute(el, "AXRole") == "AXStaticText" {
                let id = stringAttribute(el, "AXIdentifier")
                let value = stringAttribute(el, "AXValue")
                switch id {
                case "title": title = value
                case "subtitle": subtitle = value
                case "body": body = value
                default: break
                }
            }
            if let children = attribute(el, "AXChildren") as? [AXUIElement] {
                for child in children { collect(child, depth: depth + 1) }
            }
        }
        collect(element, depth: 0)

        if title.isEmpty && subtitle.isEmpty && body.isEmpty && desc.isEmpty { return nil }
        let stableID: String
        if !bannerID.isEmpty {
            stableID = bannerID
        } else {
            let raw = "\(desc)|\(title)|\(subtitle)|\(body)"
            stableID = "hash-\(raw.hashValue)"
        }
        return BannerData(id: stableID, title: title, subtitle: subtitle, body: body, description: desc)
    }

    private func parseAppName(description desc: String, title: String) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            let marker = " " + cleanTitle
            if let range = desc.range(of: marker) {
                let prefix = String(desc[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty { return prefix }
            }
        }
        let runningNames = NSWorkspace.shared.runningApplications
            .compactMap { $0.localizedName }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        for name in runningNames {
            if desc == name || desc.hasPrefix(name + " ") || desc.hasPrefix(name + ",") || desc.hasPrefix(name + "，") {
                return name
            }
        }
        let head = desc.components(separatedBy: CharacterSet(charactersIn: ",，")).first ?? desc
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty, trimmed.hasSuffix(cleanTitle) {
            let without = String(trimmed.dropLast(cleanTitle.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !without.isEmpty { return without }
        }
        return trimmed.isEmpty ? "通知" : trimmed
    }

    private func resolveApp(_ appName: String) -> ResolvedApp {
        if let cached = appCache[appName] { return cached }
        var bundle = ""
        var name = appName
        var icon: NSImage?

        for app in NSWorkspace.shared.runningApplications {
            let localized = app.localizedName ?? ""
            let identifier = app.bundleIdentifier ?? ""
            if localized == appName || (!appName.isEmpty && identifier.lowercased() == appName.lowercased()) {
                bundle = identifier
                if !localized.isEmpty { name = localized }
                if !bundle.isEmpty { icon = NotificationAppearance.icon(for: bundle) }
                break
            }
        }
        if icon == nil {
            for path in ["/Applications/\(appName).app",
                         "/System/Applications/\(appName).app",
                         "/System/Applications/Utilities/\(appName).app"] where FileManager.default.fileExists(atPath: path) {
                if bundle.isEmpty { bundle = Bundle(path: path)?.bundleIdentifier ?? "" }
                icon = NSWorkspace.shared.icon(forFile: path)
                break
            }
        }
        if icon == nil, let knownBundle = NotificationAppearance.bundleIdentifier(forName: appName) {
            bundle = knownBundle
            icon = NotificationAppearance.icon(for: knownBundle)
        }
        let resolved = ResolvedApp(bundleIdentifier: bundle, name: name, icon: icon)
        appCache[appName] = resolved
        return resolved
    }

    // MARK: - AX 属性读取

    private func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func stringAttribute(_ element: AXUIElement, _ name: String) -> String {
        guard let value = attribute(element, name) else { return "" }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}
