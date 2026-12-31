import AppKit
import ApplicationServices
import Foundation

/// 通过辅助功能（Accessibility）直接读取系统通知横幅，并立即收起原生横幅。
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

    private struct BannerCandidate {
        let data: BannerData
        let element: AXUIElement
    }

    private struct ResolvedApp {
        let bundleIdentifier: String
        let name: String
        let icon: NSImage?
    }

    private let queue = DispatchQueue(label: "local.dynamic-island.banner-ax", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastTrusted: Bool?
    private var ncPID: pid_t = 0
    private var axApp: AXUIElement?
    private var seenBanners: [String: Date] = [:]
    private var historyBannerIDs = Set<String>()
    private var appCache: [String: ResolvedApp] = [:]
    private var lastBannerActivityAt = Date.distantPast

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            source.schedule(deadline: .now(), repeating: .never, leeway: .milliseconds(10))
            source.setEventHandler { [weak self] in
                self?.poll()
                self?.scheduleNextPoll()
            }
            self.timer = source
            source.resume()
        }
    }

    /// 自适应轮询：检测到通知后短时间内提高频率，空闲时降低频率以节省 CPU
    private func scheduleNextPoll() {
        guard let timer else { return }
        let active = Date().timeIntervalSince(lastBannerActivityAt) < 2.5
        let interval: TimeInterval = active ? 0.08 : 0.20
        timer.schedule(deadline: .now() + interval,
                       repeating: .never,
                       leeway: active ? .milliseconds(10) : .milliseconds(45))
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
            for candidate in findBanners(in: window, depth: 0) {
                if deliverIfNew(candidate) {
                    lastBannerActivityAt = Date()
                    dismissNativeBanner(candidate.element, title: candidate.data.title)
                }
            }
        }
    }

    private func deliverIfNew(_ candidate: BannerCandidate) -> Bool {
        let banner = candidate.data
        let now = Date()
        seenBanners = seenBanners.filter { now.timeIntervalSince($0.value) < 120 }
        let normalizedID = normalizeBannerID(banner.id)
        if historyBannerIDs.contains(normalizedID) { return false }
        if seenBanners[banner.id] != nil { return false }
        seenBanners[banner.id] = now
        historyBannerIDs.insert(normalizedID)

        let appName = parseAppName(description: banner.description, title: banner.title)
        let resolved = resolveApp(appName)
        let title = banner.title.isEmpty ? (banner.subtitle.isEmpty ? "新消息" : banner.subtitle) : banner.title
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
        return true
    }

    private func findBanners(in element: AXUIElement, depth: Int) -> [BannerCandidate] {
        if depth > 12 { return [] }
        let subrole = stringAttribute(element, "AXSubrole")
        let lowerSubrole = subrole.lowercased()
        let role = stringAttribute(element, "AXRole")
        let knownBanner = subrole == "AXNotificationCenterBanner"
            || subrole == "AXNotificationCenterAlert"
            || lowerSubrole.contains("notification")
            || (lowerSubrole.contains("communication") && (lowerSubrole.contains("alert") || lowerSubrole.contains("banner") || lowerSubrole.contains("call")))
            || lowerSubrole.contains("callalert")
        let callAlertWindow = (role == "AXWindow" || lowerSubrole.contains("alert") || lowerSubrole.contains("dialog")) && hasCallActionButtons(element)
        if knownBanner || callAlertWindow {
            if let banner = parseBanner(element) {
                return [BannerCandidate(data: banner, element: element)]
            }
            return []
        }
        guard let children = attribute(element, "AXChildren") as? [AXUIElement] else { return [] }
        var result: [BannerCandidate] = []
        for child in children {
            result.append(contentsOf: findBanners(in: child, depth: depth + 1))
        }
        return result
    }

    private func hasCallActionButtons(_ element: AXUIElement, depth: Int = 0) -> Bool {
        if depth > 6 { return false }
        let role = stringAttribute(element, "AXRole")
        if role == "AXButton" {
            let labels = [
                stringAttribute(element, "AXTitle"),
                stringAttribute(element, "AXDescription"),
                stringAttribute(element, "AXValue"),
                stringAttribute(element, "AXIdentifier"),
                stringAttribute(element, "AXHelp")
            ].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
            let keywords = ["接听", "拒绝", "挂断", "answer", "accept", "decline", "reject", "hang up", "hangup"]
            if labels.contains(where: { label in keywords.contains(where: { label == $0 || label.contains($0) }) }) {
                return true
            }
        }
        if let children = attribute(element, "AXChildren") as? [AXUIElement] {
            for child in children {
                if hasCallActionButtons(child, depth: depth + 1) { return true }
            }
        }
        return false
    }

    private func parseBanner(_ element: AXUIElement) -> BannerData? {
        let bannerID = stringAttribute(element, "AXIdentifier")
        let desc = stringAttribute(element, "AXDescription")
        var title = ""
        var subtitle = ""
        var body = ""
        var fallbackTexts: [String] = []

        func collect(_ el: AXUIElement, depth: Int) {
            if depth > 4 { return }
            if stringAttribute(el, "AXRole") == "AXStaticText" {
                let id = stringAttribute(el, "AXIdentifier")
                let value = stringAttribute(el, "AXValue").trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    switch id {
                    case "title":
                        if title.isEmpty { title = value }
                    case "subtitle":
                        if subtitle.isEmpty { subtitle = value }
                    case "body":
                        if body.isEmpty { body = value }
                    default:
                        fallbackTexts.append(value)
                    }
                }
            }
            if let children = attribute(el, "AXChildren") as? [AXUIElement] {
                for child in children { collect(child, depth: depth + 1) }
            }
        }
        collect(element, depth: 0)

        // 某些系统通知不使用 title/subtitle/body 标识，按顺序回退填充
        if title.isEmpty && !fallbackTexts.isEmpty { title = fallbackTexts.removeFirst() }
        if subtitle.isEmpty && !fallbackTexts.isEmpty { subtitle = fallbackTexts.removeFirst() }
        if body.isEmpty && !fallbackTexts.isEmpty { body = fallbackTexts.joined(separator: " ") }
        if title.isEmpty {
            let elementTitle = stringAttribute(element, "AXTitle").trimmingCharacters(in: .whitespacesAndNewlines)
            if !elementTitle.isEmpty { title = elementTitle }
        }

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

    // MARK: - 收起原生横幅

    private func dismissNativeBanner(_ element: AXUIElement, title: String) {
        // 优先直接隐藏横幅元素，避免点击动作误打开原应用
        let hideRC = AXUIElementSetAttributeValue(element, kAXHiddenAttribute as CFString, kCFBooleanTrue)
        if hideRC == .success {
            Log.write("原生通知已隐藏: [\(title)]")
            return
        }
        if let close = findCloseButton(in: element, depth: 0) {
            let rc = AXUIElementPerformAction(close, kAXPressAction as CFString)
            if rc == .success {
                Log.write("原生通知已收起: [\(title)]")
                return
            }
        }
        // 仅尝试关闭类动作，绝不执行 AXPress（会打开原应用）
        var actionNames: CFArray?
        var names: [String] = []
        if AXUIElementCopyActionNames(element, &actionNames) == .success,
           let list = actionNames as? [String] {
            names = list
            for preferred in ["AXDismiss", "AXClose"] {
                if list.contains(preferred),
                   AXUIElementPerformAction(element, preferred as CFString) == .success {
                    Log.write("原生通知已收起(\(preferred)): [\(title)]")
                    return
                }
            }
        }
        Log.write("原生通知收起失败(rc=\(hideRC.rawValue) actions=\(names.joined(separator: ","))): [\(title)]")
    }

    private func findCloseButton(in element: AXUIElement, depth: Int) -> AXUIElement? {
        if depth > 6 { return nil }
        let subrole = stringAttribute(element, "AXSubrole")
        let role = stringAttribute(element, "AXRole")
        let ident = stringAttribute(element, "AXIdentifier").lowercased()
        let desc = stringAttribute(element, "AXDescription").lowercased()
        let title = stringAttribute(element, "AXTitle").lowercased()
        if subrole == "AXCloseButton"
            || ident.contains("close")
            || desc.contains("关闭") || desc.contains("close")
            || title.contains("关闭") || title.contains("close")
            || (role == "AXButton" && (desc == "dismiss" || title == "dismiss")) {
            return element
        }
        if let children = attribute(element, "AXChildren") as? [AXUIElement] {
            for child in children {
                if let found = findCloseButton(in: child, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    // MARK: - 应用解析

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
