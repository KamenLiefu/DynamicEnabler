import AppKit
import SwiftUI

struct SnapshotScene: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec
    let canvasSize: CGSize

    var body: some View {
        let screenOriginX = spec.screenFrame.minX
        let screenTop = spec.screenFrame.maxY
        let islandLeft = spec.frame.minX - screenOriginX
        let islandTop = screenTop - spec.frame.maxY
        ZStack(alignment: .topLeading) {
            wallpaper
            menuBarChrome
            physicalNotchBacking
            IslandView(model: model, store: store)
                .frame(width: spec.size.width, height: spec.size.height)
                .offset(x: islandLeft, y: islandTop)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .clipped()
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.06, green: 0.10, blue: 0.24),
                                    Color(red: 0.18, green: 0.15, blue: 0.38),
                                    Color(red: 0.46, green: 0.24, blue: 0.36),
                                    Color(red: 0.82, green: 0.45, blue: 0.32)],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
            Circle()
                .fill(Color(red: 0.30, green: 0.55, blue: 0.95).opacity(0.35))
                .frame(width: 420, height: 420)
                .blur(radius: 90)
                .offset(x: 250, y: -60)
            Circle()
                .fill(Color(red: 0.95, green: 0.42, blue: 0.55).opacity(0.30))
                .frame(width: 380, height: 380)
                .blur(radius: 80)
                .offset(x: 1020, y: 60)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .frame(width: 520, height: 190)
                .offset(x: canvasSize.width / 2 - 260, y: 200)
                .overlay(
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.18)).frame(width: 160, height: 10)
                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.10)).frame(width: 320, height: 8)
                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.10)).frame(width: 280, height: 8)
                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.10)).frame(width: 340, height: 8)
                    }
                    .padding(24),
                    alignment: .topLeading
                )
                .offset(y: 200)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    private var menuBarChrome: some View {
        ZStack {
            LinearGradient(colors: [Color.black.opacity(0.28), Color.black.opacity(0.05)], startPoint: .top, endPoint: .bottom)
                .frame(width: canvasSize.width, height: 32)
            HStack(spacing: 16) {
                Image(systemName: "apple.logo").font(.system(size: 13, weight: .medium))
                Text("访达").fontWeight(.semibold)
                Text("文件"); Text("编辑"); Text("显示"); Text("前往"); Text("窗口"); Text("帮助")
                Spacer()
            }
            .font(.system(size: 13))
            .foregroundColor(.white.opacity(0.88))
            .padding(.leading, 18)
            .frame(width: canvasSize.width - 280, height: 32, alignment: .leading)
            HStack(spacing: 14) {
                Image(systemName: "wifi").font(.system(size: 12, weight: .semibold))
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                Image(systemName: "control").font(.system(size: 12, weight: .semibold))
                Image(systemName: "battery.75percent").font(.system(size: 13, weight: .semibold))
                Text("12月30日 周三 09:41").font(.system(size: 12.5, weight: .medium))
            }
            .foregroundColor(.white.opacity(0.88))
            .frame(width: canvasSize.width - 30, height: 32, alignment: .trailing)
        }
        .frame(width: canvasSize.width, height: 32, alignment: .top)
    }

    @ViewBuilder
    private var physicalNotchBacking: some View {
        if let nw = spec.notchWidth, spec.physicalHasNotch {
            UnevenRoundedRectangle(topLeadingRadius: 0,
                                   bottomLeadingRadius: 10,
                                   bottomTrailingRadius: 10,
                                   topTrailingRadius: 0,
                                   style: .continuous)
                .fill(Color.black)
                .frame(width: nw, height: spec.notchHeight)
                .offset(x: canvasSize.width / 2 - nw / 2, y: 0)
        }
    }
}

enum SnapshotRenderer {
    @MainActor static func renderAll(to directory: URL) {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let screens = ScreenGeometry.currentScreens()
        guard let mainScreen = screens.first(where: { $0.isMain }) ?? screens.first else {
            print("无法获取屏幕信息")
            return
        }
        let canvasWidth = max(1200, mainScreen.frame.width)
        let canvasSize = CGSize(width: canvasWidth, height: 316)

        typealias SceneBuilder = (IslandModel) -> Void
        let scenes: [(String, IslandLayout, SceneBuilder)] = [
            ("01_compact_media", .notch, { model in model.startDemoMedia(expanded: false) }),
            ("02_minimal_paused", .notch, { model in model.startDemoMedia(expanded: false, paused: true) }),
            ("03_expanded_media", .notch, { model in model.startDemoMedia(expanded: true) }),
            ("04_expanded_overview", .notch, { model in model.transient = nil; model.summon(kind: .overview) }),
            ("05_expanded_timer", .notch, { model in model.startTimer(seconds: 300, expand: true) }),
            ("06_expanded_charging", .notch, { model in model.startDemoCharging(expanded: true) }),
            ("07_expanded_volume", .notch, { model in model.startDemoVolume(expanded: true) }),
            ("08_expanded_recording", .notch, { model in model.startDemoRecording(expanded: true) }),
            ("09_expanded_airdrop", .notch, { model in model.startDemoAirDrop(expanded: true) }),
            ("10_compact_volume", .notch, { model in model.startDemoVolume(expanded: false) }),
            ("11_classic_compact_media", .classic, { model in model.startDemoMedia(expanded: false) }),
            ("12_below_expanded_media", .below, { model in model.startDemoMedia(expanded: true) }),
            ("13_expanded_notification", .notch, { model in model.transient = nil; model.startDemoNotification() }),
            ("14_expanded_brightness", .notch, { model in
                model.notifications.removeAll()
                model.applyInitialBrightness(level: 0.68, available: true)
                model.transient = TransientActivity(expandedKind: .brightness, expiresAt: Date().addingTimeInterval(15))
                model.expandedKind = .brightness
                model.isExpanded = true
            }),
            ("15_expanded_call_incoming", .notch, { model in
                model.applyCall(CallState(appName: "微信", bundleID: "com.tencent.xinWeChat", caller: "张三", callType: "语音通话", phase: .incoming, isVideo: false))
            }),
            ("16_expanded_call_active", .notch, { model in
                model.applyCall(CallState(appName: "FaceTime 通话", bundleID: "com.apple.FaceTime", caller: "李四", callType: "视频通话", phase: .active, startedAt: Date().addingTimeInterval(-65), isVideo: true))
                model.showCallActions()
            }),
            ("17_compact_call_active", .notch, { model in
                model.applyCall(CallState(appName: "微信", bundleID: "com.tencent.xinWeChat", caller: "张三", callType: "语音通话", phase: .active, startedAt: Date().addingTimeInterval(-72)))
            }),
            ("18_expanded_focus", .notch, { model in
                model.applyFocus(FocusState(active: true, name: "工作"))
                model.summon(kind: .focus)
            }),
            ("19_expanded_privacy", .notch, { model in
                model.applyCameraInUse(true)
                model.applyMicrophoneInUse(true)
                model.summon(kind: .privacy)
            }),
            ("20_compact_privacy", .notch, { model in
                model.applyMicrophoneInUse(true)
            }),
            ("21_expanded_airpods", .notch, { model in
                model.showAirPodsConnected(name: "AirPods Pro")
                model.summon(kind: .airpods)
            }),
            ("22_compact_airpods", .notch, { model in
                model.showAirPodsConnected(name: "AirPods Pro")
            }),
            ("23_expanded_low_battery", .notch, { model in
                let low = BatteryState(available: true, level: 18, isCharging: false, isPluggedIn: false, isCharged: false, timeToFull: nil)
                model.applyInitialBattery(low)
                model.transient = TransientActivity(expandedKind: .lowBattery, expiresAt: Date().addingTimeInterval(15), battery: low)
                model.expandedKind = .lowBattery
                model.isExpanded = true
            }),
            ("24_expanded_hotspot", .notch, { model in
                model.applyHotspot(active: true, name: "iPhone 个人热点")
                model.summon(kind: .hotspot)
            }),
            ("25_expanded_recording_real", .notch, { model in
                model.applyExternalRecording(active: true)
                model.summon(kind: .recording)
            })
        ]

        for (name, layout, builder) in scenes {
            let model = IslandModel()
            model.screenInfos = screens
            model.layout = layout
            model.displaysMode = .main
            model.enabled = true
            model.animationPhase = 0.32
            model.applyInitialVolume(level: 0.33, muted: false)
            model.applyInitialBattery(PowerMonitor.readState())
            model.applyInitialBrightness(level: 0.68, available: true)
            builder(model)
            model.recompute()
            guard let spec = model.specs[mainScreen.id] ?? model.specs.values.first else {
                print("跳过 \(name): 无窗口规格")
                continue
            }
            let store = WindowSpecStore(spec: spec)
            let scene = SnapshotScene(model: model, store: store, spec: spec, canvasSize: canvasSize)
            let renderer = ImageRenderer(content: scene)
            renderer.proposedSize = ProposedViewSize(canvasSize)
            renderer.scale = 1.5
            renderer.isOpaque = true
            guard let cgImage = renderer.cgImage else {
                print("渲染失败: \(name)")
                continue
            }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                print("PNG 编码失败: \(name)")
                continue
            }
            let url = directory.appendingPathComponent("\(name).png")
            do {
                try data.write(to: url, options: .atomic)
                print("写出: \(url.path) (\(spec.presentation) \(spec.expandedKind?.rawValue ?? ""))")
            } catch {
                print("写入失败 \(name): \(error.localizedDescription)")
            }
        }
    }
}
