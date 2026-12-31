import AppKit
import Combine
import SwiftUI

final class IslandModel: ObservableObject {
    @Published private(set) var presentation: IslandPresentation = .hidden
    @Published var expandedKind: ExpandedKind = .overview
    @Published var isExpanded: Bool = false
    @Published var media = MediaState()
    @Published var lyrics: [LyricLine] = []
    @Published var lyricsStatus: LyricsStatus = .idle
    @Published var lyricsTrackKey: String = ""
    @Published var timer = TimerState()
    @Published var battery = BatteryState()
    @Published var projectionActive: Bool = false
    @Published var volume: Double = 0.5
    @Published var muted: Bool = false
    @Published var brightness: Double = 0.5
    @Published var brightnessAvailable: Bool = false
    @Published var recording: RecordingState? = nil
    @Published var airDrop: AirDropState? = nil
    @Published var transient: TransientActivity? = nil
    @Published var call: CallState? = nil
    @Published var focus = FocusState()
    @Published var privacy = PrivacyState()
    @Published var hotspotActive: Bool = false
    @Published var hotspotName: String = ""
    @Published var callActionsVisible: Bool = false
    @Published var timerActionsVisible: Bool = false
    @Published var notifications: [NotificationItem] = []
    @Published var update = UpdateState()
    @Published var notificationPermission: NotificationAccess = .unknown
    @Published var accessibilityAccess: NotificationAccess = .unknown
    @Published var layout: IslandLayout = .notch
    @Published var displaysMode: DisplaysMode = .main
    @Published var enabled: Bool = true
    @Published var screenInfos: [ScreenInfo] = []
    @Published private(set) var specs: [CGDirectDisplayID: WindowSpec] = [:]
    @Published var animationPhase: Double = 0
    @Published var pressedControl: ControlID? = nil

    var mediaToggleHandler: (() -> Void)?
    var mediaNextHandler: (() -> Void)?
    var mediaPreviousHandler: (() -> Void)?
    var mediaSeekHandler: ((Double) -> Void)?
    var volumeApplyHandler: ((Double, Bool) -> Void)?
    var brightnessApplyHandler: ((Double) -> Void)?
    var callActionHandler: ((CallAction) -> Void)?
    var onTransientEnded: ((ExpandedKind) -> Void)?

    private var demoMediaUntil: Date? = nil
    private var notificationAutoCollapseAt: Date? = nil
    private var lastNotifiedPresentation: IslandPresentation = .hidden
    private var lastProgressUpdate = Date()
    private var lastAnimationTick = Date()
    private var lastIncomingElapsed: Double? = nil
    private var mediaSeekHoldUntil: Date? = nil
    private var mediaPlayHoldUntil: Date? = nil
    private var callAutoCollapseAt: Date? = nil
    private var lowBatteryAlerted = false

    // MARK: - 查询

    func activeTransient(at now: Date = Date()) -> TransientActivity? {
        guard let t = transient, t.expiresAt > now else { return nil }
        return t
    }

    var privacyActive: Bool { privacy.active }

    func defaultExpandedKind(at now: Date = Date()) -> ExpandedKind {
        if let t = activeTransient(at: now) { return t.expandedKind }
        if call != nil { return .call }
        if recording != nil { return .recording }
        if timer.finished { return .timerFinished }
        if timer.isActive { return .timer }
        if media.hasInfo && (media.isPlaying || isWithinPauseGrace(now)) { return .media }
        if privacyActive { return .privacy }
        if hotspotActive { return .hotspot }
        if focus.active { return .focus }
        return .overview
    }

    private func isWithinPauseGrace(_ now: Date) -> Bool {
        guard let last = media.lastPlayingAt else { return false }
        return now.timeIntervalSince(last) < 12
    }

    var compactKind: ExpandedKind? {
        let now = Date()
        if let t = activeTransient(at: now) { return t.expandedKind }
        if call != nil { return .call }
        if recording != nil { return .recording }
        if timer.finished || timer.isActive { return timer.finished ? .timerFinished : .timer }
        if media.hasInfo { return .media }
        if privacyActive { return .privacy }
        if hotspotActive { return .hotspot }
        if focus.active { return .focus }
        return nil
    }

    // MARK: - 核心重算

    func recompute() {
        let now = Date()
        let activeTransient = activeTransient(at: now)

        var newPresentation: IslandPresentation
        if !enabled {
            newPresentation = .hidden
        } else if isExpanded {
            newPresentation = .expanded
        } else if let activeTransient {
            newPresentation = activeTransient.minimal ? .minimal : .compact
        } else if call != nil {
            newPresentation = .compact
        } else if timer.isActive {
            newPresentation = .compact
        } else if media.hasInfo && media.isPlaying {
            newPresentation = .compact
        } else if media.hasInfo && isWithinPauseGrace(now) {
            newPresentation = .minimal
        } else if recording != nil {
            newPresentation = .compact
        } else if privacyActive || hotspotActive || focus.active {
            newPresentation = .compact
        } else {
            newPresentation = .hidden
        }

        if isExpanded {
            switch expandedKind {
            case .media:
                if !media.hasInfo { expandedKind = .overview }
            case .timer, .timerFinished:
                if !timer.isActive { expandedKind = .overview }
            case .recording:
                if recording == nil { expandedKind = .overview }
            case .notification:
                if notifications.isEmpty { expandedKind = .overview }
            case .call:
                if call == nil { expandedKind = .overview }
            case .focus:
                if !focus.active { expandedKind = .overview }
            case .privacy:
                if !privacyActive { expandedKind = .overview }
            case .airpods:
                if activeTransient?.expandedKind != .airpods { expandedKind = .overview }
            case .lowBattery:
                if activeTransient?.expandedKind != .lowBattery { expandedKind = .overview }
            case .hotspot:
                if !hotspotActive && activeTransient?.expandedKind != .hotspot { expandedKind = .overview }
            default:
                break
            }
        }

        if presentation != newPresentation {
            presentation = newPresentation
        }
        if lastNotifiedPresentation != newPresentation {
            lastNotifiedPresentation = newPresentation
            Log.write("形态变化: \(describe(newPresentation))" + (newPresentation == .expanded ? "（\(expandedKind.title)）" : ""))
        }

        var newSpecs: [CGDirectDisplayID: WindowSpec] = [:]
        if newPresentation != .hidden {
            let screens = screenInfos.isEmpty ? ScreenGeometry.currentScreens() : screenInfos
            var targets = screens.filter { screen in
                switch displaysMode {
                case .main: return screen.isMain
                case .all: return true
                case .secondary: return !screen.isMain
                }
            }
            if targets.isEmpty, displaysMode == .main, let first = screens.first {
                targets = [first]
            }
            for screen in targets {
                if let spec = ScreenGeometry.spec(screen: screen,
                                                  requestedLayout: layout,
                                                  presentation: newPresentation,
                                                  expandedKind: newPresentation == .expanded ? expandedKind : nil) {
                    newSpecs[screen.id] = spec
                }
            }
        }
        if specs != newSpecs {
            specs = newSpecs
        }
    }

    private func describe(_ p: IslandPresentation) -> String {
        switch p {
        case .hidden: return "隐藏"
        case .minimal: return "精简形态"
        case .compact: return "紧凑形态"
        case .expanded: return "展开形态"
        }
    }

    // MARK: - 定时刷新（由控制器每 0.25 秒调用）

    func tick(now: Date = Date()) {
        if let until = demoMediaUntil, now >= until {
            demoMediaUntil = nil
            if media.isDemo {
                media = MediaState()
                clearLyrics()
                if expandedKind == .media { expandedKind = .overview }
                Log.write("演示媒体已结束")
            }
        }

        if timer.isActive && !timer.finished && timer.endDate != nil && timer.remaining(at: now) <= 0 {
            timer.finished = true
            timer.finishedAt = now
            timer.endDate = nil
            timer.pausedRemaining = nil
            timer.isPaused = false
            expandedKind = .timerFinished
            isExpanded = true
            NSSound(named: NSSound.Name("Glass"))?.play()
            Log.write("计时结束")
        }

        if timer.finished, let finishedAt = timer.finishedAt, now.timeIntervalSince(finishedAt) > 10, expandedKind == .timerFinished {
            timer = TimerState()
            isExpanded = false
            expandedKind = .overview
        }

        if expandedKind == .notification, let until = notificationAutoCollapseAt, now >= until {
            dismissCurrentNotification(auto: true)
        }

        if isExpanded, expandedKind == .call, !callActionsVisible, call?.phase == .active, let until = callAutoCollapseAt, now >= until {
            callAutoCollapseAt = nil
            isExpanded = false
            expandedKind = .overview
        }

        if let t = transient, t.expiresAt <= now {
            let endedKind = t.expandedKind
            transient = nil
            if endedKind == .airdrop { airDrop = nil }
            onTransientEnded?(endedKind)
        }

        recompute()
    }

    func advanceAnimation() {
        let now = Date()
        if presentation == .hidden {
            // 隐藏到后台时仅约 1Hz 推进内部媒体进度，避免每 50ms 触发 SwiftUI 更新与定时器唤醒
            guard media.hasInfo, media.isPlaying, now.timeIntervalSince(lastProgressUpdate) >= 1.0 else { return }
            advanceMediaProgress(now: now, maxStep: 1.5)
            return
        }
        advanceMediaProgress(now: now)
        // 紧凑/精简形态降低动画刷新频率，展开面板保持 20Hz 流畅动效
        let minInterval: TimeInterval = presentation == .expanded ? 0.05 : 0.12
        let elapsed = now.timeIntervalSince(lastAnimationTick)
        guard elapsed >= minInterval else { return }
        lastAnimationTick = now
        let dt = min(max(elapsed, 0), 0.16)
        animationPhase = (animationPhase + dt * 1.0).truncatingRemainder(dividingBy: 1.0)
    }

    private func advanceMediaProgress(now: Date, maxStep: Double = 0.5) {
        let dt = now.timeIntervalSince(lastProgressUpdate)
        lastProgressUpdate = now
        guard media.hasInfo, media.isPlaying, media.duration > 0 else { return }
        let step = min(max(dt, 0), maxStep) * max(media.rate, 0.1)
        guard step > 0 else { return }
        let next = min(media.duration, media.elapsed + step)
        if next > media.elapsed + 0.0001 {
            media.elapsed = next
        }
    }

    // MARK: - 展开与收起

    func summon(kind: ExpandedKind? = nil) {
        if kind == nil && isExpanded {
            collapse()
            return
        }
        if kind != .notification { clearNotificationQueue() }
        let chosen = kind ?? defaultExpandedKind()
        expandedKind = chosen
        isExpanded = true
        recompute()
    }

    func expandFromActive() {
        let chosen = defaultExpandedKind()
        expandedKind = chosen
        isExpanded = true
        recompute()
    }

    func collapse() {
        if isExpanded && expandedKind == .notification {
            if !notifications.isEmpty {
                Log.write("系统通知已收起（\(notifications.count) 条）")
            }
            clearNotificationQueue()
            expandedKind = .overview
            isExpanded = false
            recompute()
            return
        }
        if isExpanded && expandedKind == .timerFinished {
            dismissTimerFinished()
            return
        }
        if expandedKind == .airdrop {
            airDrop = nil
            if transient?.expandedKind == .airdrop { transient = nil }
        }
        callActionsVisible = false
        timerActionsVisible = false
        callAutoCollapseAt = nil
        isExpanded = false
        if expandedKind == .timerFinished { timer = TimerState() }
        recompute()
    }

    // MARK: - 系统通知

    func setNotificationAccess(_ granted: Bool) {
        let newValue: NotificationAccess = granted ? .granted : .needsPermission
        if notificationPermission != newValue {
            notificationPermission = newValue
        }
        recompute()
    }

    func setAccessibilityAccess(_ granted: Bool) {
        let newValue: NotificationAccess = granted ? .granted : .needsPermission
        if accessibilityAccess != newValue {
            accessibilityAccess = newValue
        }
    }

    func receiveNotification(_ incoming: NotificationItem) {
        guard enabled else { return }
        if notifications.contains(where: { $0.id == incoming.id }) { return }
        var item = incoming
        if item.appName.isEmpty {
            item.appName = NotificationAppearance.appName(for: item.bundleIdentifier, fallback: item.bundleIdentifier)
        }
        if item.appIcon == nil {
            item.appIcon = NotificationAppearance.icon(for: item.bundleIdentifier)
        }
        notifications.append(item)
        transient = nil
        expandedKind = .notification
        isExpanded = true
        notificationAutoCollapseAt = Date().addingTimeInterval(2.0)
        let bodyText = item.body.isEmpty ? "" : " · \(item.body)"
        let subtitleText = item.subtitle.isEmpty ? "" : "（\(item.subtitle)）"
        Log.write("系统通知: [\(item.appName)] \(item.title)\(subtitleText)\(bodyText)")
        recompute()
    }

    func dismissCurrentNotification(auto: Bool = false) {
        guard !notifications.isEmpty else { return }
        let removed = notifications.removeFirst()
        let actionText = auto ? "自动收起" : "已读"
        Log.write("系统通知\(actionText): [\(removed.appName)] \(removed.title)")
        if notifications.isEmpty {
            notificationAutoCollapseAt = nil
            if expandedKind == .notification {
                expandedKind = .overview
                isExpanded = false
            }
        } else {
            notificationAutoCollapseAt = Date().addingTimeInterval(2.0)
        }
        recompute()
    }

    private func clearNotificationQueue() {
        notifications.removeAll()
        notificationAutoCollapseAt = nil
    }

    func holdNotificationWhileHovering() {
        guard expandedKind == .notification, !notifications.isEmpty else { return }
        notificationAutoCollapseAt = Date().addingTimeInterval(2.0)
    }

    func releaseNotificationAfterHover() {
        guard expandedKind == .notification, !notifications.isEmpty else { return }
        notificationAutoCollapseAt = Date().addingTimeInterval(1.0)
    }

    func startDemoNotification() {
        let item = NotificationItem(id: "demo-\(UUID().uuidString)",
                                    bundleIdentifier: "com.apple.MobileSMS",
                                    appName: "",
                                    title: "小林",
                                    subtitle: "晚上一起吃饭吗？",
                                    body: "这是一条系统通知示例：灵动岛会自动展开，显示应用、标题与正文。",
                                    deliveredAt: Date(),
                                    appIcon: nil)
        receiveNotification(item)
    }

    // MARK: - 媒体

    // MARK: - 歌词

    func beginLyricsLoading(key: String) {
        if lyricsTrackKey != key || lyricsStatus != .loading {
            lyricsTrackKey = key
            lyrics = []
            lyricsStatus = .loading
        }
    }

    func applyLyrics(key: String, lines: [LyricLine]) {
        lyricsTrackKey = key
        lyrics = lines
        lyricsStatus = lines.isEmpty ? .unavailable : .loaded
    }

    func clearLyrics() {
        if !lyrics.isEmpty { lyrics = [] }
        if lyricsStatus != .idle { lyricsStatus = .idle }
        if !lyricsTrackKey.isEmpty { lyricsTrackKey = "" }
    }

    func currentLyricIndex(at time: TimeInterval? = nil) -> Int {
        guard !lyrics.isEmpty else { return -1 }
        let now = time ?? media.elapsed
        var low = 0
        var high = lyrics.count - 1
        var result = -1
        while low <= high {
            let mid = (low + high) / 2
            if lyrics[mid].time <= now + 0.12 {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    func applyMedia(_ incoming: MediaState) {
        if demoMediaUntil != nil {
            if !incoming.hasInfo { return }
            demoMediaUntil = nil
        }
        let now = Date()
        let previous = media
        let sameTrack = previous.hasInfo && incoming.hasInfo
            && previous.title == incoming.title
            && previous.artist == incoming.artist
            && previous.album == incoming.album
            && abs(previous.duration - incoming.duration) < 0.08
            && (incoming.artworkID.isEmpty || previous.artworkID == incoming.artworkID)
        let modeChanged = previous.isPlaying != incoming.isPlaying
            || abs(previous.rate - incoming.rate) > 0.01
            || previous.isDemo != incoming.isDemo
            || !sameTrack
        let incomingMoved: Bool = {
            guard let last = lastIncomingElapsed else { return true }
            return abs(incoming.elapsed - last) > 0.02
        }()
        var state = incoming
        if state.hasInfo {
            if state.isPlaying {
                state.lastPlayingAt = now
            } else if previous.isPlaying {
                state.lastPlayingAt = now
            } else {
                state.lastPlayingAt = previous.lastPlayingAt
            }
            if state.artworkID == previous.artworkID && state.artwork == nil {
                state.artwork = previous.artwork
            }
            if sameTrack {
                let holdingSeek = mediaSeekHoldUntil.map { now < $0 } ?? false
                let holdingPlay = mediaPlayHoldUntil.map { now < $0 } ?? false
                if holdingPlay {
                    state.isPlaying = previous.isPlaying
                    state.rate = previous.rate
                    state.elapsed = previous.elapsed
                } else if holdingSeek {
                    state.elapsed = previous.elapsed
                } else if !modeChanged {
                    if !incomingMoved {
                        state.elapsed = previous.elapsed
                    } else if abs(incoming.elapsed - previous.elapsed) > 0.8 {
                        state.elapsed = incoming.elapsed
                    } else {
                        state.elapsed = max(previous.elapsed, incoming.elapsed)
                    }
                }
            }
            lastIncomingElapsed = incoming.elapsed
        } else {
            state = MediaState()
            lastIncomingElapsed = nil
        }
        if state != previous {
            let wasHasInfo = previous.hasInfo
            let wasPlaying = previous.isPlaying
            media = state
            lastProgressUpdate = now
            if wasHasInfo != state.hasInfo || wasPlaying != state.isPlaying {
                if state.hasInfo {
                    Log.write("媒体活动: \(state.isPlaying ? "播放中" : "已暂停") \(state.title.isEmpty ? "（无标题）" : state.title)")
                } else {
                    Log.write("媒体活动: 播放已停止")
                }
            }
            if !state.hasInfo && expandedKind == .media && isExpanded {
                expandedKind = .overview
            }
            recompute()
        }
    }

    func toggleMediaPlayback() {
        guard media.hasInfo else { return }
        media.isPlaying.toggle()
        media.rate = media.isPlaying ? 1 : 0
        media.lastPlayingAt = Date()
        mediaPlayHoldUntil = Date().addingTimeInterval(0.8)
        mediaSeekHoldUntil = nil
        lastProgressUpdate = Date()
        mediaToggleHandler?()
        Log.write("媒体命令: \(media.isPlaying ? "播放" : "暂停")")
        recompute()
    }

    func nextMedia() {
        guard media.hasInfo else { return }
        mediaNextHandler?()
        Log.write("媒体命令: 下一首")
    }

    func previousMedia() {
        guard media.hasInfo else { return }
        mediaPreviousHandler?()
        Log.write("媒体命令: 上一首")
    }

    func previewSeek(to seconds: Double) {
        guard media.hasInfo, media.duration > 0 else { return }
        media.elapsed = max(0, min(media.duration, seconds))
        mediaSeekHoldUntil = Date().addingTimeInterval(1.0)
        mediaPlayHoldUntil = nil
        lastProgressUpdate = Date()
    }

    func commitSeek(to seconds: Double) {
        guard media.hasInfo, media.duration > 0 else { return }
        let target = max(0, min(media.duration, seconds))
        media.elapsed = target
        // 给播放器更长的生效窗口，避免媒体信息尚未刷新时把进度条拉回旧位置
        mediaSeekHoldUntil = Date().addingTimeInterval(1.8)
        mediaPlayHoldUntil = nil
        lastProgressUpdate = Date()
        mediaSeekHandler?(target)
        Log.write(String(format: "媒体命令: 跳转到 %.1f 秒", target))
    }

    // MARK: - 音量

    func applyInitialVolume(level: Double, muted: Bool) {
        volume = max(0, min(1, level))
        self.muted = muted
        recompute()
    }

    func applyExternalVolume(level: Double, muted: Bool) {
        let lv = max(0, min(1, level))
        guard abs(lv - volume) >= 0.002 || muted != self.muted else { return }
        volume = lv
        self.muted = muted
        if isExpanded {
            recompute()
            return
        }
        transient = TransientActivity(expandedKind: .volume, expiresAt: Date().addingTimeInterval(1.7))
        Log.write(String(format: "音量变化: %.0f%%%@", lv * 100, muted ? "（静音）" : ""))
        recompute()
    }

    func setVolumeFromUI(_ value: Double) {
        volume = max(0, min(1, value))
        if volume > 0.001 && muted { muted = false }
        volumeApplyHandler?(volume, muted)
        recompute()
    }

    func toggleMuteFromUI() {
        muted.toggle()
        volumeApplyHandler?(volume, muted)
        Log.write("音量命令: \(muted ? "静音" : "取消静音")")
        recompute()
    }

    // MARK: - 亮度

    func applyInitialBrightness(level: Double, available: Bool) {
        brightness = max(0, min(1, level))
        brightnessAvailable = available
        recompute()
    }

    func applyExternalBrightness(level: Double) {
        let lv = max(0, min(1, level))
        guard brightnessAvailable else { return }
        guard abs(lv - brightness) >= 0.004 else { return }
        brightness = lv
        if isExpanded {
            recompute()
            return
        }
        transient = TransientActivity(expandedKind: .brightness, expiresAt: Date().addingTimeInterval(1.8))
        Log.write(String(format: "亮度变化: %.0f%%", lv * 100))
        recompute()
    }

    func setBrightnessFromUI(_ value: Double) {
        guard brightnessAvailable else { return }
        brightness = max(0, min(1, value))
        brightnessApplyHandler?(brightness)
        if !isExpanded {
            transient = TransientActivity(expandedKind: .brightness, expiresAt: Date().addingTimeInterval(1.8))
        }
        Log.write(String(format: "设置亮度: %.0f%%", brightness * 100))
        recompute()
    }

    func showBrightnessPanel() {
        guard brightnessAvailable else { return }
        clearNotificationQueue()
        transient = nil
        expandedKind = .brightness
        isExpanded = true
        Log.write("打开亮度调节")
        recompute()
    }

    func showVolumePanel() {
        clearNotificationQueue()
        transient = nil
        expandedKind = .volume
        isExpanded = true
        Log.write("打开音量调节")
        recompute()
    }

    // MARK: - 电池

    /// 面板显示的电池状态：演示面板使用演示数据，其余情况始终使用实时状态
    var displayedBattery: BatteryState {
        if let t = activeTransient(), t.expandedKind == .charging, t.isDemo, let demo = t.battery {
            return demo
        }
        if battery.available { return battery }
        return activeTransient()?.battery ?? battery
    }

    private func normalizedBattery(_ raw: BatteryState) -> BatteryState {
        var s = raw
        guard s.available else {
            s.isCharging = false
            s.isPluggedIn = false
            s.isCharged = false
            s.timeToFull = nil
            return s
        }
        s.level = max(0, min(100, s.level))
        if !s.isPluggedIn {
            s.isCharging = false
            s.isCharged = false
        }
        if s.isCharged {
            s.isCharging = false
        }
        if !s.isCharging {
            s.timeToFull = nil
        }
        return s
    }

    private func syncChargingTransientBattery(_ state: BatteryState, extendTo date: Date? = nil) {
        guard var t = transient, t.expandedKind == .charging, !t.isDemo else { return }
        t.battery = state
        if let date { t.expiresAt = max(t.expiresAt, date) }
        transient = t
    }

    func applyInitialBattery(_ state: BatteryState) {
        let normalized = normalizedBattery(state)
        battery = normalized
        lowBatteryAlerted = normalized.available && !normalized.isPluggedIn && !normalized.isCharging && normalized.level <= 20
        syncChargingTransientBattery(normalized)
        recompute()
    }

    func applyExternalBattery(_ state: BatteryState) {
        let now = Date()
        let previous = battery
        let state = normalizedBattery(state)
        battery = state
        guard state.available else { recompute(); return }
        // 演示面板展示期间不覆盖演示数据，仅同步真实电池状态
        if let t = transient, t.isDemo {
            recompute()
            return
        }
        let unplugged = previous.available && previous.isPluggedIn && !state.isPluggedIn
        let plugged = previous.available && !previous.isPluggedIn && state.isPluggedIn
        let chargingStarted = state.isCharging && (!previous.isCharging || !previous.isPluggedIn || !previous.available)
        let chargingStopped = previous.isCharging && !state.isCharging && state.isPluggedIn && !state.isCharged
        let becameFull = state.isCharged && !previous.isCharged

        let eventText: String?
        if becameFull {
            eventText = "电池已充满（未充电）"
        } else if chargingStarted {
            eventText = "正在充电"
        } else if unplugged {
            eventText = "已断开电源 · 未充电"
        } else if chargingStopped {
            eventText = "已接通电源 · 未充电"
        } else if plugged {
            eventText = state.isCharged ? "电池已充满（未充电）" : "已接通电源 · 未充电"
        } else {
            eventText = nil
        }

        if let eventText {
            // 刚插上/拔出充电线时短暂弹出电量百分比
            let duration: TimeInterval = becameFull ? 3.0 : 2.4
            let expiry = now.addingTimeInterval(duration)
            if isExpanded {
                syncChargingTransientBattery(state, extendTo: expiry)
                Log.write("电源事件: \(eventText)（保持当前展开面板）")
            } else {
                transient = TransientActivity(expandedKind: .charging, expiresAt: expiry, battery: state)
                Log.write("电源事件: \(eventText)，短暂显示电量百分比")
            }
        } else {
            // 电量变化或状态刷新时，保持电池面板数据实时准确
            syncChargingTransientBattery(state)
        }

        // 低电量提醒：未充电且电量首次降至 20% 及以下，或拔电时已处于低电量
        if state.isPluggedIn || state.isCharging || state.level > 20 {
            lowBatteryAlerted = false
        } else if state.available && previous.available && !lowBatteryAlerted && state.level <= 20 {
            let crossedDown = previous.level > 20 && !previous.isPluggedIn
            let unpluggedLow = previous.isPluggedIn && !monitorBatteryIsDemo()
            if crossedDown || unpluggedLow {
                lowBatteryAlerted = true
                if !isExpanded {
                    transient = TransientActivity(expandedKind: .lowBattery, expiresAt: now.addingTimeInterval(4.0), battery: state)
                }
                Log.write("低电量提醒: 当前电量 \(state.level)%，请连接充电器")
            }
        }
        recompute()
    }

    private func monitorBatteryIsDemo() -> Bool {
        if let t = transient, t.isDemo { return true }
        return false
    }

    // MARK: - 通话

    func applyCall(_ incoming: CallState?) {
        let previous = call
        guard incoming != previous else { return }
        call = incoming
        if let new = incoming {
            switch new.phase {
            case .incoming:
                callActionsVisible = false
                callAutoCollapseAt = nil
                expandedKind = .call
                isExpanded = true
            case .active:
                if previous?.phase == .incoming {
                    callAutoCollapseAt = Date().addingTimeInterval(5.0)
                    expandedKind = .call
                    isExpanded = true
                } else if previous == nil {
                    // 直接检测到已接通通话（用户主动拨打或窗口检测）：紧凑显示
                    callAutoCollapseAt = nil
                }
            }
        } else {
            callActionsVisible = false
            callAutoCollapseAt = nil
            if expandedKind == .call {
                expandedKind = .overview
                isExpanded = false
            }
        }
        recompute()
    }

    func showCallActions() {
        guard call != nil else { return }
        clearNotificationQueue()
        callActionsVisible = true
        callAutoCollapseAt = nil
        expandedKind = .call
        isExpanded = true
        recompute()
    }

    func acceptCallFromUI() {
        guard call != nil else { return }
        callActionHandler?(.accept)
        Log.write("通话命令: 接听")
    }

    func hangupCallFromUI() {
        guard call != nil else { return }
        callActionHandler?(.hangup)
        Log.write("通话命令: 挂断")
    }

    func toggleCallMuteFromUI() {
        guard call != nil else { return }
        callActionHandler?(.mute)
    }

    func toggleCallSpeakerFromUI() {
        guard call != nil else { return }
        callActionHandler?(.speaker)
    }

    // MARK: - 专注 / 隐私 / 热点 / AirPods / 录屏

    func applyUpdate(_ state: UpdateState) {
        guard update != state else { return }
        update = state
    }

    func applyFocus(_ state: FocusState) {
        guard focus != state else { return }
        focus = state
        if !state.active, expandedKind == .focus {
            expandedKind = .overview
            isExpanded = false
        }
        recompute()
    }

    func applyCameraInUse(_ active: Bool) {
        guard privacy.camera != active else { return }
        privacy.camera = active
        if !privacyActive, expandedKind == .privacy {
            expandedKind = .overview
            isExpanded = false
        }
        recompute()
    }

    func applyMicrophoneInUse(_ active: Bool) {
        guard privacy.microphone != active else { return }
        privacy.microphone = active
        if !privacyActive, expandedKind == .privacy {
            expandedKind = .overview
            isExpanded = false
        }
        recompute()
    }

    func applyHotspot(active: Bool, name: String) {
        let wasActive = hotspotActive
        hotspotName = name
        if hotspotActive != active { hotspotActive = active }
        if active && !wasActive {
            if !isExpanded {
                transient = TransientActivity(expandedKind: .hotspot, expiresAt: Date().addingTimeInterval(4.0), message: "个人热点已连接")
            }
        } else if !active && wasActive {
            if transient?.expandedKind == .hotspot { transient = nil }
            if expandedKind == .hotspot {
                expandedKind = .overview
                isExpanded = false
            }
        }
        recompute()
    }

    func applyExternalRecording(active: Bool) {
        if active {
            if recording == nil {
                recording = RecordingState(startedAt: Date(), isDemo: false)
                Log.write("录屏状态: 正在录屏")
            }
        } else if let existing = recording, !existing.isDemo {
            recording = nil
            if expandedKind == .recording {
                expandedKind = .overview
                isExpanded = false
            }
            Log.write("录屏状态: 已结束")
        }
        recompute()
    }

    func showAirPodsConnected(name: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = cleanName.isEmpty ? "AirPods" : cleanName
        transient = TransientActivity(expandedKind: .airpods, expiresAt: Date().addingTimeInterval(3.5), message: display)
        Log.write("AirPods 已连接: \(display)，显示连接动画")
        recompute()
    }

    // MARK: - 计时器

    func startTimer(seconds: Int, expand: Bool = false) {
        let total = TimeInterval(max(1, seconds))
        clearNotificationQueue()
        timer = TimerState(total: total,
                           endDate: Date().addingTimeInterval(total),
                           pausedRemaining: nil,
                           isPaused: false,
                           finished: false,
                           finishedAt: nil,
                           label: "计时器")
        transient = nil
        expandedKind = .timer
        isExpanded = expand
        Log.write("计时器开始: \(seconds) 秒")
        recompute()
    }

    func pauseResumeTimer() {
        guard timer.isActive, !timer.finished else { return }
        let now = Date()
        if timer.isPaused {
            let remaining = timer.pausedRemaining ?? 0
            timer.endDate = now.addingTimeInterval(remaining)
            timer.pausedRemaining = nil
            timer.isPaused = false
            Log.write("计时器继续")
        } else {
            timer.pausedRemaining = timer.remaining(at: now)
            timer.endDate = nil
            timer.isPaused = true
            Log.write("计时器暂停")
        }
        recompute()
    }

    func showTimerQuickActions() {
        guard timer.isActive else { return }
        clearNotificationQueue()
        timerActionsVisible = true
        expandedKind = timer.finished ? .timerFinished : .timer
        isExpanded = true
        Log.write("长按计时器: 显示暂停/取消快捷操作")
        recompute()
    }

    func cancelTimer() {
        timer = TimerState()
        timerActionsVisible = false
        if expandedKind == .timer || expandedKind == .timerFinished {
            expandedKind = .overview
            isExpanded = false
        }
        Log.write("计时器已取消")
        recompute()
    }

    func dismissTimerFinished() {
        timer = TimerState()
        if expandedKind == .timerFinished { expandedKind = .overview }
        isExpanded = false
        recompute()
    }

    // MARK: - 演示活动

    func startDemoMedia(expanded: Bool, paused: Bool = false) {
        clearNotificationQueue()
        let art = DemoAssets.artwork()
        var state = MediaState()
        state.hasInfo = true
        state.title = paused ? "停泊的旋律" : "夜航星"
        state.artist = "演示艺术家"
        state.album = "Midnight Signals"
        state.duration = 248
        state.elapsed = 72
        state.rate = paused ? 0 : 1
        state.isPlaying = !paused
        state.artworkID = "demo-art-1"
        state.artwork = art
        state.lastPlayingAt = Date()
        state.isDemo = true
        media = state
        lyricsTrackKey = "demo"
        lyricsStatus = .loaded
        lyrics = [
            LyricLine(time: 55, text: "夜色把城市轻轻点亮"),
            LyricLine(time: 64, text: "风穿过霓虹的街巷"),
            LyricLine(time: 72, text: "我们在星光里慢慢航行"),
            LyricLine(time: 80, text: "把未完的梦唱给远方"),
            LyricLine(time: 88, text: "心跳跟着节拍发烫")
        ]
        demoMediaUntil = Date().addingTimeInterval(20)
        transient = nil
        if expanded {
            expandedKind = .media
            isExpanded = true
        } else {
            isExpanded = false
        }
        Log.write("演示: 媒体\(paused ? "（暂停/精简）" : (expanded ? "（展开）" : "（紧凑）"))")
        recompute()
    }

    func startDemoVolume(expanded: Bool = true) {
        clearNotificationQueue()
        volume = 0.68
        muted = false
        transient = TransientActivity(expandedKind: .volume, expiresAt: Date().addingTimeInterval(15))
        expandedKind = .volume
        isExpanded = expanded
        Log.write("演示: 音量")
        recompute()
    }

    func startDemoCharging(expanded: Bool = true) {
        clearNotificationQueue()
        let demo = BatteryState(available: true, level: 76, isCharging: true, isPluggedIn: true, isCharged: false, timeToFull: 42)
        transient = TransientActivity(expandedKind: .charging, expiresAt: Date().addingTimeInterval(15), battery: demo, isDemo: true)
        expandedKind = .charging
        isExpanded = expanded
        Log.write("演示: 充电")
        recompute()
    }

    func startDemoRecording(expanded: Bool = true) {
        clearNotificationQueue()
        recording = RecordingState(startedAt: Date(), isDemo: true)
        transient = nil
        expandedKind = .recording
        isExpanded = expanded
        Log.write("演示: 录制指示")
        recompute()
    }

    func setRecordingPaused(_ paused: Bool) {
        guard var rec = recording else { return }
        guard rec.isPaused != paused else { return }
        rec.setPaused(paused)
        recording = rec
        Log.write(paused ? "录屏状态: 已暂停" : "录屏状态: 已继续录制")
        recompute()
    }

    func stopRecordingDemo() {
        if let existing = recording, !existing.isDemo {
            Log.write("录屏由系统或其他应用控制，无法在灵动岛停止")
            return
        }
        recording = nil
        if expandedKind == .recording {
            expandedKind = .overview
            isExpanded = false
        }
        Log.write("演示: 录制指示已停止")
        recompute()
    }

    func startDemoAirDrop(expanded: Bool = true) {
        clearNotificationQueue()
        airDrop = AirDropState()
        transient = TransientActivity(expandedKind: .airdrop, expiresAt: Date().addingTimeInterval(15))
        expandedKind = .airdrop
        isExpanded = expanded
        Log.write("演示: 隔空投送")
        recompute()
    }

    func acceptAirDrop() {
        airDrop = nil
        if transient?.expandedKind == .airdrop { transient = nil }
        if expandedKind == .airdrop {
            expandedKind = .overview
            isExpanded = false
        }
        recompute()
    }

    func startDemoMinimal() {
        clearNotificationQueue()
        transient = TransientActivity(expandedKind: .overview, expiresAt: Date().addingTimeInterval(15), minimal: true, message: "已连接")
        isExpanded = false
        Log.write("演示: 精简形态")
        recompute()
    }

    func stopAllDemos() {
        clearNotificationQueue()
        demoMediaUntil = nil
        if recording?.isDemo == true { recording = nil }
        airDrop = nil
        transient = nil
        call = nil
        callActionsVisible = false
        focus = FocusState()
        privacy = PrivacyState()
        hotspotActive = false
        if media.isDemo { media = MediaState() }
        if expandedKind != .overview { expandedKind = .overview }
        isExpanded = false
        recompute()
    }

    // MARK: - 设置

    func setLayout(_ newLayout: IslandLayout) {
        layout = newLayout
        Log.write("切换布局: \(newLayout.title)")
        recompute()
    }

    func setDisplaysMode(_ mode: DisplaysMode) {
        displaysMode = mode
        Log.write("切换显示屏幕: \(mode.title)")
        recompute()
    }

    func refreshScreens() {
        screenInfos = ScreenGeometry.currentScreens()
        recompute()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        if !value {
            clearNotificationQueue()
            isExpanded = false
            transient = nil
        }
        recompute()
    }
}
