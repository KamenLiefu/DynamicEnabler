import AppKit
import SwiftUI

// MARK: - 颜色与常量

let accentOrange = Color(red: 1.0, green: 0.58, blue: 0.12)
let accentGreen = Color(red: 0.19, green: 0.86, blue: 0.45)
let accentRed = Color(red: 1.0, green: 0.27, blue: 0.27)
let accentBlue = Color(red: 0.30, green: 0.62, blue: 1.0)
let accentYellow = Color(red: 1.0, green: 0.82, blue: 0.25)

extension WindowSpec {
    var headerHeight: CGFloat { notchBandHeight > 0 ? notchBandHeight : 32 }
    var contentHeight: CGFloat { max(1, size.height - headerHeight) }
}

extension IslandShapeKind {
    var isNotchFlush: Bool {
        if case .notchFlush = self { return true }
        return false
    }
}

// MARK: - 形状

struct IslandShape: Shape {
    let kind: IslandShapeKind

    func path(in rect: CGRect) -> Path {
        switch kind {
        case .floating(let radius):
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        case .notchFlush(let bottomRadius):
            let r = min(bottomRadius, rect.width / 2, rect.height)
            return UnevenRoundedRectangle(topLeadingRadius: 0,
                                          bottomLeadingRadius: r,
                                          bottomTrailingRadius: r,
                                          topTrailingRadius: 0,
                                          style: .continuous).path(in: rect)
        }
    }
}

// MARK: - 命中区域偏好

struct ControlFramePreferenceKey: PreferenceKey {
    static var defaultValue: [ControlID: CGRect] = [:]
    static func reduce(value: inout [ControlID: CGRect], nextValue: () -> [ControlID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ControlHitArea: ViewModifier {
    let id: ControlID
    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                Color.clear.preference(key: ControlFramePreferenceKey.self,
                                       value: [id: proxy.frame(in: .named("islandRoot"))])
            }
        )
    }
}

extension View {
    func controlHitArea(_ id: ControlID) -> some View {
        modifier(ControlHitArea(id: id))
    }
}

// MARK: - 动态配色与背景

func islandActiveKind(model: IslandModel, spec: WindowSpec) -> ExpandedKind {
    if spec.presentation == .expanded {
        return spec.expandedKind ?? .overview
    }
    return model.compactKind ?? .overview
}

func islandPalette(model: IslandModel, spec: WindowSpec) -> (Color, Color) {
    switch islandActiveKind(model: model, spec: spec) {
    case .media:
        return (Color(red: 0.30, green: 0.58, blue: 1.0), Color(red: 0.68, green: 0.34, blue: 1.0))
    case .timer:
        return (accentOrange, Color(red: 1.0, green: 0.30, blue: 0.52))
    case .timerFinished, .charging:
        return (accentGreen, Color(red: 0.12, green: 0.74, blue: 0.80))
    case .brightness:
        return (accentYellow, accentOrange)
    case .recording:
        return (accentRed, Color(red: 1.0, green: 0.46, blue: 0.30))
    case .call:
        return (accentGreen, Color(red: 0.14, green: 0.70, blue: 0.58))
    case .focus:
        return (Color(red: 0.55, green: 0.42, blue: 1.0), Color(red: 0.30, green: 0.32, blue: 0.88))
    case .privacy:
        return (accentGreen, accentOrange)
    case .airpods:
        return (Color(red: 0.34, green: 0.76, blue: 1.0), Color(red: 0.32, green: 0.92, blue: 0.80))
    case .lowBattery:
        return (accentRed, accentOrange)
    case .hotspot:
        return (Color(red: 0.24, green: 0.82, blue: 0.66), accentBlue)
    case .volume, .notification, .airdrop:
        return (accentBlue, Color(red: 0.45, green: 0.36, blue: 1.0))
    default:
        return (accentBlue, Color(red: 0.60, green: 0.34, blue: 1.0))
    }
}

struct IslandDynamicBackdrop: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec
    let palette: (Color, Color)

    var body: some View {
        let phase = model.animationPhase
        let beat = model.media.hasInfo && model.media.isPlaying
        ZStack {
            LinearGradient(colors: [Color.white.opacity(0.08), Color.clear],
                           startPoint: .top,
                           endPoint: .center)
            if spec.presentation == .expanded && spec.size.width >= 100 {
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let waveX = CGFloat(sin(phase * 2 * .pi))
                    let waveY = CGFloat(cos(phase * 2 * .pi))
                    ZStack {
                        Circle()
                            .fill(palette.0.opacity(beat ? 0.25 : 0.18))
                            .frame(width: max(w * 0.58, 110), height: max(w * 0.58, 110))
                            .blur(radius: 30)
                            .position(x: w * (0.30 + 0.16 * waveX), y: h * (0.28 + 0.18 * waveY))
                        Circle()
                            .fill(palette.1.opacity(0.20))
                            .frame(width: max(w * 0.50, 96), height: max(w * 0.50, 96))
                            .blur(radius: 28)
                            .position(x: w * (0.72 - 0.14 * waveY), y: h * (0.72 - 0.16 * waveX))
                        if beat {
                            Ellipse()
                                .fill(Color.white.opacity(0.05 + 0.04 * CGFloat(sin(phase * 4 * .pi))))
                                .frame(width: w * 0.42, height: h * 0.52)
                                .blur(radius: 20)
                                .position(x: w * 0.5, y: h * 0.5)
                        }
                        LinearGradient(colors: [Color.clear, Color.white.opacity(0.09), Color.clear],
                                       startPoint: .leading,
                                       endPoint: .trailing)
                            .frame(width: w * 0.34, height: h * 1.9)
                            .blur(radius: 10)
                            .rotationEffect(.degrees(-18))
                            .position(x: w * (0.5 + 0.58 * waveX), y: h * 0.5)
                    }
                }
            } else {
                LinearGradient(colors: [palette.0.opacity(0.22), palette.1.opacity(0.16)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                    .opacity(0.65 + 0.25 * sin(phase * 2 * .pi))
            }
        }
        .frame(width: spec.size.width, height: spec.size.height)
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: - 根视图

func presentationKey(_ p: IslandPresentation) -> String {
    switch p {
    case .hidden: return "hidden"
    case .minimal: return "minimal"
    case .compact: return "compact"
    case .expanded: return "expanded"
    }
}

/// 消息弹窗果冻效果：阻尼正弦 squash & stretch + 轻微旋转摆动
struct JellyEffect: GeometryEffect {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let t = max(0, min(1, progress))
        guard t < 0.999 else { return ProjectionTransform(.identity) }
        let decay = exp(-5.2 * t)
        let squash = 0.16 * decay * sin(t * .pi * 7.0)
        let rotate = 0.012 * decay * sin(t * .pi * 5.0)
        let anchorX = size.width * 0.5
        var transform = CGAffineTransform(translationX: anchorX, y: 0)
        transform = transform.rotated(by: rotate)
        transform = transform.scaledBy(x: 1 + squash, y: 1 - squash)
        transform = transform.translatedBy(x: -anchorX, y: 0)
        return ProjectionTransform(transform)
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    @ObservedObject var transition: IslandTransitionState

    init(model: IslandModel, store: WindowSpecStore) {
        self.model = model
        self.store = store
        _transition = ObservedObject(wrappedValue: store.transition)
    }

    private func key(for spec: WindowSpec) -> String {
        let notificationID = spec.expandedKind == .notification ? (model.notifications.first?.id ?? "") : ""
        return "\(presentationKey(spec.presentation))-\(spec.expandedKind?.rawValue ?? "-")-\(Int(spec.size.width))x\(Int(spec.size.height))-\(notificationID)"
    }

    private func triggerFlash(for spec: WindowSpec) {
        guard spec.presentation == .expanded, spec.expandedKind == .notification else { return }
        transition.flash = false
        withAnimation(.easeOut(duration: 0.75)) {
            transition.flash = true
        }
    }

    private func triggerJelly(for spec: WindowSpec) {
        guard spec.presentation == .expanded, spec.expandedKind == .notification else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            transition.jellyProgress = 0
        }
        withAnimation(.easeOut(duration: 0.9)) {
            transition.jellyProgress = 1
        }
    }

    var body: some View {
        let spec = store.spec
        let shape = IslandShape(kind: spec.shape)
        let palette = islandPalette(model: model, spec: spec)
        let phase = model.animationPhase
        let contentKey = key(for: spec)
        let isNotification = spec.presentation == .expanded && spec.expandedKind == .notification
        let entered = transition.entered
        let flash = transition.flash
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            IslandDynamicBackdrop(model: model, spec: spec, palette: palette)
            content(spec: spec)
                .frame(width: spec.size.width, height: spec.size.height, alignment: .top)
                .id(contentKey)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.86, anchor: .top)
                        .combined(with: .opacity)
                        .combined(with: .offset(y: -12)),
                    removal: .scale(scale: 0.94, anchor: .top)
                        .combined(with: .opacity)
                ))
        }
        .frame(width: spec.size.width, height: spec.size.height, alignment: .top)
        .animation(.spring(response: 0.40, dampingFraction: 0.72), value: contentKey)
        .clipShape(shape)
        .overlay(
            shape.stroke(
                AngularGradient(
                    gradient: Gradient(colors: [
                        palette.0.opacity(0.04),
                        palette.0.opacity(0.85),
                        Color.white.opacity(0.38),
                        palette.1.opacity(0.80),
                        palette.0.opacity(0.04)
                    ]),
                    center: .center,
                    angle: .degrees(spec.presentation == .expanded ? phase * 360 * 0.35 : 0)
                ),
                lineWidth: 1.25
            )
            .opacity(spec.presentation == .expanded ? (0.55 + 0.25 * sin(phase * 2 * .pi)) : 0.62)
        )
        .overlay {
            if isNotification {
                shape.stroke(palette.0.opacity(flash ? 0.0 : 0.95), lineWidth: flash ? 1.0 : 4.0)
                    .blur(radius: flash ? 2.0 : 6.0)
                    .allowsHitTesting(false)
            }
        }
        .overlay(shape.stroke(Color.white.opacity(0.07), lineWidth: 0.6))
        .scaleEffect(x: entered ? 1 : (isNotification ? 0.82 : 0.88),
                     y: entered ? 1 : (isNotification ? 0.64 : 0.88),
                     anchor: .top)
        .opacity(entered ? 1 : 0)
        .offset(y: entered ? 0 : -12)
        .modifier(JellyEffect(progress: isNotification ? transition.jellyProgress : 1))
        .onAppear {
            transition.entered = false
            if isNotification {
                withAnimation(.interpolatingSpring(mass: 0.9, stiffness: 190, damping: 8.5, initialVelocity: 2.5)) {
                    transition.entered = true
                }
            } else {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.70)) {
                    transition.entered = true
                }
            }
            triggerFlash(for: spec)
            triggerJelly(for: spec)
        }
        .onChange(of: contentKey) { _ in
            triggerFlash(for: spec)
            triggerJelly(for: spec)
        }
        .coordinateSpace(name: "islandRoot")
        .onPreferenceChange(ControlFramePreferenceKey.self) { frames in
            if store.controlFrames != frames {
                store.controlFrames = frames
            }
        }
        .environment(\.colorScheme, .dark)
        .background(Color.clear)
    }

    @ViewBuilder
    private func content(spec: WindowSpec) -> some View {
        switch spec.presentation {
        case .hidden:
            EmptyView()
        case .minimal:
            MinimalView(model: model, spec: spec)
        case .compact:
            CompactView(model: model, spec: spec)
        case .expanded:
            ExpandedView(model: model, store: store, spec: spec)
        }
    }
}

// MARK: - 精简形态

struct MinimalView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let wide = spec.size.width > 50
        HStack(spacing: 6) {
            indicator
            if wide {
                Text(caption)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.82))
                    .lineLimit(1)
            }
        }
        .frame(width: spec.size.width, height: spec.size.height)
    }

    @ViewBuilder
    private var indicator: some View {
        if let t = model.activeTransient(), t.minimal {
            WaveformView(phase: model.animationPhase, color: accentBlue, barCount: 4, minHeight: 4, maxHeight: 12, barWidth: 2.0, spacing: 1.8)
        } else if let rec = model.recording {
            if rec.isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(accentOrange)
            } else {
                Circle()
                    .fill(accentRed)
                    .frame(width: 8, height: 8)
                    .opacity(0.55 + 0.45 * sin(model.animationPhase * 2 * .pi))
            }
        } else if model.media.hasInfo && !model.media.isPlaying {
            Image(systemName: "music.note")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.82))
        } else if model.timer.isActive {
            Image(systemName: "timer")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accentOrange)
        } else {
            Circle().fill(Color.white.opacity(0.65)).frame(width: 6, height: 6)
        }
    }

    private var caption: String {
        if let t = model.activeTransient(), t.minimal {
            return t.message ?? "已连接"
        }
        if let rec = model.recording {
            return rec.isPaused ? "已暂停" : formatClock(rec.elapsed())
        }
        if model.media.hasInfo && !model.media.isPlaying {
            return model.media.title.isEmpty ? "已暂停" : model.media.title
        }
        if model.timer.isActive {
            return formatClock(model.timer.remaining(at: Date()))
        }
        return ""
    }
}

// MARK: - 紧凑形态

struct CompactView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let kind = model.compactKind
        let notched = spec.shape.isNotchFlush
        HStack(spacing: 0) {
            leftView(kind: kind)
            if model.focus.active && kind != .focus && kind != .call {
                Image(systemName: "moon.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color(red: 0.72, green: 0.64, blue: 1.0).opacity(0.9))
                    .padding(.leading, 4)
            }
            if model.privacyActive && kind != .privacy {
                HStack(spacing: 3) {
                    if model.privacy.camera {
                        Circle().fill(accentGreen).frame(width: 6, height: 6)
                    }
                    if model.privacy.microphone {
                        Circle().fill(accentOrange).frame(width: 6, height: 6)
                            .opacity(0.6 + 0.4 * abs(sin(model.animationPhase * 2 * .pi)))
                    }
                }
                .padding(.leading, 4)
            }
            if !notched {
                Text(compactTitle(kind: kind))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
                    .padding(.leading, 10)
            }
            Spacer(minLength: 4)
            rightView(kind: kind)
        }
        .padding(.horizontal, 14)
        .frame(width: spec.size.width, height: spec.size.height)
    }

    private func compactTitle(kind: ExpandedKind?) -> String {
        switch kind {
        case .media:
            return model.media.title.isEmpty ? "正在播放" : model.media.title
        case .timer:
            return model.timer.label
        case .timerFinished:
            return "计时完成"
        case .charging:
            return "电池"
        case .volume:
            return "音量"
        case .recording:
            return "屏幕录制"
        case .airdrop:
            return "隔空投送"
        case .notification:
            return model.notifications.first?.title ?? "通知"
        case .brightness:
            return "亮度"
        case .call:
            return model.call?.caller ?? "通话"
        case .focus:
            return model.focus.name
        case .privacy:
            return model.privacy.microphone ? "麦克风使用中" : "摄像头使用中"
        case .airpods:
            return model.activeTransient()?.message ?? "AirPods"
        case .lowBattery:
            return "电量低"
        case .hotspot:
            return "个人热点"
        default:
            return "灵动岛"
        }
    }

    @ViewBuilder
    private func leftView(kind: ExpandedKind?) -> some View {
        switch kind {
        case .media:
            ArtworkView(artwork: model.media.artwork, size: 26, corner: 7)
        case .timer:
            ZStack {
                Circle().fill(accentOrange.opacity(0.20))
                Image(systemName: "timer").font(.system(size: 12, weight: .semibold)).foregroundColor(accentOrange)
            }.frame(width: 26, height: 26)
        case .timerFinished:
            ZStack {
                Circle().fill(accentGreen.opacity(0.20))
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(accentGreen)
            }.frame(width: 26, height: 26)
        case .charging:
            let b = model.displayedBattery
            let chargingColor = (b.isCharging || b.isCharged) ? accentGreen : accentBlue
            ZStack {
                Circle().fill(chargingColor.opacity(0.18))
                Image(systemName: b.isCharged ? "checkmark" : (b.isCharging ? "bolt.fill" : "battery.75percent"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(chargingColor)
            }.frame(width: 26, height: 26)
        case .volume:
            ZStack {
                Circle().fill(Color.white.opacity(0.10))
                Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.86))
            }.frame(width: 26, height: 26)
        case .recording:
            ZStack {
                Circle().fill((model.recording?.isPaused == true ? accentOrange : accentRed).opacity(0.18))
                if model.recording?.isPaused == true {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(accentOrange)
                } else {
                    Circle().fill(accentRed).frame(width: 9, height: 9)
                        .opacity(0.55 + 0.45 * sin(model.animationPhase * 2 * .pi))
                }
            }.frame(width: 26, height: 26)
        case .airdrop:
            ZStack {
                Circle().fill(accentBlue.opacity(0.20))
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accentBlue)
            }.frame(width: 26, height: 26)
        case .notification:
            ZStack {
                Circle().fill(accentBlue.opacity(0.20))
                Image(systemName: "bell.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accentBlue)
            }.frame(width: 26, height: 26)
        case .brightness:
            ZStack {
                Circle().fill(accentYellow.opacity(0.20))
                Image(systemName: model.brightness < 0.34 ? "sun.min.fill" : "sun.max.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accentYellow)
            }.frame(width: 26, height: 26)
        case .call:
            let incoming = model.call?.phase == .incoming
            let color = incoming ? accentOrange : accentGreen
            ZStack {
                Circle().fill(color.opacity(0.20))
                if incoming {
                    Circle().stroke(color.opacity(0.65), lineWidth: 1.5)
                        .scaleEffect(1 + 0.18 * abs(sin(model.animationPhase * 2 * .pi)))
                        .opacity(0.25 + 0.55 * abs(cos(model.animationPhase * 2 * .pi)))
                }
                Image(systemName: incoming ? "phone.arrow.down.left.fill" : (model.call?.isVideo == true ? "video.fill" : "phone.fill"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(color)
            }.frame(width: 26, height: 26)
        case .focus:
            ZStack {
                Circle().fill(Color(red: 0.55, green: 0.42, blue: 1.0).opacity(0.22))
                Image(systemName: "moon.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.70, green: 0.63, blue: 1.0))
            }.frame(width: 26, height: 26)
        case .privacy:
            HStack(spacing: 4) {
                if model.privacy.camera {
                    Circle().fill(accentGreen).frame(width: 8, height: 8)
                }
                if model.privacy.microphone {
                    Circle().fill(accentOrange).frame(width: 8, height: 8)
                        .opacity(0.65 + 0.35 * sin(model.animationPhase * 2 * .pi))
                }
                if !model.privacy.camera && !model.privacy.microphone {
                    Image(systemName: "lock.shield.fill").font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.8))
                }
            }.frame(width: 26, height: 26)
        case .airpods:
            let name = (model.activeTransient()?.message ?? "").lowercased()
            let symbol = name.contains("pro") ? "airpodspro" : (name.contains("max") ? "airpodsmax" : "airpods")
            ZStack {
                ForEach(0..<2, id: \.self) { index in
                    let p = (model.animationPhase + Double(index) * 0.5).truncatingRemainder(dividingBy: 1.0)
                    Circle()
                        .stroke(Color(red: 0.42, green: 0.82, blue: 1.0).opacity(0.55 * (1 - p)), lineWidth: 1.4)
                        .frame(width: 26, height: 26)
                        .scaleEffect(1 + CGFloat(p) * 0.75)
                        .opacity(model.activeTransient()?.expandedKind == .airpods ? 1 : 0.25)
                }
                Circle().fill(Color(red: 0.30, green: 0.64, blue: 1.0).opacity(0.24))
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.94))
            }.frame(width: 26, height: 26)
        case .lowBattery:
            ZStack {
                Circle().fill(accentRed.opacity(0.20))
                Image(systemName: "battery.25")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accentRed)
            }.frame(width: 26, height: 26)
        case .hotspot:
            ZStack {
                Circle().fill(Color(red: 0.24, green: 0.82, blue: 0.66).opacity(0.20))
                Image(systemName: "personalhotspot")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.32, green: 0.92, blue: 0.76))
            }.frame(width: 26, height: 26)
        default:
            ZStack {
                Circle().fill(Color.white.opacity(0.10))
                Image(systemName: "capsule.portrait.fill").font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.8))
            }.frame(width: 26, height: 26)
        }
    }

    @ViewBuilder
    private func rightView(kind: ExpandedKind?) -> some View {
        switch kind {
        case .media:
            if model.media.isPlaying {
                WaveformView(phase: model.animationPhase, color: .white, barCount: 5)
            } else {
                Image(systemName: "music.note").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.8))
            }
        case .timer:
            Text(formatClock(model.timer.remaining(at: Date())))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.95))
        case .timerFinished:
            Text("时间到")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(accentGreen)
        case .charging:
            let b = model.displayedBattery
            Text("\(b.level)%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor((b.isCharging || b.isCharged) ? accentGreen : .white.opacity(0.92))
        case .volume:
            Text(model.muted ? "静音" : "\(Int((model.volume * 100).rounded()))%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.92))
        case .recording:
            Text(model.recording?.isPaused == true ? "已暂停" : formatClock(model.recording?.elapsed() ?? 0))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.92))
        case .airdrop:
            Text("1 项")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
        case .notification:
            Text("新消息")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
        case .brightness:
            Text("\(Int((model.brightness * 100).rounded()))%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.92))
        case .call:
            let incoming = model.call?.phase == .incoming
            if incoming {
                Text("来电")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(accentOrange)
                    .opacity(0.65 + 0.35 * sin(model.animationPhase * 2 * .pi))
            } else {
                let elapsed = max(0, Date().timeIntervalSince(model.call?.startedAt ?? Date()))
                HStack(spacing: 6) {
                    WaveformView(phase: model.animationPhase, color: accentGreen, barCount: 4, minHeight: 4, maxHeight: 13, barWidth: 2.0, spacing: 1.7)
                    Text(formatClock(elapsed))
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(accentGreen)
                }
            }
        case .focus:
            Text(model.focus.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(red: 0.74, green: 0.68, blue: 1.0))
                .lineLimit(1)
        case .privacy:
            if model.privacy.microphone {
                WaveformView(phase: model.animationPhase, color: accentOrange, barCount: 4, minHeight: 4, maxHeight: 13, barWidth: 2.0, spacing: 1.7)
            } else {
                Text("摄像头")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(accentGreen)
            }
        case .airpods:
            Text("已连接")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(red: 0.54, green: 0.88, blue: 1.0))
        case .lowBattery:
            Text("\(model.displayedBattery.level)%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(accentRed)
        case .hotspot:
            Text("已连接")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(red: 0.40, green: 0.94, blue: 0.78))
        default:
            EmptyView()
        }
    }
}

// MARK: - 展开形态

struct ExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let kind = spec.expandedKind ?? .overview
        VStack(spacing: 0) {
            header(kind: kind)
                .frame(width: spec.size.width, height: spec.headerHeight)
            ExpandedContentView(model: model, store: store, spec: spec)
                .frame(width: spec.size.width, height: spec.contentHeight)
        }
        .frame(width: spec.size.width, height: spec.size.height, alignment: .top)
    }

    private func header(kind: ExpandedKind) -> some View {
        HStack(spacing: 7) {
            Image(systemName: headerIcon(kind))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.62))
                .scaleEffect(kind == .media && model.media.isPlaying ? 1.0 + 0.10 * sin(model.animationPhase * 2 * .pi) : 1.0)
            Text(kind.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.58))
                .lineLimit(1)
            Spacer(minLength: 4)
            CloseButton(model: model, store: store, diameter: 22)
        }
        .padding(.horizontal, 16)
    }

    private func headerIcon(_ kind: ExpandedKind) -> String {
        switch kind {
        case .overview: return "capsule.portrait.fill"
        case .media: return "music.note"
        case .timer: return "timer"
        case .timerFinished: return "checkmark.circle.fill"
        case .charging: return "battery.75percent"
        case .volume: return "speaker.wave.2.fill"
        case .brightness: return "sun.max.fill"
        case .recording: return "record.circle"
        case .airdrop: return "dot.radiowaves.left.and.right"
        case .notification: return "bell.fill"
        case .call: return "phone.fill"
        case .focus: return "moon.fill"
        case .privacy: return "lock.shield.fill"
        case .airpods: return "airpods"
        case .lowBattery: return "battery.25"
        case .hotspot: return "personalhotspot"
        }
    }
}

struct ExpandedContentView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        switch spec.expandedKind ?? .overview {
        case .overview:
            OverviewExpandedView(model: model, store: store, spec: spec)
        case .media:
            MediaExpandedView(model: model, store: store, spec: spec)
        case .timer:
            TimerExpandedView(model: model, store: store, spec: spec, finished: false)
        case .timerFinished:
            TimerExpandedView(model: model, store: store, spec: spec, finished: true)
        case .charging:
            ChargingExpandedView(model: model, spec: spec)
        case .volume:
            VolumeExpandedView(model: model, store: store, spec: spec)
        case .recording:
            RecordingExpandedView(model: model, store: store, spec: spec)
        case .airdrop:
            AirDropExpandedView(model: model, store: store, spec: spec)
        case .notification:
            NotificationExpandedView(model: model, store: store, spec: spec)
        case .brightness:
            BrightnessExpandedView(model: model, store: store, spec: spec)
        case .call:
            CallExpandedView(model: model, store: store, spec: spec)
        case .focus:
            FocusExpandedView(model: model, spec: spec)
        case .privacy:
            PrivacyExpandedView(model: model, spec: spec)
        case .airpods:
            AirPodsExpandedView(model: model, spec: spec)
        case .lowBattery:
            LowBatteryExpandedView(model: model, spec: spec)
        case .hotspot:
            HotspotExpandedView(model: model, spec: spec)
        }
    }
}

// MARK: - 媒体面板

struct MediaExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let m = model.media
        let title = m.title.isEmpty ? "正在播放" : m.title
        let artist = m.artist.isEmpty ? (m.isPlaying ? "系统媒体" : "已暂停") : m.artist
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                ArtworkView(artwork: m.artwork, size: 56, corner: 14)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.96))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(artist)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(1)
                        if m.isPlaying {
                            WaveformView(phase: model.animationPhase,
                                         color: accentBlue,
                                         barCount: 4,
                                         minHeight: 3,
                                         maxHeight: 10,
                                         barWidth: 2.0,
                                         spacing: 1.6)
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    MediaIconButton(model: model, store: store, id: .previous, systemName: "backward.fill", size: 14)
                    MediaIconButton(model: model, store: store, id: .playPause, systemName: m.isPlaying ? "pause.fill" : "play.fill", size: 18, prominent: true)
                    MediaIconButton(model: model, store: store, id: .next, systemName: "forward.fill", size: 14)
                }
            }
            .frame(height: 56)

            MediaLyricsView(model: model)
                .frame(height: 52)

            HStack(spacing: 8) {
                Text(formatMediaTime(m.elapsed))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.45))
                    .frame(width: 34, alignment: .leading)
                MediaProgressBar(model: model, store: store)
                Text("-" + formatMediaTime(max(0, m.duration - m.elapsed)))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.45))
                    .frame(width: 40, alignment: .trailing)
            }
            .frame(height: 16)
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

struct MediaLyricsView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        let lines = model.lyrics
        let index = model.currentLyricIndex(at: model.media.elapsed)
        Group {
            if lines.isEmpty {
                HStack(spacing: 6) {
                    if model.lyricsStatus == .loading {
                        Image(systemName: "music.note")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(accentBlue.opacity(0.85))
                            .opacity(0.55 + 0.45 * sin(model.animationPhase * 2 * .pi))
                        Text("正在获取歌词…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.50))
                    } else {
                        Image(systemName: "text.quote")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.30))
                        Text(model.lyricsStatus == .unavailable ? "暂无歌词" : "歌词")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.38))
                    }
                    Spacer(minLength: 0)
                }
            } else {
                let displayIndex = max(0, min(lines.count - 1, index >= 0 ? index : 0))
                let current = lines[displayIndex]
                let previous = index > 0 ? lines[index - 1].text : ""
                let next = displayIndex + 1 < lines.count ? lines[displayIndex + 1].text : ""
                VStack(alignment: .leading, spacing: 2) {
                    Text(previous.isEmpty ? " " : previous)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.30))
                        .lineLimit(1)
                    Text(current.text)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundColor(.white.opacity(index >= 0 ? 0.98 : 0.55))
                        .lineLimit(1)
                        .shadow(color: accentBlue.opacity(0.45), radius: 6)
                        .contentTransition(.opacity)
                    Text(next.isEmpty ? " " : next)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.22), value: displayIndex)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MediaIconButton: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let id: ControlID
    let systemName: String
    let size: CGFloat
    var prominent: Bool = false

    var body: some View {
        let hover = store.hoveredControl == id
        let pressed = model.pressedControl == id
        Image(systemName: systemName)
            .font(.system(size: size, weight: .semibold))
            .foregroundColor(.white.opacity(pressed ? 1.0 : (hover ? 0.96 : 0.84)))
            .frame(width: prominent ? 34 : 28, height: prominent ? 34 : 28)
            .background(
                Circle().fill(Color.white.opacity(prominent ? (pressed ? 0.26 : (hover ? 0.18 : 0.12)) : (pressed ? 0.16 : (hover ? 0.10 : 0.0))))
            )
            .controlHitArea(id)
            .scaleEffect(pressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.12), value: hover)
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

struct MediaProgressBar: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore

    var body: some View {
        let duration = max(model.media.duration, 0.001)
        let fraction = max(0, min(1, model.media.elapsed / duration))
        let pulse = model.media.isPlaying ? 1.0 + 0.14 * sin(model.animationPhase * 2 * .pi) : 1.0
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(width: width, height: 4)
                Capsule()
                    .fill(LinearGradient(colors: [accentBlue.opacity(0.9), Color.white.opacity(0.95)],
                                         startPoint: .leading,
                                         endPoint: .trailing))
                    .frame(width: max(4, width * fraction), height: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .scaleEffect(pulse)
                    .shadow(color: accentBlue.opacity(model.media.isPlaying ? 0.75 : 0.25), radius: model.media.isPlaying ? 5 : 2)
                    .offset(x: max(0, min(width - 8, width * fraction - 4)))
            }
            .frame(width: width, height: 16)
            .contentShape(Rectangle())
            .controlHitArea(.progress)
        }
        .frame(height: 16)
    }
}

// MARK: - 计时器面板

struct TimerExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec
    let finished: Bool

    var body: some View {
        let now = Date()
        let remaining = finished ? 0 : model.timer.remaining(at: now)
        let progress = finished ? 1.0 : model.timer.progress
        let ringColor = finished ? accentGreen : accentOrange
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: CGFloat(progress))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: finished ? "checkmark" : (model.timer.isPaused ? "pause.fill" : "timer"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
            }
            .frame(width: 58, height: 58)

            VStack(alignment: .leading, spacing: 3) {
                Text(finished ? "00:00" : formatClock(remaining))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.97))
                Text(finished ? "计时完成" : (model.timer.isPaused ? "已暂停" : "剩余时间"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(finished ? accentGreen.opacity(0.95) : .white.opacity(0.55))
            }
            Spacer(minLength: 8)
            if finished {
                CapsuleButton(model: model, store: store, id: .dismissFinished, title: "完成", tint: Color.white.opacity(0.12))
            } else {
                HStack(spacing: 8) {
                    IconCircleButton(model: model, store: store, id: .timerPause, systemName: model.timer.isPaused ? "play.fill" : "pause.fill")
                    CapsuleButton(model: model, store: store, id: .timerCancel, title: "取消", tint: Color.white.opacity(0.12))
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 充电面板

struct ChargingExpandedView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let b = model.displayedBattery
        let level = max(0, min(100, b.level))
        let fraction = Double(level) / 100.0
        let statusText: String = {
            if b.isCharged { return "电池已充满 · 未充电" }
            if b.isCharging {
                if let minutes = b.timeToFull { return "正在充电 · 约 \(minutes) 分钟充满" }
                return "正在充电"
            }
            if b.isPluggedIn { return "已接通电源 · 未充电" }
            return "使用电池 · 未充电"
        }()
        HStack(spacing: 16) {
            ZStack {
                HStack(spacing: 2) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Color.white.opacity(0.45), lineWidth: 1.6)
                            .frame(width: 58, height: 30)
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill((b.isCharging || b.isCharged) ? accentGreen.opacity(0.9) : Color.white.opacity(0.72))
                            .frame(width: max(4, 51 * fraction), height: 22)
                            .padding(.leading, 3.5)
                        if b.isCharging || b.isCharged {
                            Image(systemName: b.isCharged ? "checkmark" : "bolt.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.black.opacity(0.65))
                                .frame(width: 58, height: 30)
                        }
                    }
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 3, height: 10)
                }
            }
            .frame(width: 66, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(level)%")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.97))
                Text(statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            let activeColor = (b.isCharging || b.isCharged) ? accentGreen : accentBlue
            ZStack {
                Circle().fill(activeColor.opacity(0.16))
                Image(systemName: b.isCharged ? "checkmark" : (b.isCharging ? "bolt.fill" : "battery.75percent"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(activeColor)
            }
            .frame(width: 42, height: 42)
        }
        .padding(.horizontal, 22)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 音量面板

struct VolumeExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let pct = Int((model.volume * 100).rounded())
        let symbol: String = {
            if model.muted || model.volume <= 0.001 { return "speaker.slash.fill" }
            if model.volume < 0.34 { return "speaker.wave.1.fill" }
            if model.volume < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        }()
        HStack(spacing: 14) {
            IconCircleButton(model: model, store: store, id: .volumeMute, systemName: symbol, diameter: 34)
            VolumeSlider(model: model, store: store)
            Text(model.muted ? "静音" : "\(pct)%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.92))
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

struct VolumeSlider: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore

    var body: some View {
        let value = model.muted ? 0 : max(0, min(1, model.volume))
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(width: width, height: 8)
                Capsule().fill(Color.white.opacity(0.92)).frame(width: max(8, width * value), height: 8)
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: Color.black.opacity(0.35), radius: 4, y: 1)
                    .offset(x: max(0, min(width - 18, width * value - 9)))
            }
            .frame(width: width, height: 28)
            .contentShape(Rectangle())
            .controlHitArea(.volumeSlider)
        }
        .frame(height: 28)
    }
}


// MARK: - 亮度面板

struct BrightnessExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let pct = Int((model.brightness * 100).rounded())
        let symbol = model.brightness < 0.34 ? "sun.min.fill" : "sun.max.fill"
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.white.opacity(0.10))
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(accentYellow)
            }
            .frame(width: 34, height: 34)
            BrightnessSlider(model: model, store: store)
            Text("\(pct)%")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.92))
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

struct BrightnessSlider: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore

    var body: some View {
        let value = max(0, min(1, model.brightness))
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(width: width, height: 8)
                Capsule().fill(Color.white.opacity(0.92)).frame(width: max(8, width * value), height: 8)
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: Color.black.opacity(0.35), radius: 4, y: 1)
                    .offset(x: max(0, min(width - 18, width * value - 9)))
            }
            .frame(width: width, height: 28)
            .contentShape(Rectangle())
            .controlHitArea(.brightnessSlider)
        }
        .frame(height: 28)
    }
}

// MARK: - 录制指示面板

struct RecordingExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let rec = model.recording
        let paused = rec?.isPaused == true
        let elapsed = rec?.elapsed() ?? 0
        let pulse = 0.55 + 0.45 * sin(model.animationPhase * 2 * .pi)
        let stateColor = paused ? accentOrange : accentRed
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(stateColor.opacity(0.18)).frame(width: 34, height: 34)
                if paused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(accentOrange)
                } else {
                    Circle().fill(accentRed).frame(width: 11, height: 11).opacity(pulse)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(formatClock(elapsed))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(paused ? 0.72 : 0.97))
                Text(rec?.isDemo == true ? (paused ? "录制指示已暂停（演示）" : "录制指示（演示，不截取屏幕）") : (paused ? "录屏已暂停" : "正在录屏"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            HStack(spacing: 8) {
                CapsuleButton(model: model, store: store, id: .pauseRecording, title: paused ? "继续" : "暂停", systemName: paused ? "play.fill" : "pause.fill", tint: accentBlue.opacity(0.72))
                CapsuleButton(model: model, store: store, id: .stopRecording, title: "停止", systemName: "stop.fill", tint: accentRed.opacity(0.85))
            }
        }
        .padding(.horizontal, 16)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 隔空投送面板

struct AirDropExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(LinearGradient(colors: [accentBlue.opacity(0.88), Color(red: 0.32, green: 0.82, blue: 0.78)],
                                              startPoint: .topLeading,
                                              endPoint: .bottomTrailing))
                Image(systemName: "iphone").font(.system(size: 21, weight: .semibold)).foregroundColor(.white)
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text("隔空投送")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.96))
                Text(model.airDrop?.message ?? "来自 iPhone 的 1 个项目")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.56))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            CapsuleButton(model: model, store: store, id: .airdropAccept, title: "接收", tint: accentBlue.opacity(0.75))
        }
        .padding(.horizontal, 20)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}


// MARK: - 系统通知面板

struct NotificationExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    @ObservedObject var transition: IslandTransitionState
    let spec: WindowSpec

    init(model: IslandModel, store: WindowSpecStore, spec: WindowSpec) {
        self.model = model
        self.store = store
        self.spec = spec
        _transition = ObservedObject(wrappedValue: store.transition)
    }

    var body: some View {
        let item = model.notifications.first
        let remaining = max(0, model.notifications.count - 1)
        let iconPopped = transition.iconPopped
        HStack(alignment: .center, spacing: 12) {
            NotificationAppIconView(item: item)
                .frame(width: 46, height: 46)
                .scaleEffect(iconPopped ? 1 : 0.55)
                .opacity(iconPopped ? 1 : 0)
                .rotationEffect(.degrees(iconPopped ? 0 : -10))
                .scaleEffect(x: iconPopped ? 1 : 0.5, y: iconPopped ? 1 : 0.72)
                .onAppear {
                    transition.iconPopped = false
                    withAnimation(.interpolatingSpring(mass: 0.8, stiffness: 230, damping: 7.5, initialVelocity: 2).delay(0.06)) {
                        transition.iconPopped = true
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item?.appName ?? "系统通知")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.62))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(formatNotificationTime(item?.deliveredAt ?? Date()))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                        .lineLimit(1)
                }
                Text(item?.title ?? "通知")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.96))
                    .lineLimit(1)
                if let subtitle = item?.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.66))
                        .lineLimit(1)
                }
                if let body = item?.body, !body.isEmpty {
                    Text(body)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                if remaining > 0 {
                    Text("还有 \(remaining) 条")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                CapsuleButton(model: model, store: store, id: .dismissNotification, title: "知道了", tint: Color.white.opacity(0.12))
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

struct NotificationAppIconView: View {
    let item: NotificationItem?

    var body: some View {
        ZStack {
            if let icon = item?.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.26, green: 0.50, blue: 1.0),
                                                  Color(red: 0.55, green: 0.34, blue: 0.96)],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: "bell.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white.opacity(0.94))
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 0.7))
    }
}

func formatNotificationTime(_ date: Date) -> String {
    let elapsed = Date().timeIntervalSince(date)
    if elapsed >= 0 && elapsed < 60 { return "刚刚" }
    if elapsed >= 60 && elapsed < 3600 { return "\(Int(elapsed / 60)) 分钟前" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
}

// MARK: - 通话面板

struct CallExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let c = model.call
        let incoming = c?.phase == .incoming
        let accent = incoming ? accentOrange : accentGreen
        let elapsed = max(0, Date().timeIntervalSince(c?.startedAt ?? Date()))
        let pulse = 0.5 + 0.5 * abs(sin(model.animationPhase * 2 * .pi))
        HStack(spacing: 12) {
            ZStack {
                if incoming {
                    Circle()
                        .stroke(accent.opacity(0.55), lineWidth: 1.6)
                        .frame(width: 44, height: 44)
                        .scaleEffect(1 + 0.22 * pulse)
                        .opacity(0.65 * (1 - pulse * 0.85))
                }
                Circle().fill(accent.opacity(0.20)).frame(width: 44, height: 44)
                Image(systemName: incoming ? "phone.arrow.down.left.fill" : (c?.isVideo == true ? "video.fill" : "phone.fill"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text((c?.caller.isEmpty == false) ? c!.caller : (incoming ? "未知来电" : "通话中"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white.opacity(0.97))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if model.privacy.camera {
                        Circle().fill(accentGreen).frame(width: 6, height: 6)
                    }
                    if model.privacy.microphone {
                        Circle().fill(accentOrange).frame(width: 6, height: 6)
                    }
                    Text("\(c?.appName ?? "通话") · \(c?.callType ?? "语音通话")\(incoming ? " 来电" : "")")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.60))
                        .lineLimit(1)
                    if !incoming {
                        Text("·").foregroundColor(.white.opacity(0.35))
                        Text(formatClock(elapsed))
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(accentGreen)
                        WaveformView(phase: model.animationPhase, color: accentGreen, barCount: 5, minHeight: 4, maxHeight: 14, barWidth: 2.0, spacing: 1.8)
                    }
                }
            }
            Spacer(minLength: 4)
            if incoming {
                HStack(spacing: 7) {
                    CapsuleButton(model: model, store: store, id: .callHangup, title: "挂断", systemName: "phone.down.fill", tint: accentRed.opacity(0.85))
                    CapsuleButton(model: model, store: store, id: .callAccept, title: "接听", systemName: "phone.fill", tint: accentGreen.opacity(0.88))
                }
            } else {
                HStack(spacing: 7) {
                    IconCircleButton(model: model, store: store, id: .callMute,
                                     systemName: (c?.isMuted == true) ? "mic.slash.fill" : "mic.fill", diameter: 32)
                    IconCircleButton(model: model, store: store, id: .callSpeaker,
                                     systemName: (c?.speakerOn == true) ? "speaker.wave.2.fill" : "speaker.wave.1.fill", diameter: 32)
                    CapsuleButton(model: model, store: store, id: .callHangup, title: "挂断", systemName: "phone.down.fill", tint: accentRed.opacity(0.85))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 专注模式面板

struct FocusExpandedView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                Circle().fill(Color(red: 0.55, green: 0.42, blue: 1.0).opacity(0.20)).frame(width: 42, height: 42)
                Image(systemName: "moon.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(Color(red: 0.74, green: 0.68, blue: 1.0))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.focus.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.96))
                    .lineLimit(1)
                Text("专注模式已开启 · 通知已静音")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
            }
            Spacer(minLength: 4)
            InfoPill(text: "专注中")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 隐私指示面板

struct PrivacyExpandedView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let camera = model.privacy.camera
        let mic = model.privacy.microphone
        HStack(spacing: 13) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(accentGreen.opacity(camera ? 0.22 : 0.08)).frame(width: 30, height: 30)
                    Circle().fill(camera ? accentGreen : Color.white.opacity(0.22)).frame(width: 11, height: 11)
                }
                ZStack {
                    Circle().fill(accentOrange.opacity(mic ? 0.22 : 0.08)).frame(width: 30, height: 30)
                    Circle().fill(mic ? accentOrange : Color.white.opacity(0.22)).frame(width: 11, height: 11)
                        .scaleEffect(mic ? 1.0 + 0.10 * sin(model.animationPhase * 2 * .pi) : 1.0)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text((camera && mic) ? "摄像头与麦克风使用中" : (camera ? "摄像头使用中" : "麦克风使用中"))
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.96))
                    .lineLimit(1)
                Text("隐私指示器 · 由系统调用状态实时检测")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if mic {
                WaveformView(phase: model.animationPhase, color: accentOrange, barCount: 6, minHeight: 5, maxHeight: 20, barWidth: 2.4, spacing: 2.4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - AirPods 连接面板

struct AirPodsExpandedView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let name = model.activeTransient()?.message ?? "AirPods"
        let lower = name.lowercased()
        let symbol = lower.contains("pro") ? "airpodspro" : (lower.contains("max") ? "airpodsmax" : "airpods")
        HStack(spacing: 14) {
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    let p = (model.animationPhase + Double(index) / 3.0).truncatingRemainder(dividingBy: 1.0)
                    Circle()
                        .stroke(Color(red: 0.42, green: 0.82, blue: 1.0).opacity(0.65 * (1 - p)), lineWidth: 1.6)
                        .frame(width: 44, height: 44)
                        .scaleEffect(1 + CGFloat(p) * 0.85)
                }
                Circle().fill(LinearGradient(colors: [Color(red: 0.22, green: 0.58, blue: 1.0), Color(red: 0.24, green: 0.84, blue: 0.78)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                    .scaleEffect(1 + 0.08 * sin(model.animationPhase * 2 * .pi))
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.96))
                    .lineLimit(1)
                Text("AirPods 已连接 · 音频输出已切换")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.56))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            WaveformView(phase: model.animationPhase, color: Color(red: 0.54, green: 0.88, blue: 1.0), barCount: 5, minHeight: 5, maxHeight: 18)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 低电量面板

struct LowBatteryExpandedView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let b = model.displayedBattery
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(accentRed.opacity(0.18)).frame(width: 42, height: 42)
                Image(systemName: "battery.25")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(accentRed)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(b.level)%")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(accentRed)
                Text("电量低 · 请连接充电器")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.58))
            }
            Spacer(minLength: 4)
            InfoPill(text: "低电量提醒")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 个人热点面板

struct HotspotExpandedView: View {
    @ObservedObject var model: IslandModel
    let spec: WindowSpec

    var body: some View {
        let name = model.hotspotName.isEmpty ? (model.activeTransient()?.message ?? "个人热点") : model.hotspotName
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color(red: 0.24, green: 0.82, blue: 0.66).opacity(0.20)).frame(width: 42, height: 42)
                Image(systemName: "personalhotspot")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(Color(red: 0.36, green: 0.94, blue: 0.78))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("个人热点已连接")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.96))
                Text(name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.56))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            InfoPill(text: "热点")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

// MARK: - 概览面板

struct OverviewExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let spec: WindowSpec

    var body: some View {
        let sipText = SIPStatus.isFullyEnabled ? "SIP 已开启 · 纯用户态，无需关闭系统保护" : "SIP 调试限制已解除 · 纯用户态实现"
        HStack(alignment: .center, spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.25, green: 0.52, blue: 1.0), Color(red: 0.58, green: 0.32, blue: 1.0)],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: "capsule.portrait.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 3) {
                Text("DynamicEnabler")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white.opacity(0.97))
                Text(sipText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.56))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            UpdateChip(model: model, store: store)
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .frame(width: spec.size.width, height: spec.contentHeight)
    }
}

struct UpdateChip: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore

    var body: some View {
        let update = model.update
        let hover = store.hoveredControl == .updateAction
        let pressed = model.pressedControl == .updateAction
        let tint: Color = {
            switch update.phase {
            case .idle, .checking, .upToDate:
                return Color.white.opacity(0.10)
            case .available, .downloading:
                return Color(red: 0.20, green: 0.50, blue: 1.0).opacity(0.72)
            case .downloaded:
                return Color(red: 0.16, green: 0.72, blue: 0.42).opacity(0.78)
            case .failed:
                return Color(red: 0.92, green: 0.35, blue: 0.28).opacity(0.72)
            }
        }()
        let iconColor: Color = {
            switch update.phase {
            case .downloaded, .upToDate:
                return Color(red: 0.48, green: 0.96, blue: 0.72)
            case .failed:
                return Color(red: 1.0, green: 0.68, blue: 0.62)
            case .available, .downloading:
                return Color(red: 0.62, green: 0.84, blue: 1.0)
            default:
                return Color.white.opacity(0.68)
            }
        }()
        HStack(spacing: 4) {
            Image(systemName: update.chipIcon)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(iconColor)
            Text(update.chipTitle)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white.opacity(pressed ? 1.0 : 0.90))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
            Capsule()
                .fill(tint)
                .overlay(Capsule().fill(Color.white.opacity(pressed ? 0.16 : (hover ? 0.08 : 0.0))))
        )
        .overlay(
            Capsule()
                .trim(from: 0, to: max(0.02, update.phase == .downloading ? update.progress : 0))
                .stroke(Color.white.opacity(update.phase == .downloading ? 0.75 : 0), lineWidth: 1.4)
        )
        .controlHitArea(.updateAction)
        .scaleEffect(pressed ? 0.95 : 1.0)
        .animation(.easeOut(duration: 0.12), value: hover)
        .help("当前版本 v\(update.currentVersion)")
        .fixedSize()
    }
}

struct InfoPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.white.opacity(0.68))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .fixedSize()
    }
}

// MARK: - 通用按钮

struct CloseButton: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    var diameter: CGFloat = 22

    var body: some View {
        let hover = store.hoveredControl == .collapse
        let pressed = model.pressedControl == .collapse
        Image(systemName: "xmark")
            .font(.system(size: diameter * 0.38, weight: .bold))
            .foregroundColor(.white.opacity(pressed ? 1.0 : (hover ? 0.86 : 0.68)))
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(Color.white.opacity(pressed ? 0.24 : (hover ? 0.14 : 0.08))))
            .controlHitArea(.collapse)
            .scaleEffect(pressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.1), value: hover)
    }
}

struct IconCircleButton: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let id: ControlID
    let systemName: String
    var diameter: CGFloat = 32

    var body: some View {
        let hover = store.hoveredControl == id
        let pressed = model.pressedControl == id
        Image(systemName: systemName)
            .font(.system(size: diameter * 0.40, weight: .semibold))
            .foregroundColor(.white.opacity(0.92))
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(Color.white.opacity(pressed ? 0.24 : (hover ? 0.16 : 0.10))))
            .controlHitArea(id)
            .scaleEffect(pressed ? 0.93 : 1.0)
            .animation(.easeOut(duration: 0.1), value: hover)
    }
}

struct CapsuleButton: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let id: ControlID
    let title: String
    var systemName: String? = nil
    var tint: Color = Color.white.opacity(0.12)

    var body: some View {
        let hover = store.hoveredControl == id
        let pressed = model.pressedControl == id
        HStack(spacing: 4) {
            if let systemName {
                Image(systemName: systemName).font(.system(size: 10, weight: .bold))
            }
            Text(title).font(.system(size: 12, weight: .semibold))
        }
        .foregroundColor(.white.opacity(pressed ? 1.0 : 0.92))
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(
            Capsule()
                .fill(tint)
                .overlay(Capsule().fill(Color.white.opacity(pressed ? 0.14 : (hover ? 0.07 : 0.0))))
        )
        .controlHitArea(id)
        .scaleEffect(pressed ? 0.95 : 1.0)
        .animation(.easeOut(duration: 0.1), value: hover)
    }
}

struct QuickChip: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var store: WindowSpecStore
    let id: ControlID
    let title: String
    let systemName: String

    var body: some View {
        let hover = store.hoveredControl == id
        let pressed = model.pressedControl == id
        HStack(spacing: 3) {
            Image(systemName: systemName).font(.system(size: 9, weight: .bold))
            Text(title).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundColor(.white.opacity(0.92))
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(Capsule().fill(Color.white.opacity(pressed ? 0.24 : (hover ? 0.16 : 0.10))))
        .controlHitArea(id)
        .fixedSize()
    }
}

// MARK: - 图形组件

struct ArtworkView: View {
    let artwork: NSImage?
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.20, green: 0.45, blue: 0.95),
                                    Color(red: 0.60, green: 0.30, blue: 0.95),
                                    Color(red: 0.95, green: 0.45, blue: 0.55)],
                           startPoint: .topLeading,
                           endPoint: .bottomTrailing)
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.7))
    }
}

struct WaveformView: View {
    let phase: Double
    let color: Color
    var barCount: Int = 5
    var minHeight: CGFloat = 5
    var maxHeight: CGFloat = 17
    var barWidth: CGFloat = 2.2
    var spacing: CGFloat = 2.2

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { index in
                let p = (phase + Double(index) * 0.17).truncatingRemainder(dividingBy: 1.0)
                let amp = 0.25 + 0.75 * abs(sin(p * Double.pi * 2))
                Capsule()
                    .fill(color)
                    .frame(width: barWidth, height: minHeight + CGFloat(amp) * (maxHeight - minHeight))
            }
        }
        .frame(height: maxHeight)
    }
}

// MARK: - 演示素材

enum DemoAssets {
    static func artwork() -> NSImage {
        let size = NSSize(width: 300, height: 300)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }
        let rect = NSRect(origin: .zero, size: size)
        if let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0.08, green: 0.18, blue: 0.55, alpha: 1),
            NSColor(calibratedRed: 0.42, green: 0.20, blue: 0.70, alpha: 1),
            NSColor(calibratedRed: 0.92, green: 0.42, blue: 0.50, alpha: 1)
        ]) {
            gradient.draw(in: rect, angle: 35)
        }
        // 星点
        NSColor.white.withAlphaComponent(0.7).setFill()
        let stars: [(CGFloat, CGFloat, CGFloat)] = [
            (40, 250, 2.2), (92, 270, 1.4), (150, 244, 1.8), (210, 268, 1.2), (258, 240, 2.0),
            (72, 208, 1.2), (230, 196, 1.5), (170, 214, 1.1), (34, 170, 1.3), (266, 162, 1.6)
        ]
        for (x, y, r) in stars {
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: r, height: r)).fill()
        }
        // 星球
        let planetRect = NSRect(x: 168, y: 52, width: 110, height: 110)
        if let planetGradient = NSGradient(colors: [
            NSColor(calibratedRed: 1.0, green: 0.68, blue: 0.42, alpha: 1),
            NSColor(calibratedRed: 0.92, green: 0.34, blue: 0.55, alpha: 1)
        ]) {
            planetGradient.draw(in: NSBezierPath(ovalIn: planetRect), angle: 60)
        }
        let ringPath = NSBezierPath(ovalIn: NSRect(x: 142, y: 86, width: 162, height: 42))
        ringPath.lineWidth = 5
        NSColor.white.withAlphaComponent(0.5).setStroke()
        ringPath.stroke()
        // 中心音符
        let note = "♫" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 84, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.9)
        ]
        let noteSize = note.size(withAttributes: attrs)
        note.draw(at: NSPoint(x: (300 - noteSize.width) / 2, y: 96), withAttributes: attrs)
        return image
    }
}

// MARK: - 时间格式

func formatClock(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, ceil(seconds)))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%02d:%02d", m, s)
}

func formatMediaTime(_ seconds: Double) -> String {
    let total = Int(max(0, seconds))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%d:%02d", m, s)
}