import AppKit
import Foundation

enum CLI {
    static let bundleIdentifier = "local.dynamic-island.enabler"
    static let commandNotification = Notification.Name("local.dynamic-island.command")

    static func postCommand(_ payload: [String: Any]) {
        let data = try? JSONSerialization.data(withJSONObject: payload)
        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        DistributedNotificationCenter.default().postNotificationName(commandNotification,
                                                                       object: text,
                                                                       userInfo: payload,
                                                                       deliverImmediately: true)
    }

    static func runningApplication() -> NSRunningApplication? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { $0.processIdentifier != getpid() }) {
            return app
        }
        let result = runProcess("/usr/bin/pgrep", ["-f", "DynamicEnabler.app/Contents/MacOS/DynamicEnabler"])
        for line in result.output.split(separator: "\n") {
            if let pid = Int32(line.trimmingCharacters(in: .whitespaces)), pid != getpid() {
                if let app = NSRunningApplication(processIdentifier: pid) {
                    return app
                }
            }
        }
        return nil
    }

    static func printHelp() {
        print("""
        DynamicEnabler — 无需关闭 SIP 的 macOS 灵动岛

        用法:
          python3 enable_dynamic_island.py --enable [--autostart]
          python3 enable_dynamic_island.py --disable
          python3 enable_dynamic_island.py --status

        常用参数:
          --enable                 启动灵动岛（如未运行则启动应用）
          --disable                停用灵动岛、退出应用并移除登录自启动
          --autostart / --no-autostart   设置或关闭登录时自动启动
          --layout notch|below|classic   贴合刘海 / 刘海下方 / 经典位置
          --displays main|all|secondary  仅主屏 / 全部屏幕 / 仅副屏
          --demo <类型>            调试用界面演示（一般无需使用）
          --timer <秒>             开始一个计时器
          --brightness <0-100>     设置屏幕亮度（0-100）
          --stop-timer             取消计时器
          --stop-demos             停止全部演示
          --summon                 显示灵动岛 / 收起
          --collapse               收起
          --quit                   退出应用（保留登录自启动设置）
          --status                 查看运行状态、刘海尺寸、SIP 与系统通知权限状态
          --open-notification-settings  打开“完全磁盘访问权限”设置页面（用于读取系统通知）
          --open-accessibility-settings 打开“辅助功能”设置页面（用于实时读取通知横幅）
          --geometry               打印屏幕与刘海几何信息
          --snapshot-all <目录>    生成各形态界面预览图（PNG）
        """)
    }

    static func printGeometry() {
        let screens = ScreenGeometry.currentScreens()
        print("屏幕数量: \(screens.count)")
        for screen in screens {
            let frame = screen.frame
            let notchText: String
            if let nw = screen.notchWidth {
                notchText = String(format: "%.0f × %.0f pt", nw, screen.notchHeight)
            } else {
                notchText = "无刘海"
            }
            print("屏幕 id=\(screen.id) \(Int(frame.width))×\(Int(frame.height)) 主屏=\(screen.isMain) 菜单栏高=\(Int(screen.menuBarHeight)) 刘海=\(notchText)")
            for layout in [IslandLayout.notch, IslandLayout.below, IslandLayout.classic] {
                let eff = ScreenGeometry.effectiveLayout(requested: layout, screen: screen)
                if let compact = ScreenGeometry.spec(screen: screen, requestedLayout: layout, presentation: .compact, expandedKind: nil) {
                    print("  布局=\(layout.rawValue)(实际=\(eff)) 紧凑: \(Int(compact.frame.width))×\(Int(compact.frame.height)) @ (\(Int(compact.frame.minX)),\(Int(compact.frame.minY)))")
                }
                if let expanded = ScreenGeometry.spec(screen: screen, requestedLayout: layout, presentation: .expanded, expandedKind: .media) {
                    print("  布局=\(layout.rawValue) 展开媒体: \(Int(expanded.frame.width))×\(Int(expanded.frame.height)) @ (\(Int(expanded.frame.minX)),\(Int(expanded.frame.minY)))")
                }
            }
        }
    }

    static func printStatus() {
        let running = runningApplication()
        print("SIP 状态: \(SIPStatus.describe())")
        print("应用运行: \(running != nil ? "是 (pid \(running!.processIdentifier))" : "否")")
        print("登录自启动: \(LoginItem.isEnabled ? "已开启" : "未开启")")
        print("已安装应用: \(FileManager.default.fileExists(atPath: SupportPaths.installedApp.path) ? SupportPaths.installedApp.path : "未安装")")
        print("日志文件: \(SupportPaths.appLog.path)")
        print("当前设置: 布局=\(Settings.layout.title)，显示=\(Settings.displays.title)")
        if let data = try? Data(contentsOf: SupportPaths.stateFile),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let presentation = object["presentation"] as? String ?? "-"
            let kind = object["expandedKind"] as? String ?? "-"
            print("最近状态: 形态=\(presentation)，面板=\(kind)，SIP=\(object["sip"] ?? "-")，更新时间=\(object["updatedAt"] ?? "-")")
            if let screens = object["screens"] as? [[String: Any]] {
                for s in screens {
                    let w = (s["width"] as? NSNumber)?.doubleValue ?? 0
                    let h = (s["height"] as? NSNumber)?.doubleValue ?? 0
                    let nw = (s["notchWidth"] as? NSNumber)?.doubleValue
                    let nh = (s["notchHeight"] as? NSNumber)?.doubleValue ?? 0
                    let main = (s["isMain"] as? NSNumber)?.boolValue ?? false
                    let notch = nw.map { String(format: "%.0f×%.0f pt", $0, nh) } ?? "无"
                    print("  屏幕 \(Int(w))×\(Int(h)) 主屏=\(main) 刘海=\(notch)")
                }
            }
        }
        let sensors = PowerMonitor.readState()
        print("电池: \(sensors.available ? "\(sensors.level)%\(sensors.isCharging ? " 充电中" : "")" : "无内置电池")")
        if let data = try? Data(contentsOf: SupportPaths.stateFile),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = object["brightness"] as? NSNumber,
           (object["brightnessAvailable"] as? NSNumber)?.boolValue == true {
            print("屏幕亮度: \(Int((raw.doubleValue * 100).rounded()))%（支持调节）")
        } else {
            print("屏幕亮度: 当前显示器不支持调节")
        }
        let accessText: String
        if let data = try? Data(contentsOf: SupportPaths.stateFile),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = object["notificationAccess"] as? String,
           let access = NotificationAccess(rawValue: raw) {
            switch access {
            case .granted: accessText = "已启用（完全磁盘访问已授权）"
            case .needsPermission: accessText = "需要完全磁盘访问权限（使用 --open-notification-settings 打开设置）"
            case .unknown: accessText = "检测中"
            }
        } else {
            accessText = "检测中"
        }
        print("系统通知: \(accessText)")
        if let data = try? Data(contentsOf: SupportPaths.stateFile),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = object["accessibilityAccess"] as? String,
           let access = NotificationAccess(rawValue: raw) {
            let bannerText: String
            switch access {
            case .granted: bannerText = "已启用（辅助功能已授权，实时同步）"
            case .needsPermission: bannerText = "未授权（回退到数据库读取，约 5 秒延迟）"
            case .unknown: bannerText = "检测中"
            }
            print("实时通知: \(bannerText)")
        }
    }

    static func run(_ args: [String]) -> Int32 {
        var enable = false
        var disable = false
        var autostart: Bool? = nil
        var layout: IslandLayout? = nil
        var displays: DisplaysMode? = nil
        var demo: String? = nil
        var timer: Int? = nil
        var brightness: Int? = nil
        var summon = false
        var collapse = false
        var stopTimer = false
        var stopDemos = false
        var quit = false
        var status = false
        var openNotificationSettings = false
        var openAccessibilitySettingsFlag = false
        var inspectNotifications = false
        var watchNotifications = false
        var dumpNotificationAX = false
        var help = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--enable": enable = true
            case "--disable": disable = true
            case "--autostart": autostart = true
            case "--no-autostart": autostart = false
            case "--layout":
                if index + 1 < args.count {
                    index += 1
                    if let value = IslandLayout(rawValue: args[index]) { layout = value }
                    else { print("未知布局: \(args[index])"); return 1 }
                }
            case "--displays":
                if index + 1 < args.count {
                    index += 1
                    if let value = DisplaysMode(rawValue: args[index]) { displays = value }
                    else { print("未知显示模式: \(args[index])"); return 1 }
                }
            case "--demo":
                if index + 1 < args.count { index += 1; demo = args[index] }
            case "--timer":
                if index + 1 < args.count {
                    index += 1
                    if let value = Int(args[index]) { timer = value }
                    else { print("计时秒数无效: \(args[index])"); return 1 }
                }
            case "--brightness":
                if index + 1 < args.count {
                    index += 1
                    if let value = Int(args[index]), (0...100).contains(value) { brightness = value }
                    else { print("亮度数值无效（需为 0-100）: \(args[index])"); return 1 }
                }
            case "--summon": summon = true
            case "--collapse": collapse = true
            case "--stop-timer": stopTimer = true
            case "--stop-demos": stopDemos = true
            case "--quit": quit = true
            case "--status": status = true
            case "--open-notification-settings": openNotificationSettings = true
            case "--open-accessibility-settings": openAccessibilitySettingsFlag = true
            case "--inspect-notifications": inspectNotifications = true
            case "--watch-notifications": watchNotifications = true
            case "--dump-notification-ax": dumpNotificationAX = true
            case "--help", "-h": help = true
            default:
                break
            }
            index += 1
        }

        if help {
            printHelp()
            return 0
        }

        if inspectNotifications {
            print(NotificationMonitor.diagnosticDump())
            return 0
        }
        if watchNotifications {
            NotificationMonitor.watchDiagnostic()
            return 0
        }
        if dumpNotificationAX {
            NotificationMonitor.dumpNotificationCenterAX()
            return 0
        }

        if openAccessibilitySettingsFlag {
            let opened = openAccessibilitySettings()
            revealInstalledApp()
            print(opened ? "已打开“辅助功能”设置页面，并在访达中显示 DynamicEnabler.app。" : "无法自动打开辅助功能设置，请手动前往 系统设置 → 隐私与安全性 → 辅助功能。")
            return 0
        }

        if openNotificationSettings {
            let opened = openFullDiskAccessSettings()
            revealInstalledApp()
            if opened {
                print("已打开“完全磁盘访问权限”设置页面，并在访达中显示 DynamicEnabler.app。")
            } else {
                print("请手动打开：系统设置 → 隐私与安全性 → 完全磁盘访问权限")
            }
            print("请点击 + 添加 DynamicEnabler 并开启开关；授权后无需重启，几秒内自动生效。SIP 保持开启。")
            return 0
        }

        if let layout {
            Settings.layout = layout
            print("布局已保存为：\(layout.title)")
        }
        if let displays {
            Settings.displays = displays
            print("显示屏幕已保存为：\(displays.title)")
        }

        if let autostart {
            do {
                if autostart {
                    try LoginItem.enable()
                    print("登录时自动启动：已开启")
                } else {
                    LoginItem.disable()
                    print("登录时自动启动：已关闭")
                }
            } catch {
                print("设置登录自启动失败: \(error.localizedDescription)")
                return 1
            }
        }

        if disable {
            LoginItem.disable()
            if let app = runningApplication() {
                postCommand(["cmd": "quit"])
                let deadline = Date().addingTimeInterval(2.0)
                while Date() < deadline && !app.isTerminated {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
                if !app.isTerminated {
                    app.terminate()
                }
            }
            StateFile.markStopped()
            print("灵动岛已停用，登录自启动已移除。")
            return 0
        }

        let running = runningApplication()
        let wantsRun = enable || demo != nil || timer != nil || brightness != nil || summon || collapse || stopTimer || stopDemos || quit

        if running != nil {
            if enable { postCommand(["cmd": "enable"]) }
            if let layout { postCommand(["cmd": "set-layout", "layout": layout.rawValue]) }
            if let displays { postCommand(["cmd": "set-displays", "displays": displays.rawValue]) }
            if let demo { postCommand(["cmd": "demo", "kind": demo]) }
            if let timer { postCommand(["cmd": "timer", "seconds": timer, "expand": false]) }
            if let brightness { postCommand(["cmd": "set-brightness", "value": Double(brightness) / 100.0]) }
            if stopTimer { postCommand(["cmd": "stop-timer"]) }
            if stopDemos { postCommand(["cmd": "demo", "kind": "stop"]) }
            if summon { postCommand(["cmd": "show"]) }
            if collapse { postCommand(["cmd": "collapse"]) }
            if quit { postCommand(["cmd": "quit"]) }
            if wantsRun {
                print("已向运行中的 DynamicEnabler 发送指令。")
            } else if layout != nil || displays != nil || autostart != nil {
                print("设置已更新并应用。")
            }
        } else if wantsRun && !quit {
            do {
                _ = try LoginItem.ensureInstalled()
                var launchArgs = ["--agent"]
                if let demo { launchArgs += ["--initial-demo", demo] }
                if let timer { launchArgs += ["--initial-timer", String(timer)] }
                if let brightness { launchArgs += ["--initial-brightness", String(brightness)] }
                if summon { launchArgs += ["--initial-summon"] }
                let result = runProcess("/usr/bin/open", ["-g", "-n", "-a", SupportPaths.installedApp.path, "--args"] + launchArgs)
                if result.status != 0 {
                    print("启动失败: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
                    return 1
                }
                print("DynamicEnabler 已启动（SIP 保持开启）。")
            } catch {
                print("安装应用失败: \(error.localizedDescription)")
                return 1
            }
        } else if quit {
            print("DynamicEnabler 当前未运行。")
        }

        if status {
            printStatus()
        }
        return 0
    }
}
