import AppKit
import CoreGraphics
import Darwin
import Foundation

/// 监听并调节主显示器亮度（通过系统 DisplayServices，纯用户态）
final class BrightnessMonitor {
    typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    var onChange: ((Double) -> Void)?

    private var handle: UnsafeMutableRawPointer?
    private var getFn: GetFn?
    private var setFn: SetFn?
    private var displayID: CGDirectDisplayID = DisplayEnvironment.preferredBrightnessDisplayID()
    private var lastBrightness: Double = -1
    private var suppressUntil = Date.distantPast
    private var pollTimer: Timer?
    private var started = false

    init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        if let h = dlopen(path, RTLD_LAZY | RTLD_LOCAL) {
            handle = h
            if let sym = dlsym(h, "DisplayServicesGetBrightness") {
                getFn = unsafeBitCast(sym, to: GetFn.self)
            }
            if let sym = dlsym(h, "DisplayServicesSetBrightness") {
                setFn = unsafeBitCast(sym, to: SetFn.self)
            }
        }
    }

    deinit {
        if let handle { dlclose(handle) }
    }

    var isAvailable: Bool {
        guard getFn != nil, setFn != nil else { return false }
        return readRaw() != nil
    }

    func current() -> Double? {
        readRaw()
    }

    func start() {
        guard !started else { return }
        started = true
        displayID = DisplayEnvironment.preferredBrightnessDisplayID()
        lastBrightness = readRaw() ?? -1
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        guard started else { return }
        started = false
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// 屏幕参数变化后重新绑定内置显示屏并静默同步当前亮度（AirPlay 投屏时仍读取内置屏）
    func refreshDisplay() {
        displayID = DisplayEnvironment.preferredBrightnessDisplayID()
        lastBrightness = readRaw() ?? -1
    }

    func setBrightness(_ value: Double) {
        guard let setFn else { return }
        displayID = DisplayEnvironment.preferredBrightnessDisplayID()
        let clamped = Float(max(0, min(1, value)))
        suppressUntil = Date().addingTimeInterval(0.45)
        lastBrightness = Double(clamped)
        _ = setFn(displayID, clamped)
    }

    private func readRaw() -> Double? {
        guard let getFn else { return nil }
        var value: Float = 0
        let rc = getFn(displayID, &value)
        guard rc == 0, value.isFinite, value >= 0, value <= 1.001 else { return nil }
        return Double(max(0, min(1, value)))
    }

    private func poll() {
        guard started, let raw = readRaw() else { return }
        if Date() < suppressUntil {
            lastBrightness = raw
            return
        }
        if lastBrightness < 0 {
            lastBrightness = raw
            return
        }
        if abs(raw - lastBrightness) >= 0.004 {
            lastBrightness = raw
            onChange?(raw)
        }
    }
}
