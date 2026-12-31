import AppKit
import SwiftUI

// MARK: - 设置项

enum IslandLayout: String, CaseIterable, Equatable {
    case notch
    case below
    case classic

    var title: String {
        switch self {
        case .notch: return "贴合刘海"
        case .below: return "刘海下方"
        case .classic: return "经典位置"
        }
    }

    var detail: String {
        switch self {
        case .notch: return "展开面板从屏幕顶部向下包裹刘海"
        case .below: return "展开面板显示在刘海下方"
        case .classic: return "灵动岛显示在菜单栏下方"
        }
    }
}

enum DisplaysMode: String, CaseIterable, Equatable {
    case main
    case all
    case secondary

    var title: String {
        switch self {
        case .main: return "仅主屏幕"
        case .all: return "所有屏幕"
        case .secondary: return "仅副屏幕"
        }
    }
}

enum EffectiveLayout: Equatable {
    case notch
    case below
    case classic
}

// MARK: - 灵动岛状态

enum IslandPresentation: Equatable {
    case hidden
    case minimal
    case compact
    case expanded
}

enum ExpandedKind: String, Equatable, CaseIterable {
    case overview
    case media
    case timer
    case timerFinished
    case charging
    case volume
    case recording
    case airdrop
    case notification
    case brightness
    case call
    case focus
    case privacy
    case airpods
    case lowBattery
    case hotspot

    var title: String {
        switch self {
        case .overview: return "灵动岛"
        case .media: return "正在播放"
        case .timer: return "计时器"
        case .timerFinished: return "计时完成"
        case .charging: return "电池"
        case .volume: return "音量"
        case .recording: return "屏幕录制"
        case .airdrop: return "隔空投送"
        case .notification: return "通知"
        case .brightness: return "亮度"
        case .call: return "通话"
        case .focus: return "专注模式"
        case .privacy: return "隐私指示"
        case .airpods: return "AirPods"
        case .lowBattery: return "低电量"
        case .hotspot: return "个人热点"
        }
    }
}

// MARK: - 系统通知

enum NotificationAccess: String, Equatable {
    case unknown
    case granted
    case needsPermission

    var title: String {
        switch self {
        case .unknown: return "检测中"
        case .granted: return "已启用"
        case .needsPermission: return "需要完全磁盘访问权限"
        }
    }
}

struct NotificationItem: Equatable, Identifiable {
    var id: String
    var bundleIdentifier: String
    var appName: String
    var title: String
    var subtitle: String
    var body: String
    var deliveredAt: Date
    var appIcon: NSImage? = nil

    static func == (lhs: NotificationItem, rhs: NotificationItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.bundleIdentifier == rhs.bundleIdentifier &&
        lhs.appName == rhs.appName &&
        lhs.title == rhs.title &&
        lhs.subtitle == rhs.subtitle &&
        lhs.body == rhs.body &&
        lhs.deliveredAt == rhs.deliveredAt
    }
}

// MARK: - 活动数据

struct MediaState: Equatable {
    var hasInfo: Bool = false
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var duration: Double = 0
    var elapsed: Double = 0
    var rate: Double = 0
    var isPlaying: Bool = false
    var artworkID: String = ""
    var artwork: NSImage? = nil
    var lastPlayingAt: Date? = nil
    var isDemo: Bool = false

    static func == (lhs: MediaState, rhs: MediaState) -> Bool {
        lhs.hasInfo == rhs.hasInfo &&
        lhs.title == rhs.title &&
        lhs.artist == rhs.artist &&
        lhs.album == rhs.album &&
        lhs.duration == rhs.duration &&
        lhs.elapsed == rhs.elapsed &&
        lhs.rate == rhs.rate &&
        lhs.isPlaying == rhs.isPlaying &&
        lhs.artworkID == rhs.artworkID &&
        lhs.lastPlayingAt == rhs.lastPlayingAt &&
        lhs.isDemo == rhs.isDemo
    }
}

struct TimerState: Equatable {
    var total: TimeInterval = 0
    var endDate: Date? = nil
    var pausedRemaining: TimeInterval? = nil
    var isPaused: Bool = false
    var finished: Bool = false
    var finishedAt: Date? = nil
    var label: String = "计时器"

    var isActive: Bool {
        endDate != nil || pausedRemaining != nil || finished
    }

    func remaining(at now: Date) -> TimeInterval {
        if finished { return 0 }
        if let pausedRemaining { return pausedRemaining }
        if let endDate { return max(0, endDate.timeIntervalSince(now)) }
        return 0
    }

    var progress: Double {
        guard total > 0 else { return 0 }
        if finished { return 1 }
        if let pausedRemaining { return min(1, max(0, 1 - pausedRemaining / total)) }
        if let endDate {
            let rem = max(0, endDate.timeIntervalSinceNow)
            return min(1, max(0, 1 - rem / total))
        }
        return 0
    }
}

struct BatteryState: Equatable {
    var available: Bool = false
    var level: Int = 0
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var isCharged: Bool = false
    var timeToFull: Int? = nil
}

struct RecordingState: Equatable {
    var startedAt: Date
    var isDemo: Bool = false
    var isPaused: Bool = false
    var pausedAt: Date? = nil
    var pausedDuration: TimeInterval = 0

    func elapsed(at now: Date = Date()) -> TimeInterval {
        if isPaused, let pausedAt {
            return max(0, pausedAt.timeIntervalSince(startedAt) - pausedDuration)
        }
        return max(0, now.timeIntervalSince(startedAt) - pausedDuration)
    }

    mutating func setPaused(_ paused: Bool, now: Date = Date()) {
        if paused == isPaused { return }
        if paused {
            isPaused = true
            pausedAt = now
        } else {
            isPaused = false
            if let pausedAt {
                pausedDuration += max(0, now.timeIntervalSince(pausedAt))
            }
            pausedAt = nil
        }
    }
}

struct CallState: Equatable {
    enum Phase: Equatable {
        case incoming
        case active
    }

    var appName: String
    var bundleID: String
    var caller: String
    var callType: String
    var phase: Phase
    var startedAt: Date? = nil
    var isMuted: Bool = false
    var speakerOn: Bool = false
    var isVideo: Bool = false
    var pid: pid_t = 0
}

enum CallAction {
    case accept
    case hangup
    case mute
    case speaker
}

struct FocusState: Equatable {
    var active: Bool = false
    var name: String = "专注模式"
    var symbol: String = "moon.fill"
}

struct PrivacyState: Equatable {
    var camera: Bool = false
    var microphone: Bool = false
    var active: Bool { camera || microphone }
}

struct AirDropState: Equatable {
    var sender: String = "iPhone"
    var message: String = "来自 iPhone 的 1 个项目"
}

struct TransientActivity: Equatable {
    var expandedKind: ExpandedKind
    var expiresAt: Date
    var minimal: Bool = false
    var message: String? = nil
    var battery: BatteryState? = nil
    var isDemo: Bool = false
}

// MARK: - 可点击控件

enum ControlID: String, Hashable {
    case collapse
    case previous
    case playPause
    case next
    case progress
    case timerPause
    case timerCancel
    case dismissFinished
    case volumeMute
    case volumeSlider
    case pauseRecording
    case stopRecording
    case airdropAccept
    case dismissNotification
    case brightnessSlider
    case openBrightness
    case openVolume
    case openNotificationPrivacy
    case callAccept
    case callHangup
    case callMute
    case callSpeaker
    case updateAction
}

// MARK: - 窗口外观描述

enum IslandShapeKind: Equatable {
    /// 顶部与屏幕边缘齐平，仅底部有圆角（贴合实体刘海）
    case notchFlush(bottomRadius: CGFloat)
    /// 四角圆角，悬浮在菜单栏下方
    case floating(cornerRadius: CGFloat)
}

struct WindowSpec: Equatable {
    let screenID: CGDirectDisplayID
    let screenFrame: CGRect
    let effectiveLayout: EffectiveLayout
    let physicalHasNotch: Bool
    let notchWidth: CGFloat?
    let notchHeight: CGFloat
    let menuBarHeight: CGFloat
    let presentation: IslandPresentation
    let expandedKind: ExpandedKind?
    let frame: CGRect
    let size: CGSize
    let shape: IslandShapeKind
    /// 顶部为实体刘海预留的黑边高度（仅贴合刘海的展开态非零）
    let notchBandHeight: CGFloat

    var physicalNotchRect: CGRect? {
        guard let notchWidth, notchWidth > 0 else { return nil }
        let x = screenFrame.minX + (screenFrame.width - notchWidth) / 2
        return CGRect(x: x, y: screenFrame.maxY - notchHeight, width: notchWidth, height: notchHeight)
    }
}
