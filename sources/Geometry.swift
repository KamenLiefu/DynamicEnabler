import AppKit
import CoreGraphics

/// 投屏 / 镜像环境检测与内置屏选择
enum DisplayEnvironment {
    static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var actual: UInt32 = 0
        guard CGGetOnlineDisplayList(count, &ids, &actual) == .success else {
            return [CGMainDisplayID()]
        }
        return Array(ids.prefix(Int(actual)))
    }

    /// 是否存在处于镜像状态的非内置显示器（AirPlay 投屏 / 投影仪镜像）
    static func isMirroringToExternalDisplay() -> Bool {
        onlineDisplayIDs().contains { id in
            CGDisplayIsBuiltin(id) == 0 && CGDisplayIsInMirrorSet(id) != 0
        }
    }

    /// 亮度控制优先使用内置显示屏，避免 AirPlay 虚拟屏成为主屏后读取失败
    static func preferredBrightnessDisplayID() -> CGDirectDisplayID {
        let ids = onlineDisplayIDs()
        if let builtin = ids.first(where: { CGDisplayIsBuiltin($0) != 0 }) {
            return builtin
        }
        return CGMainDisplayID()
    }
}

struct ScreenInfo: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let menuBarHeight: CGFloat
    let notchWidth: CGFloat?
    let notchHeight: CGFloat
    let isMain: Bool

    var hasNotch: Bool { notchWidth != nil }

    var physicalNotchRect: CGRect? {
        guard let notchWidth else { return nil }
        let x = frame.minX + (frame.width - notchWidth) / 2
        return CGRect(x: x, y: frame.maxY - notchHeight, width: notchWidth, height: notchHeight)
    }
}

enum ScreenGeometry {
    static let compactSide: CGFloat = 86
    static let minimalBubble = CGSize(width: 36, height: 26)
    static let minimalGap: CGFloat = 5
    static let compactHeightExtra: CGFloat = 6
    static let floatingGapBelowMenuBar: CGFloat = 5
    static let expandedHeaderHeight: CGFloat = 32

    static func currentScreens() -> [ScreenInfo] {
        let mainID = CGMainDisplayID()
        let screens = NSScreen.screens.map { screen -> ScreenInfo in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let id = number?.uint32Value ?? 0
            let safeTop = screen.safeAreaInsets.top
            var notchWidth: CGFloat? = nil
            if safeTop > 0,
               let left = screen.auxiliaryTopLeftArea,
               let right = screen.auxiliaryTopRightArea,
               right.minX > left.maxX {
                notchWidth = (right.minX - left.maxX).rounded(.toNearestOrAwayFromZero)
            } else if safeTop > 0 {
                // 没有给出左右辅助区域时，按常见刘海宽度回退
                notchWidth = 185
            }
            let menuHeight: CGFloat
            if safeTop > 0 {
                menuHeight = safeTop
            } else {
                menuHeight = max(24, (screen.frame.maxY - screen.visibleFrame.maxY))
            }
            return ScreenInfo(id: id,
                              frame: screen.frame,
                              menuBarHeight: menuHeight,
                              notchWidth: notchWidth,
                              notchHeight: safeTop > 0 ? safeTop : 32,
                              isMain: id == mainID)
        }
        return screens.sorted { ($0.isMain ? 0 : 1, $0.frame.minX) < ($1.isMain ? 0 : 1, $1.frame.minX) }
    }

    static func effectiveLayout(requested: IslandLayout, screen: ScreenInfo) -> EffectiveLayout {
        if requested == .classic { return .classic }
        guard screen.hasNotch else { return .classic }
        return requested == .below ? .below : .notch
    }

    /// 展开面板中，除刘海顶部横带之外的内容高度
    static func contentHeight(for kind: ExpandedKind) -> CGFloat {
        switch kind {
        case .overview: return 72
        case .media: return 152
        case .timer: return 116
        case .timerFinished: return 108
        case .charging: return 118
        case .volume: return 104
        case .brightness: return 104
        case .recording: return 70
        case .airdrop: return 84
        case .notification: return 112
        case .call: return 124
        case .focus: return 88
        case .privacy: return 92
        case .airpods: return 100
        case .lowBattery: return 94
        case .hotspot: return 88
        }
    }

    /// 贴合刘海布局下，展开面板两侧各留出的宽度（避免内容被刘海挡住）
    static func sideWidth(for kind: ExpandedKind) -> CGFloat {
        switch kind {
        case .overview: return 118
        case .media: return 118
        case .timer: return 112
        case .timerFinished: return 112
        case .charging: return 104
        case .volume: return 98
        case .recording: return 112
        case .airdrop: return 112
        case .notification: return 118
        case .brightness: return 98
        case .call: return 116
        case .focus: return 104
        case .privacy: return 108
        case .airpods: return 104
        case .lowBattery: return 104
        case .hotspot: return 104
        }
    }

    static func floatingWidth(for kind: ExpandedKind) -> CGFloat {
        switch kind {
        case .overview: return 400
        case .media: return 400
        case .timer: return 380
        case .timerFinished: return 380
        case .charging: return 380
        case .volume: return 360
        case .recording: return 380
        case .airdrop: return 380
        case .notification: return 400
        case .brightness: return 360
        case .call: return 420
        case .focus: return 360
        case .privacy: return 360
        case .airpods: return 380
        case .lowBattery: return 380
        case .hotspot: return 380
        }
    }

    /// 鼠标悬停触发显示的热区（隐藏状态下无可见窗口时使用）
    static func hiddenHoverRect(screen: ScreenInfo, requestedLayout: IslandLayout) -> CGRect {
        let eff = effectiveLayout(requested: requestedLayout, screen: screen)
        let top = screen.frame.maxY
        let cx = screen.frame.midX
        if (eff == .notch || eff == .below), screen.hasNotch, let nw = screen.notchWidth {
            let width = nw + 64
            let height = screen.notchHeight + 8
            return CGRect(x: cx - width / 2, y: top - height, width: width, height: height)
        }
        let compactSize = CGSize(width: 236, height: 38)
        let y = top - screen.menuBarHeight - floatingGapBelowMenuBar - compactSize.height
        return CGRect(x: cx - 150, y: y - 6, width: 300, height: compactSize.height + 12)
    }

    static func spec(screen: ScreenInfo,
                     requestedLayout: IslandLayout,
                     presentation: IslandPresentation,
                     expandedKind: ExpandedKind?) -> WindowSpec? {
        guard presentation != .hidden else { return nil }
        let eff = effectiveLayout(requested: requestedLayout, screen: screen)
        let top = screen.frame.maxY
        let cx = screen.frame.midX
        let physicalNotchW = screen.notchWidth
        let physicalNotchH = screen.notchHeight
        let menuH = screen.menuBarHeight

        func makeSpec(frame: CGRect, shape: IslandShapeKind, band: CGFloat, kind: ExpandedKind?) -> WindowSpec {
            WindowSpec(screenID: screen.id,
                       screenFrame: screen.frame,
                       effectiveLayout: eff,
                       physicalHasNotch: screen.hasNotch,
                       notchWidth: physicalNotchW,
                       notchHeight: physicalNotchH,
                       menuBarHeight: menuH,
                       presentation: presentation,
                       expandedKind: kind,
                       frame: frame,
                       size: frame.size,
                       shape: shape,
                       notchBandHeight: band)
        }

        switch presentation {
        case .hidden:
            return nil

        case .minimal:
            if eff == .notch, screen.hasNotch, let nw = physicalNotchW {
                let size = minimalBubble
                let x = cx + nw / 2 + minimalGap
                let frame = CGRect(x: x, y: top - 3 - size.height, width: size.width, height: size.height)
                return makeSpec(frame: frame, shape: .floating(cornerRadius: size.height / 2), band: 0, kind: nil)
            } else {
                let size = CGSize(width: 72, height: 30)
                let y = top - menuH - floatingGapBelowMenuBar - size.height
                let frame = CGRect(x: cx - size.width / 2, y: y, width: size.width, height: size.height)
                return makeSpec(frame: frame, shape: .floating(cornerRadius: 15), band: 0, kind: nil)
            }

        case .compact:
            if eff == .notch || eff == .below {
                if screen.hasNotch, let nw = physicalNotchW {
                    let h = physicalNotchH + compactHeightExtra
                    let size = CGSize(width: nw + compactSide * 2, height: h)
                    let frame = CGRect(x: cx - size.width / 2, y: top - h, width: size.width, height: h)
                    return makeSpec(frame: frame, shape: .notchFlush(bottomRadius: h / 2), band: 0, kind: nil)
                }
            }
            // 经典位置：悬浮在菜单栏下方
            let size = CGSize(width: 236, height: 38)
            let y = top - menuH - floatingGapBelowMenuBar - size.height
            let frame = CGRect(x: cx - size.width / 2, y: y, width: size.width, height: size.height)
            return makeSpec(frame: frame, shape: .floating(cornerRadius: 19), band: 0, kind: nil)

        case .expanded:
            let kind = expandedKind ?? .overview
            let contentH = contentHeight(for: kind)
            if eff == .notch, screen.hasNotch, let nw = physicalNotchW {
                let side = sideWidth(for: kind)
                let size = CGSize(width: nw + side * 2, height: physicalNotchH + contentH)
                let frame = CGRect(x: cx - size.width / 2, y: top - size.height, width: size.width, height: size.height)
                return makeSpec(frame: frame, shape: .notchFlush(bottomRadius: 34), band: physicalNotchH, kind: kind)
            } else if eff == .below, screen.hasNotch {
                let w = floatingWidth(for: kind)
                let size = CGSize(width: w, height: expandedHeaderHeight + contentH)
                let y = top - physicalNotchH - 8 - size.height
                let frame = CGRect(x: cx - w / 2, y: y, width: w, height: size.height)
                return makeSpec(frame: frame, shape: .floating(cornerRadius: 28), band: 0, kind: kind)
            } else {
                let w = floatingWidth(for: kind)
                let size = CGSize(width: w, height: expandedHeaderHeight + contentH)
                let y = top - menuH - floatingGapBelowMenuBar - size.height
                let frame = CGRect(x: cx - w / 2, y: y, width: w, height: size.height)
                return makeSpec(frame: frame, shape: .floating(cornerRadius: 28), band: 0, kind: kind)
            }
        }
    }
}
