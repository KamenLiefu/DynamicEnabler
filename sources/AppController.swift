import AppKit
import ApplicationServices
import Combine
import Foundation
import SwiftUI

struct LaunchFlags {
    var initialDemo: String? = nil
    var initialTimer: Int? = nil
    var initialBrightness: Int? = nil
    var initialSummon: Bool = false

    static func parse(_ args: [String]) -> LaunchFlags {
        var flags = LaunchFlags()
        var index = 1
        while index < args.count {
            switch args[index] {
            case "--initial-demo":
                if index + 1 < args.count { flags.initialDemo = args[index + 1]; index += 1 }
            case "--initial-timer":
                if index + 1 < args.count { flags.initialTimer = Int(args[index + 1]); index += 1 }
            case "--initial-brightness":
                if index + 1 < args.count { flags.initialBrightness = Int(args[index + 1]); index += 1 }
            case "--initial-summon":
                flags.initialSummon = true
            default:
                break
            }
            index += 1
        }
        return flags
    }
}

final class AppController: NSObject {
    let model = IslandModel()
    private var windowManager: IslandWindowManager!
    private var mediaController: MediaController!
    private var lyricsService: LyricsService!
    private let volumeMonitor = VolumeMonitor()
    private let powerMonitor = PowerMonitor()
    private let brightnessMonitor = BrightnessMonitor()
    private let notificationMonitor = NotificationMonitor()
    private var bannerMonitor: NotificationBannerMonitor!
    private let systemMonitor = SystemStatusMonitor()
    private var callMonitor: CallMonitor!
    private var updateChecker: UpdateChecker!
    private var recentInstantNotifications: [(full: String, content: String, at: Date)] = []
    private var specsCancellable: AnyCancellable?
    private var activityToken: NSObjectProtocol?
    private var tickTimer: Timer?
    private var pollTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var distributedObserver: NSObjectProtocol?

    private var statusItem: NSStatusItem?
    private var menuLayoutItems: [IslandLayout: NSMenuItem] = [:]
    private var menuDisplayItems: [DisplaysMode: NSMenuItem] = [:]
    private var menuAutostartItem: NSMenuItem?
    private var menuNotificationItem: NSMenuItem?
    private var menuUpdateItem: NSMenuItem?
    private var menuSIPItem: NSMenuItem?
    private var menuGeometryItem: NSMenuItem?

    private var mouseWasDown = false
    private var pressStartedAt: Date? = nil
    private var pressPoint: CGPoint = .zero
    private var longPressFired = false
    private var activePress: ControlID? = nil
    private var dragControl: ControlID? = nil
    private var dragStore: WindowSpecStore? = nil
    private var stateTicks = 0
    private var didAutoPromptPermissions = false
    private var lastProjectionActive = false
    private var pollInterval: TimeInterval = 0.10
    private var globalMouseMonitor: Any?

    private var hoverHotEnteredAt: Date? = nil
    private var hoverExpandEnteredAt: Date? = nil
    private var hoverInsidePanel = false
    private var hoverLeaveAt: Date? = nil
    private var hoverSuppressedWhileInside = false

    func start() {
        // 禁用 App Nap 与定时器合并，避免后台待机时通知/进度监听被延迟到 1~2 秒
        activityToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                              reason: "实时监听通知、媒体与系统状态")
        let flags = LaunchFlags.parse(CommandLine.arguments)
        model.layout = Settings.layout
        model.displaysMode = Settings.displays
        model.screenInfos = ScreenGeometry.currentScreens()
        model.setEnabled(true)
        windowManager = IslandWindowManager(model: model)
        windowManager.onMouseEvent = { [weak self] event in
            self?.handleIslandMouseEvent(event)
        }

        // 启动时写入默认布局/显示设置，便于状态查询
        Settings.layout = model.layout
        Settings.displays = model.displaysMode

        specsCancellable = model.$specs.sink { [weak self] specs in
            guard let self else { return }
            self.windowManager.apply(specs: specs)
            StateFile.write(model: self.model, specs: specs)
        }

        volumeMonitor.onChange = { [weak self] level, muted in
            guard let self else { return }
            self.updateProjectionState()
            // 投屏 / 默认输出切换到 AirPlay 时，不自动同步其音量与静音状态
            guard !self.isVolumeSyncFrozen else { return }
            self.model.applyExternalVolume(level: level, muted: muted)
        }
        volumeMonitor.onDeviceChange = { [weak self] in
            guard let self else { return }
            Log.write("默认输出设备发生变化（AirPlay=\(self.volumeMonitor.isDefaultOutputAirPlay ? "是" : "否")）")
            self.updateProjectionState()
        }
        volumeMonitor.start()
        updateProjectionState()
        if isVolumeSyncFrozen, let local = volumeMonitor.localOutputCurrent() {
            model.applyInitialVolume(level: local.volume, muted: local.muted)
        } else {
            let initialVolume = volumeMonitor.current()
            model.applyInitialVolume(level: initialVolume.volume, muted: initialVolume.muted)
        }
        model.volumeApplyHandler = { [weak self] level, muted in
            self?.volumeMonitor.setVolume(level)
            self?.volumeMonitor.setMuted(muted)
        }

        if let level = brightnessMonitor.current() {
            model.applyInitialBrightness(level: level, available: true)
        } else {
            model.applyInitialBrightness(level: 0.5, available: false)
        }
        brightnessMonitor.onChange = { [weak self] level in
            guard let self else { return }
            // 投屏 / 镜像时保持当前亮度不变
            guard !self.isScreenProjecting else { return }
            self.model.applyExternalBrightness(level: level)
        }
        brightnessMonitor.start()
        model.brightnessApplyHandler = { [weak self] value in
            self?.brightnessMonitor.setBrightness(value)
        }

        powerMonitor.onChange = { [weak self] state in
            self?.model.applyExternalBattery(state)
        }
        powerMonitor.start()
        model.applyInitialBattery(PowerMonitor.readState())
        model.onTransientEnded = { [weak self] kind in
            guard let self else { return }
            if kind == .volume {
                guard !self.isVolumeSyncFrozen else { return }
                let current = self.volumeMonitor.current()
                self.model.applyInitialVolume(level: current.volume, muted: current.muted)
            }
            if kind == .charging {
                self.model.applyInitialBattery(PowerMonitor.readState())
            }
            if kind == .brightness {
                if self.isScreenProjecting {
                    if !self.model.brightnessAvailable, let level = self.brightnessMonitor.current() {
                        self.model.applyInitialBrightness(level: level, available: true)
                    }
                    return
                }
                if let level = self.brightnessMonitor.current() {
                    self.model.applyInitialBrightness(level: level, available: true)
                }
            }
        }

        mediaController = MediaController(model: model)
        mediaController.start()
        lyricsService = LyricsService(model: model)
        lyricsService.start()

        notificationMonitor.onNotification = { [weak self] item in
            self?.handleDatabaseNotification(item)
        }
        notificationMonitor.onExistingBannerIDs = { [weak self] ids in
            self?.bannerMonitor?.seedExistingBannerIDs(ids)
        }
        notificationMonitor.onAccessChanged = { [weak self] granted in
            guard let self else { return }
            self.model.setNotificationAccess(granted)
            self.updateMenuStates()
            StateFile.write(model: self.model)
            if granted {
                Log.write("系统通知读取：已获得完全磁盘访问权限（数据库：\(self.notificationMonitor.databasePath)）")
            } else {
                Log.write("系统通知读取：需要完全磁盘访问权限（系统设置 → 隐私与安全性 → 完全磁盘访问权限，添加并开启 DynamicEnabler 后自动生效）")
            }
        }

        bannerMonitor = NotificationBannerMonitor()
        bannerMonitor.onNotification = { [weak self] item in
            self?.handleInstantNotification(item)
        }
        bannerMonitor.onAccessChanged = { [weak self] granted in
            guard let self else { return }
            self.model.setAccessibilityAccess(granted)
            StateFile.write(model: self.model)
            self.updateMenuStates()
            if granted {
                Log.write("系统通知实时横幅：已获得辅助功能权限（即时同步）")
            } else {
                Log.write("系统通知实时横幅：需要辅助功能权限（当前回退到数据库读取，约 5 秒延迟）")
            }
        }
        NotificationAppearance.prewarm([
            "com.tencent.xinWeChat",
            "com.alibaba.DingTalkMac",
            "com.tencent.WeWorkMac",
            "com.apple.MobileSMS"
        ])
        callMonitor = CallMonitor()
        callMonitor.onChange = { [weak self] state in
            guard let self else { return }
            self.model.applyCall(state)
            StateFile.write(model: self.model)
        }
        callMonitor.micInUseProvider = { [weak self] in
            self?.systemMonitor.micInUse ?? false
        }
        callMonitor.cameraInUseProvider = { [weak self] in
            self?.systemMonitor.cameraInUse ?? false
        }
        callMonitor.diagnosticProvider = { [weak self] in
            self?.systemMonitor.audioDiagnosticSummary() ?? ""
        }
        callMonitor.audioActivityProvider = { [weak self] bundle in
            self?.systemMonitor.callAudioActivity(for: bundle) ?? (input: false, output: false)
        }
        model.callActionHandler = { [weak self] action in
            guard let self else { return }
            self.callMonitor.perform(action)
            StateFile.write(model: self.model)
        }
        systemMonitor.onAirPodsConnected = { [weak self] name in
            self?.model.showAirPodsConnected(name: name)
        }
        systemMonitor.onMicChange = { [weak self] active in
            self?.model.applyMicrophoneInUse(active)
        }
        systemMonitor.onCameraChange = { [weak self] active in
            self?.model.applyCameraInUse(active)
        }
        systemMonitor.onFocusChange = { [weak self] state in
            self?.model.applyFocus(state)
        }
        systemMonitor.onHotspotChange = { [weak self] name in
            self?.model.applyHotspot(active: name != nil, name: name ?? "")
        }
        systemMonitor.onRecordingChange = { [weak self] active in
            self?.model.applyExternalRecording(active: active)
        }
        systemMonitor.start()
        callMonitor.start()
        updateChecker = UpdateChecker()
        updateChecker.onStateChange = { [weak self] state in
            guard let self else { return }
            self.model.applyUpdate(state)
            self.updateMenuStates()
            StateFile.write(model: self.model)
        }
        updateChecker.start()
        setupStatusItem()
        notificationMonitor.start()
        bannerMonitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.promptForMissingPermissions(auto: true)
        }

        let tick = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.model.tick()
            self.stateTicks += 1
            if self.stateTicks >= 40 {
                self.stateTicks = 0
                StateFile.write(model: self.model)
            }
        }
        tick.tolerance = 0.04
        RunLoop.main.add(tick, forMode: .common)
        tickTimer = tick

        installGlobalMouseMonitor()
        installPollTimer(interval: 0.10)

        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                               object: nil,
                                                               queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self?.refreshAll(showLog: true)
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                        object: nil,
                                                                        queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.refreshAll(showLog: true)
            }
        }
        distributedObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.dynamic-island.command"),
                                                                                  object: nil,
                                                                                  queue: .main) { [weak self] note in
            self?.handleDistributed(note)
        }

        model.recompute()
        StateFile.write(model: model)
        let screenText = model.screenInfos.map { screen -> String in
            let notch = screen.notchWidth.map { String(format: "%.0f×%.0f", $0, screen.notchHeight) } ?? "无"
            return "\(Int(screen.frame.width))×\(Int(screen.frame.height)) 刘海=\(notch) 主屏=\(screen.isMain)"
        }.joined(separator: " | ")
        Log.write("应用启动 pid=\(getpid()) SIP=\(SIPStatus.describe()) 布局=\(model.layout.title) 显示=\(model.displaysMode.title) 屏幕: \(screenText)")
        print("DynamicEnabler 已启动（SIP：\(SIPStatus.describe())；纯用户态实现）")

        if let demo = flags.initialDemo {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.handleDemo(kind: demo)
            }
        }
        if let seconds = flags.initialTimer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.model.startTimer(seconds: seconds, expand: false)
            }
        }
        if let value = flags.initialBrightness {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.model.setBrightnessFromUI(Double(value) / 100.0)
            }
        }
        if flags.initialSummon {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.model.summon()
            }
        }
    }

    func stop() {
        Log.write("应用准备退出")
        if let observer = screenObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let observer = distributedObserver { DistributedNotificationCenter.default().removeObserver(observer) }
        tickTimer?.invalidate()
        tickTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        mediaController?.stop()
        lyricsService?.stop()
        notificationMonitor.stop()
        bannerMonitor?.stop()
        callMonitor?.stop()
        updateChecker?.stop()
        systemMonitor.stop()
        brightnessMonitor.stop()
        volumeMonitor.stop()
        powerMonitor.stop()
        windowManager?.orderOutAll()
        StateFile.markStopped()
        Log.write("应用已退出")
    }

    // MARK: - 状态栏菜单

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "capsule.portrait.fill", accessibilityDescription: "灵动岛")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "DynamicEnabler 灵动岛（SIP 保持开启）"
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "DynamicEnabler 灵动岛", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let show = NSMenuItem(title: "显示灵动岛 / 收起", action: #selector(menuShow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

        let collapse = NSMenuItem(title: "收起", action: #selector(menuCollapse), keyEquivalent: "")
        collapse.target = self
        menu.addItem(collapse)

        menu.addItem(.separator())

        let layoutMenu = NSMenu()
        for layout in IslandLayout.allCases {
            let mi = NSMenuItem(title: "\(layout.title) — \(layout.detail)", action: #selector(menuSetLayout(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = layout.rawValue
            layoutMenu.addItem(mi)
            menuLayoutItems[layout] = mi
        }
        let layoutRoot = NSMenuItem(title: "布局", action: nil, keyEquivalent: "")
        layoutRoot.submenu = layoutMenu
        menu.addItem(layoutRoot)

        let displayMenu = NSMenu()
        for mode in DisplaysMode.allCases {
            let mi = NSMenuItem(title: mode.title, action: #selector(menuSetDisplays(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = mode.rawValue
            displayMenu.addItem(mi)
            menuDisplayItems[mode] = mi
        }
        let displayRoot = NSMenuItem(title: "显示屏幕", action: nil, keyEquivalent: "")
        displayRoot.submenu = displayMenu
        menu.addItem(displayRoot)

        menu.addItem(.separator())

        let update = NSMenuItem(title: "检查 GitHub 更新", action: #selector(menuUpdateAction), keyEquivalent: "")
        update.target = self
        menu.addItem(update)
        menuUpdateItem = update

        let autostart = NSMenuItem(title: "登录时自动启动", action: #selector(menuToggleAutostart), keyEquivalent: "")
        autostart.target = self
        menu.addItem(autostart)
        menuAutostartItem = autostart

        let notification = NSMenuItem(title: "", action: #selector(menuNotificationPrivacy), keyEquivalent: "")
        notification.target = self
        menu.addItem(notification)
        menuNotificationItem = notification

        let sip = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        sip.isEnabled = false
        menu.addItem(sip)
        menuSIPItem = sip

        let geometry = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        geometry.isEnabled = false
        menu.addItem(geometry)
        menuGeometryItem = geometry

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 DynamicEnabler", action: #selector(menuQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
        updateMenuStates()
    }

    private func updateMenuStates() {
        for (layout, item) in menuLayoutItems {
            item.state = model.layout == layout ? .on : .off
        }
        for (mode, item) in menuDisplayItems {
            item.state = model.displaysMode == mode ? .on : .off
        }
        menuAutostartItem?.state = LoginItem.isEnabled ? .on : .off
        menuUpdateItem?.title = model.update.menuTitle
        menuUpdateItem?.isEnabled = model.update.phase != .checking && model.update.phase != .downloading
        let accessibilityGranted = AXIsProcessTrusted()
        let fdaState = model.notificationPermission
        if accessibilityGranted && fdaState == .granted {
            menuNotificationItem?.title = "权限授权：已全部授权（辅助功能、完全磁盘访问）"
        } else {
            var missing: [String] = []
            if !accessibilityGranted { missing.append("辅助功能") }
            if fdaState == .needsPermission { missing.append("完全磁盘访问") }
            if missing.isEmpty {
                menuNotificationItem?.title = "权限授权：正在检测…"
            } else {
                menuNotificationItem?.title = "权限授权：需要\(missing.joined(separator: "、"))…"
            }
        }
        menuSIPItem?.title = "系统保护：SIP \(SIPStatus.describe())（无需关闭）"
        let mainScreen = model.screenInfos.first(where: { $0.isMain }) ?? model.screenInfos.first
        if let screen = mainScreen, let nw = screen.notchWidth {
            menuGeometryItem?.title = "刘海：\(Int(nw)) × \(Int(screen.notchHeight)) pt · 布局：\(model.layout.title)"
        } else {
            menuGeometryItem?.title = "当前屏幕无刘海 · 使用\(model.layout.title)"
        }
    }

    @objc private func menuShow() {
        model.summon()
    }

    @objc private func menuCollapse() {
        model.collapse()
    }

    @objc private func menuSetLayout(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let layout = IslandLayout(rawValue: raw) else { return }
        model.setLayout(layout)
        Settings.layout = layout
        updateMenuStates()
        StateFile.write(model: model)
    }

    @objc private func menuSetDisplays(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = DisplaysMode(rawValue: raw) else { return }
        model.setDisplaysMode(mode)
        Settings.displays = mode
        updateMenuStates()
        StateFile.write(model: model)
    }

    @objc private func menuToggleAutostart() {
        setAutostart(!LoginItem.isEnabled)
    }

    @objc private func menuUpdateAction() {
        handleUpdateAction()
    }

    private func handleUpdateAction() {
        switch model.update.phase {
        case .downloaded:
            updateChecker.openDownloaded()
        case .available where model.update.downloadURL == nil:
            updateChecker.openReleasePage()
        case .checking, .downloading:
            break
        default:
            updateChecker.check(manual: true)
        }
    }

    private func missingPermissionState() -> (accessibility: Bool, fullDiskAccess: Bool) {
        (accessibility: !AXIsProcessTrusted(),
         fullDiskAccess: model.notificationPermission == .needsPermission)
    }

    private func requestAccessibilityAuthorization() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func promptForMissingPermissions(auto: Bool) {
        if auto {
            guard !CommandLine.arguments.contains("--agent") else { return }
            guard !didAutoPromptPermissions else { return }
        }
        let missing = missingPermissionState()
        guard missing.accessibility || missing.fullDiskAccess else { return }
        if auto { didAutoPromptPermissions = true }
        showPermissionAlert(needsAccessibility: missing.accessibility,
                            needsFullDiskAccess: missing.fullDiskAccess)
    }

    private func showPermissionAlert(needsAccessibility: Bool, needsFullDiskAccess: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        if needsAccessibility && needsFullDiskAccess {
            alert.messageText = "需要授权才能完整使用灵动岛"
            alert.informativeText = "灵动岛已可正常运行，SIP 保持开启。\n\n辅助功能：用于实时读取系统通知横幅，未授权时通知会延迟约 5 秒并可能漏掉即时弹出。\n完全磁盘访问权限：用于读取通知中心数据库，进行通知去重和回退校验。\n\n请点击下方按钮完成对应授权；授权后无需重启应用，几秒内自动生效。"
            alert.addButton(withTitle: "打开辅助功能设置")
            alert.addButton(withTitle: "打开完全磁盘访问权限")
            alert.addButton(withTitle: "稍后")
        } else if needsAccessibility {
            alert.messageText = "缺少“辅助功能”权限"
            alert.informativeText = "实时显示系统通知需要辅助功能权限。\n\n点击“去授权”后，请在“系统设置 → 隐私与安全性 → 辅助功能”中打开 DynamicEnabler 的开关。授权后无需重启，几秒内自动生效；SIP 保持开启。"
            alert.addButton(withTitle: "去授权")
            alert.addButton(withTitle: "稍后")
        } else {
            alert.messageText = "缺少“完全磁盘访问权限”"
            alert.informativeText = "读取系统通知需要完全磁盘访问权限。\n\n点击“打开系统设置”后，请在“系统设置 → 隐私与安全性 → 完全磁盘访问权限”中点击 + 添加 DynamicEnabler，并打开右侧开关。授权后无需重启，几秒内自动生效；SIP 保持开启。"
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "稍后")
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if needsAccessibility && needsFullDiskAccess {
            if response == .alertFirstButtonReturn {
                requestAccessibilityAuthorization()
                _ = openAccessibilitySettings()
                Log.write("已提示并打开辅助功能设置")
            } else if response == .alertSecondButtonReturn {
                _ = openFullDiskAccessSettings()
                Log.write("已打开完全磁盘访问权限设置")
            }
            return
        }
        if response == .alertFirstButtonReturn {
            if needsAccessibility {
                requestAccessibilityAuthorization()
                _ = openAccessibilitySettings()
                Log.write("已提示并打开辅助功能设置")
            } else {
                _ = openFullDiskAccessSettings()
                Log.write("已打开完全磁盘访问权限设置")
            }
        }
    }

    @objc private func menuNotificationPrivacy() {
        let missing = missingPermissionState()
        if !missing.accessibility && !missing.fullDiskAccess {
            _ = openFullDiskAccessSettings()
            return
        }
        showPermissionAlert(needsAccessibility: missing.accessibility,
                            needsFullDiskAccess: missing.fullDiskAccess)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func setAutostart(_ enabled: Bool) {
        do {
            if enabled {
                try LoginItem.enable()
                Log.write("已开启登录时自动启动")
            } else {
                LoginItem.disable()
                Log.write("已关闭登录时自动启动")
            }
        } catch {
            Log.write("自动启动设置失败: \(error.localizedDescription)")
        }
        updateMenuStates()
    }

    // MARK: - 命令处理

    private func handleDistributed(_ note: Notification) {
        var payload: [String: Any] = [:]
        if let text = note.object as? String,
           let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            payload = object
        } else if let info = note.userInfo {
            for (key, value) in info { payload[String(describing: key)] = value }
        }
        handleCommand(payload)
    }

    private func handleCommand(_ payload: [String: Any]) {
        guard let cmd = payload["cmd"] as? String else { return }
        switch cmd {
        case "show", "summon":
            model.summon()
            Log.write("命令: 显示灵动岛")
        case "collapse":
            model.collapse()
            Log.write("命令: 收起")
        case "enable":
            model.setEnabled(true)
            Log.write("命令: 启用")
        case "disable":
            model.setEnabled(false)
            Log.write("命令: 停用")
        case "set-layout":
            if let raw = payload["layout"] as? String, let layout = IslandLayout(rawValue: raw) {
                model.setLayout(layout)
                Settings.layout = layout
                updateMenuStates()
            }
        case "set-displays":
            if let raw = payload["displays"] as? String, let mode = DisplaysMode(rawValue: raw) {
                model.setDisplaysMode(mode)
                Settings.displays = mode
                updateMenuStates()
            }
        case "demo":
            if let kind = payload["kind"] as? String {
                handleDemo(kind: kind)
            }
        case "timer":
            let seconds: Int
            if let n = payload["seconds"] as? NSNumber {
                seconds = n.intValue
            } else if let s = payload["seconds"] as? String, let n = Int(s) {
                seconds = n
            } else {
                seconds = 0
            }
            if seconds > 0 {
                model.startTimer(seconds: seconds, expand: (payload["expand"] as? Bool) ?? false)
            }
        case "stop-timer":
            model.cancelTimer()
        case "set-brightness":
            let value: Double
            if let n = payload["value"] as? NSNumber {
                value = n.doubleValue
            } else if let s = payload["value"] as? String, let n = Double(s) {
                value = n
            } else {
                value = -1
            }
            if value >= 0 && value <= 1 {
                model.setBrightnessFromUI(value)
            }
        case "set-autostart":
            if let enabled = payload["enabled"] as? Bool {
                setAutostart(enabled)
            }
        case "diag-call":
            callMonitor?.logDiagnostics()
            systemMonitor.logAudioDiagnostics()
        case "check-update":
            updateChecker?.check(manual: true)
        case "open-update":
            updateChecker?.openDownloaded()
        case "update-state":
            Log.write("更新状态: \(model.update.summary)")
        case "refresh":
            refreshAll(showLog: true)
        case "quit":
            Log.write("命令: 退出应用")
            NSApp.terminate(nil)
        default:
            break
        }
        StateFile.write(model: model)
    }

    private func handleDemo(kind rawKind: String) {
        let kind = rawKind.lowercased()
        switch kind {
        case "overview":
            model.transient = nil
            model.summon(kind: .overview)
        case "media":
            model.startDemoMedia(expanded: true)
        case "media-compact":
            model.startDemoMedia(expanded: false)
        case "media-minimal", "minimal-media", "paused":
            model.startDemoMedia(expanded: false, paused: true)
        case "minimal":
            model.startDemoMinimal()
        case "timer":
            model.startTimer(seconds: 300, expand: true)
        case "timer-compact":
            model.startTimer(seconds: 300, expand: false)
        case "charging":
            model.startDemoCharging(expanded: true)
        case "charging-compact":
            model.startDemoCharging(expanded: false)
        case "volume":
            model.startDemoVolume(expanded: true)
        case "volume-compact":
            model.startDemoVolume(expanded: false)
        case "recording":
            model.startDemoRecording(expanded: true)
        case "recording-compact":
            model.startDemoRecording(expanded: false)
        case "airdrop":
            model.startDemoAirDrop(expanded: true)
        case "airdrop-compact":
            model.startDemoAirDrop(expanded: false)
        case "notification", "notify":
            model.startDemoNotification()
        case "call":
            model.applyCall(CallState(appName: "微信", bundleID: "com.tencent.xinWeChat", caller: "张三", callType: "语音通话", phase: .incoming, isVideo: false))
        case "call-active":
            model.applyCall(CallState(appName: "钉钉", bundleID: "com.alibaba.DingTalkMac", caller: "李四", callType: "视频通话", phase: .active, startedAt: Date().addingTimeInterval(-65), isVideo: true))
        case "call-notify":
            let item = NotificationItem(id: "demo-call-\(UUID().uuidString)",
                                        bundleIdentifier: "com.tencent.xinWeChat",
                                        appName: "微信",
                                        title: "KALI",
                                        subtitle: "",
                                        body: "[视频通话]",
                                        deliveredAt: Date(),
                                        appIcon: nil)
            if callMonitor?.handleNotification(item) != true {
                Log.write("调试: 微信通话通知未被识别")
            }
        case "call-dingtalk":
            let item = NotificationItem(id: "demo-call-\(UUID().uuidString)",
                                        bundleIdentifier: "com.alibaba.DingTalkMac",
                                        appName: "钉钉",
                                        title: "王五",
                                        subtitle: "",
                                        body: "邀请你进行语音通话",
                                        deliveredAt: Date(),
                                        appIcon: nil)
            if callMonitor?.handleNotification(item) != true {
                Log.write("调试: 钉钉通话通知未被识别")
            }
        case "focus":
            model.applyFocus(FocusState(active: true, name: "工作"))
        case "privacy":
            model.applyCameraInUse(true)
            model.applyMicrophoneInUse(true)
        case "airpods":
            model.showAirPodsConnected(name: "AirPods Pro")
        case "lowbattery", "low-battery":
            model.applyInitialBattery(BatteryState(available: true, level: 80, isCharging: false, isPluggedIn: false, isCharged: false, timeToFull: nil))
            model.applyExternalBattery(BatteryState(available: true, level: 18, isCharging: false, isPluggedIn: false, isCharged: false, timeToFull: nil))
        case "hotspot":
            model.applyHotspot(active: true, name: "iPhone 个人热点")
        case "stop":
            model.stopAllDemos()
            callMonitor?.reset()
        default:
            Log.write("未知演示类型: \(rawKind)")
        }
    }

    private var isScreenProjecting: Bool {
        DisplayEnvironment.isMirroringToExternalDisplay()
    }

    /// 投屏（AirPlay / 镜像）期间冻结音量自动同步，避免默认输出切换导致音量被改写成 0/静音
    private var isVolumeSyncFrozen: Bool {
        isScreenProjecting || volumeMonitor.isDefaultOutputAirPlay
    }

    private func updateProjectionState() {
        let active = isScreenProjecting || volumeMonitor.isDefaultOutputAirPlay
        if model.projectionActive != active {
            model.projectionActive = active
            Log.write(active ? "检测到投屏/屏幕镜像：亮度与音量保持当前值，不自动调整" : "投屏/屏幕镜像结束：恢复亮度与音量同步")
            StateFile.write(model: model)
        }
        lastProjectionActive = active
    }

    private func refreshAll(showLog: Bool) {
        model.screenInfos = ScreenGeometry.currentScreens()
        updateProjectionState()
        if !isVolumeSyncFrozen {
            let vol = volumeMonitor.current()
            model.applyInitialVolume(level: vol.volume, muted: vol.muted)
        }
        model.applyInitialBattery(PowerMonitor.readState())
        brightnessMonitor.refreshDisplay()
        if isScreenProjecting {
            // 投屏中保持已有亮度与可用状态，不重置为默认 50%
            if !model.brightnessAvailable, let level = brightnessMonitor.current() {
                model.applyInitialBrightness(level: level, available: true)
            }
        } else if let level = brightnessMonitor.current() {
            model.applyInitialBrightness(level: level, available: true)
        } else if !model.brightnessAvailable {
            model.applyInitialBrightness(level: 0.5, available: false)
        }
        model.refreshScreens()
        updateMenuStates()
        StateFile.write(model: model)
        if showLog { Log.write("已刷新屏幕与设备状态") }
    }

    // MARK: - 鼠标轮询（无需辅助功能权限）

    /// 全局鼠标事件监听：快速轻点/拖动在任意位置立即生效（与轮询互补）
    private func installGlobalMouseMonitor() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return }
            let down: Bool
            switch event.type {
            case .leftMouseDown, .leftMouseDragged:
                down = true
            case .leftMouseUp:
                down = false
            default:
                return
            }
            let point = NSEvent.mouseLocation
            let handle = {
                self.processMouse(at: point, buttonsDown: down, now: Date())
                if down { self.refreshPollCadence() }
            }
            if Thread.isMainThread { handle() } else { DispatchQueue.main.async(execute: handle) }
        }
    }

    /// 面板事件直通：轻点/快速拖动立即生效，不再依赖 50ms 轮询采样
    private func handleIslandMouseEvent(_ event: NSEvent) {
        guard let window = event.window, window is IslandPanel else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let down: Bool
        switch event.type {
        case .leftMouseDown, .leftMouseDragged:
            down = true
        case .leftMouseUp:
            down = false
        default:
            return
        }
        processMouse(at: point, buttonsDown: down, now: Date())
        if down { refreshPollCadence() }
    }

    private func installPollTimer(interval: TimeInterval) {
        pollInterval = interval
        pollTimer?.invalidate()
        let poll = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.pollMouse()
            self.model.advanceAnimation()
            self.refreshPollCadence()
        }
        poll.tolerance = interval * 0.25
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll
    }

    /// 自适应轮询间隔：后台隐藏时降低频率；可见、悬停或拖动时保持 50ms 流畅响应
    private func refreshPollCadence() {
        let interactive = dragControl != nil || mouseWasDown || activePress != nil
            || model.presentation != .hidden || hoverInsidePanel
            || hoverHotEnteredAt != nil || hoverExpandEnteredAt != nil
        let target: TimeInterval = interactive ? 0.05 : 0.10
        if abs(target - pollInterval) > 0.001 {
            installPollTimer(interval: target)
        }
    }

    private func pollMouse() {
        let buttonsDown = NSEvent.pressedMouseButtons != 0
        let point = NSEvent.mouseLocation
        processMouse(at: point, buttonsDown: buttonsDown, now: Date())
    }

    private func processMouse(at point: CGPoint, buttonsDown: Bool, now: Date) {
        let hit = windowManager.hitTest(point: point)
        updateHoverState(point: point, buttonsDown: buttonsDown, now: now)

        let panels = windowManager.visiblePanels
        for (_, _, store) in panels {
            var newHover: ControlID? = nil
            if let hit, hit.store === store, store.spec.presentation == .expanded {
                newHover = controlID(at: hit.localTopLeft, store: store)
            }
            if store.hoveredControl != newHover {
                store.hoveredControl = newHover
            }
        }

        if buttonsDown && !mouseWasDown {
            handleMouseDown(point: point, hit: hit)
        } else if buttonsDown && mouseWasDown {
            handleMouseDragged(point: point)
            checkLongPress(at: point, now: now)
        } else if !buttonsDown && mouseWasDown {
            handleMouseUp(point: point, hit: hit)
        }
        mouseWasDown = buttonsDown
    }

    private func controlID(at localPoint: CGPoint, store: WindowSpecStore) -> ControlID? {
        var best: (id: ControlID, area: CGFloat)? = nil
        for (id, rect) in store.controlFrames where rect.contains(localPoint) {
            let area = rect.width * rect.height
            if best == nil || area < best!.area {
                best = (id, area)
            }
        }
        return best?.id
    }

    private func globalNotchRect(containing point: CGPoint) -> CGRect? {
        for screen in model.screenInfos {
            if let rect = screen.physicalNotchRect, rect.contains(point) {
                return rect
            }
        }
        return nil
    }

    private func handleMouseDown(point: CGPoint, hit: (panel: IslandPanel, store: WindowSpecStore, localTopLeft: CGPoint)?) {
        activePress = nil
        dragControl = nil
        dragStore = nil
        model.pressedControl = nil
        pressStartedAt = Date()
        pressPoint = point
        longPressFired = false

        if let hit {
            let store = hit.store
            let spec = store.spec
            switch spec.presentation {
            case .expanded:
                if let notch = spec.physicalNotchRect, notch.contains(point) {
                    model.collapse()
                    hoverSuppressedWhileInside = true
                    hoverHotEnteredAt = nil
                    hoverInsidePanel = false
                    hoverLeaveAt = nil
                    return
                }
                if let control = controlID(at: hit.localTopLeft, store: store) {
                    activePress = control
                    model.pressedControl = control
                    switch control {
                    case .volumeSlider:
                        dragControl = .volumeSlider
                        dragStore = store
                        applyVolumeSliderDrag(localX: hit.localTopLeft.x, store: store)
                    case .brightnessSlider:
                        dragControl = .brightnessSlider
                        dragStore = store
                        applyBrightnessSliderDrag(localX: hit.localTopLeft.x, store: store)
                    case .progress:
                        dragControl = .progress
                        dragStore = store
                        applyProgressDrag(localX: hit.localTopLeft.x, store: store)
                    default:
                        break
                    }
                }
            case .compact, .minimal:
                model.expandFromActive()
            case .hidden:
                break
            }
        } else {
            if model.isExpanded {
                model.collapse()
            } else if model.presentation == .hidden, globalNotchRect(containing: point) != nil {
                model.summon()
            }
        }
    }

    private func handleMouseDragged(point: CGPoint) {
        guard let drag = dragControl, let store = dragStore else { return }
        let localX = point.x - store.spec.frame.minX
        switch drag {
        case .volumeSlider:
            applyVolumeSliderDrag(localX: localX, store: store)
        case .brightnessSlider:
            applyBrightnessSliderDrag(localX: localX, store: store)
        case .progress:
            applyProgressDrag(localX: localX, store: store)
        default:
            break
        }
    }

    private func handleMouseUp(point: CGPoint, hit: (panel: IslandPanel, store: WindowSpecStore, localTopLeft: CGPoint)?) {
        let pressed = activePress
        let drag = dragControl
        let wasLongPress = longPressFired
        activePress = nil
        dragControl = nil
        dragStore = nil
        pressStartedAt = nil
        longPressFired = false
        model.pressedControl = nil
        if wasLongPress { return }

        if let drag {
            if drag == .progress {
                model.commitSeek(to: model.media.elapsed)
            }
            return
        }
        guard let pressed else { return }
        guard let hit, hit.store.spec.presentation == .expanded else { return }
        let currentControl = controlID(at: hit.localTopLeft, store: hit.store)
        if currentControl == pressed {
            execute(control: pressed)
        }
    }

    private func applyVolumeSliderDrag(localX: CGFloat, store: WindowSpecStore) {
        guard let rect = store.controlFrames[.volumeSlider], rect.width > 1 else { return }
        let fraction = max(0, min(1, Double((localX - rect.minX) / rect.width)))
        model.setVolumeFromUI(fraction)
    }

    private func applyBrightnessSliderDrag(localX: CGFloat, store: WindowSpecStore) {
        guard let rect = store.controlFrames[.brightnessSlider], rect.width > 1 else { return }
        let fraction = max(0, min(1, Double((localX - rect.minX) / rect.width)))
        model.setBrightnessFromUI(fraction)
    }

    private func checkLongPress(at point: CGPoint, now: Date) {
        guard !longPressFired, let started = pressStartedAt else { return }
        guard dragControl != .progress, dragControl != .volumeSlider, dragControl != .brightnessSlider else { return }
        guard hypot(point.x - pressPoint.x, point.y - pressPoint.y) <= 8 else { return }
        guard now.timeIntervalSince(started) >= 0.55 else { return }
        longPressFired = true
        triggerLongPress()
    }

    private func triggerLongPress() {
        if model.call != nil {
            model.showCallActions()
            Log.write("长按: 显示通话操作（挂断 / 静音 / 扬声器）")
        } else if model.timer.isActive && !model.timer.finished {
            model.showTimerQuickActions()
            Log.write("长按: 显示计时器快捷操作（暂停 / 取消）")
        }
    }

    private func applyProgressDrag(localX: CGFloat, store: WindowSpecStore) {
        guard let rect = store.controlFrames[.progress], rect.width > 1, model.media.duration > 0 else { return }
        let fraction = max(0, min(1, Double((localX - rect.minX) / rect.width)))
        model.previewSeek(to: fraction * model.media.duration)
    }

    private func handleRecordingPauseAction() {
        if model.recording?.isDemo == true {
            model.setRecordingPaused(!(model.recording?.isPaused ?? false))
        } else if let rec = model.recording {
            let targetPaused = !rec.isPaused
            if systemMonitor.setRecordingPaused(targetPaused) {
                model.setRecordingPaused(targetPaused)
            }
        }
    }

    private func handleRecordingStopAction() {
        if model.recording?.isDemo == true {
            model.stopRecordingDemo()
        } else if model.recording != nil {
            if systemMonitor.stopRecording() {
                model.applyExternalRecording(active: false)
            }
        }
    }

    private func execute(control: ControlID) {
        switch control {
        case .collapse:
            model.collapse()
        case .previous:
            model.previousMedia()
        case .playPause:
            model.toggleMediaPlayback()
        case .next:
            model.nextMedia()
        case .timerPause:
            model.pauseResumeTimer()
        case .timerCancel:
            model.cancelTimer()
        case .dismissFinished:
            model.dismissTimerFinished()
        case .volumeMute:
            model.toggleMuteFromUI()
        case .pauseRecording:
            handleRecordingPauseAction()
        case .stopRecording:
            handleRecordingStopAction()
        case .airdropAccept:
            model.acceptAirDrop()
        case .dismissNotification:
            model.dismissCurrentNotification()
        case .openBrightness:
            model.showBrightnessPanel()
        case .openVolume:
            model.showVolumePanel()
        case .openNotificationPrivacy:
            menuNotificationPrivacy()
        case .callAccept:
            model.acceptCallFromUI()
        case .callHangup:
            model.hangupCallFromUI()
        case .callMute:
            model.toggleCallMuteFromUI()
        case .callSpeaker:
            model.toggleCallSpeakerFromUI()
        case .updateAction:
            handleUpdateAction()
        case .progress, .volumeSlider, .brightnessSlider:
            break
        }
        StateFile.write(model: model)
    }
    // MARK: - 鼠标悬停显示

    private func targetScreensForHover() -> [ScreenInfo] {
        let screens = model.screenInfos.isEmpty ? ScreenGeometry.currentScreens() : model.screenInfos
        var targets = screens.filter { screen in
            switch model.displaysMode {
            case .main: return screen.isMain
            case .all: return true
            case .secondary: return !screen.isMain
            }
        }
        if targets.isEmpty, model.displaysMode == .main, let first = screens.first {
            targets = [first]
        }
        return targets
    }

    private func pointInHiddenHoverZone(_ point: CGPoint) -> Bool {
        for screen in targetScreensForHover() {
            if ScreenGeometry.hiddenHoverRect(screen: screen, requestedLayout: model.layout).contains(point) {
                return true
            }
        }
        return false
    }

    private func pointInVisibleHoverRegion(_ point: CGPoint) -> Bool {
        for (_, panel, _) in windowManager.visiblePanels {
            if panel.frame.insetBy(dx: -4, dy: -4).contains(point) {
                return true
            }
        }
        return pointInHiddenHoverZone(point)
    }

    private func resetHoverState() {
        hoverHotEnteredAt = nil
        hoverExpandEnteredAt = nil
        hoverInsidePanel = false
        hoverLeaveAt = nil
        hoverSuppressedWhileInside = false
    }

    private func updateHoverState(point: CGPoint, buttonsDown: Bool, now: Date) {
        guard model.enabled else {
            resetHoverState()
            return
        }
        if model.presentation == .hidden {
            hoverInsidePanel = false
            hoverLeaveAt = nil
            hoverExpandEnteredAt = nil
            let inHotZone = pointInHiddenHoverZone(point)
            if hoverSuppressedWhileInside {
                if !inHotZone { hoverSuppressedWhileInside = false }
                hoverHotEnteredAt = nil
                return
            }
            if inHotZone && !buttonsDown {
                if let entered = hoverHotEnteredAt {
                    if now.timeIntervalSince(entered) >= 0.12 {
                        hoverHotEnteredAt = nil
                        model.summon(kind: .overview)
                        hoverInsidePanel = true
                        Log.write("悬停显示: 灵动岛")
                    }
                } else {
                    hoverHotEnteredAt = now
                }
            } else {
                hoverHotEnteredAt = nil
            }
            return
        }

        hoverHotEnteredAt = nil
        if pointInVisibleHoverRegion(point) {
            hoverInsidePanel = true
            hoverLeaveAt = nil
            if model.presentation == .compact || model.presentation == .minimal {
                if model.isExpanded {
                    hoverExpandEnteredAt = nil
                } else if let entered = hoverExpandEnteredAt {
                    if now.timeIntervalSince(entered) >= 0.08 {
                        hoverExpandEnteredAt = nil
                        model.expandFromActive()
                        Log.write("悬停展开: \(model.expandedKind.title)")
                    }
                } else {
                    hoverExpandEnteredAt = now
                }
            } else {
                hoverExpandEnteredAt = nil
                if model.isExpanded && model.expandedKind == .notification {
                    model.holdNotificationWhileHovering()
                }
            }
        } else {
            hoverExpandEnteredAt = nil
            if hoverInsidePanel {
                hoverInsidePanel = false
                hoverLeaveAt = now
            }
            if let leaveAt = hoverLeaveAt, now.timeIntervalSince(leaveAt) >= 0.22,
               !buttonsDown, activePress == nil, dragControl == nil {
                hoverLeaveAt = nil
                if model.isExpanded {
                    if model.expandedKind == .notification {
                        model.releaseNotificationAfterHover()
                    } else if model.expandedKind == .call && model.call?.phase == .incoming {
                        // 来电面板保持展开，直到接听/挂断或用户主动收起
                    } else {
                        model.collapse()
                        Log.write("鼠标离开: 自动收起")
                    }
                }
            }
        }
    }
}

extension AppController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        updateMenuStates()
    }
    // MARK: - 系统通知（实时横幅优先，数据库去重回退）

    private func normalizedNotificationText(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private func notificationFingerprints(_ item: NotificationItem) -> (full: String, content: String, hasContent: Bool) {
        let appName = item.appName.isEmpty
            ? NotificationAppearance.appName(for: item.bundleIdentifier, fallback: item.bundleIdentifier)
            : item.appName
        let title = normalizedNotificationText(item.title)
        let subtitle = normalizedNotificationText(item.subtitle)
        let body = normalizedNotificationText(item.body)
        let content = "\(title)|\(subtitle)|\(body)"
        let hasContent = !(item.title.isEmpty && item.subtitle.isEmpty && item.body.isEmpty)
        return ("\(normalizedNotificationText(appName))|\(content)", content, hasContent)
    }

    private func pruneInstantNotifications(_ now: Date = Date()) {
        recentInstantNotifications.removeAll { now.timeIntervalSince($0.at) > 25 }
    }

    private func handleInstantNotification(_ item: NotificationItem) {
        pruneInstantNotifications()
        let fingerprint = notificationFingerprints(item)
        recentInstantNotifications.append((fingerprint.full, fingerprint.content, Date()))
        if callMonitor?.handleNotification(item) == true {
            StateFile.write(model: self.model)
            return
        }
        model.receiveNotification(item)
        StateFile.write(model: self.model)
    }

    private func handleDatabaseNotification(_ item: NotificationItem) {
        pruneInstantNotifications()
        let fingerprint = notificationFingerprints(item)
        if let index = recentInstantNotifications.firstIndex(where: { entry in
            entry.full == fingerprint.full || (fingerprint.hasContent && entry.content == fingerprint.content)
        }) {
            recentInstantNotifications.remove(at: index)
            let name = item.appName.isEmpty
                ? NotificationAppearance.appName(for: item.bundleIdentifier, fallback: item.bundleIdentifier)
                : item.appName
            Log.write("系统通知去重: [\(name)] \(item.title)")
            return
        }
        if let separator = item.id.lastIndex(of: "|") {
            let rawID = String(item.id[item.id.index(after: separator)...])
            bannerMonitor?.seedExistingBannerIDs([rawID])
        }
        if callMonitor?.handleNotification(item) == true {
            StateFile.write(model: self.model)
            return
        }
        model.receiveNotification(item)
        StateFile.write(model: self.model)
    }

}