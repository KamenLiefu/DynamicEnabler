import Foundation
import IOKit
import IOKit.ps

/// 电池与电源事件监听（IOKit Power Sources + AppleSmartBattery 交叉校验 + 定时轮询兜底）
final class PowerMonitor {
    var onChange: ((BatteryState) -> Void)?
    private var runLoopSource: CFRunLoopSource?
    private var pollTimer: Timer?
    private var started = false
    private var lastEmittedState: BatteryState?

    private struct IOPSBattery {
        var level: Int
        var charging: Bool
        var plugged: Bool
        var charged: Bool
        var timeToFull: Int?
    }

    static func readState() -> BatteryState {
        let iops = readIOPS()
        let registry = readRegistryBattery()
        guard iops != nil || registry != nil else { return BatteryState() }

        let level = max(0, min(100, iops?.level ?? registry?.level ?? 0))
        let plugged = registry?.plugged ?? iops?.plugged ?? false
        let charged = plugged && (registry?.charged ?? iops?.charged ?? false)
        // 未接通电源时一定不处于充电/充满状态；已充满时也不再标记为正在充电
        let charging = plugged && !charged && (registry?.charging ?? iops?.charging ?? false)
        var timeToFull: Int? = nil
        if charging {
            if let t = iops?.timeToFull, t > 0 {
                timeToFull = t
            } else if let t = registry?.timeToFull, t > 0 {
                timeToFull = t
            }
        }
        return BatteryState(available: true,
                            level: level,
                            isCharging: charging,
                            isPluggedIn: plugged,
                            isCharged: charged,
                            timeToFull: timeToFull)
    }

    private static func readIOPS() -> IOPSBattery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            let type = desc[kIOPSTypeKey as String] as? String ?? ""
            guard type == kIOPSInternalBatteryType else { continue }
            let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.intValue ?? 0
            let maximum = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.intValue ?? 100
            let level = maximum > 0 ? Int((Double(current) / Double(maximum) * 100.0).rounded()) : current
            let charging = (desc[kIOPSIsChargingKey as String] as? NSNumber)?.boolValue ?? false
            let charged = (desc[kIOPSIsChargedKey as String] as? NSNumber)?.boolValue ?? false
            let state = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            let plugged = state == kIOPSACPowerValue
            var timeToFull: Int? = nil
            if let t = (desc[kIOPSTimeToFullChargeKey as String] as? NSNumber)?.intValue, t > 0 {
                timeToFull = t
            }
            return IOPSBattery(level: level,
                               charging: charging,
                               plugged: plugged,
                               charged: charged,
                               timeToFull: timeToFull)
        }
        return nil
    }

    private static func readRegistryBattery() -> IOPSBattery? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        let plugged = boolValue(dict["ExternalConnected"]) ?? false
        let charging = boolValue(dict["IsCharging"]) ?? false
        let charged = boolValue(dict["FullyCharged"]) ?? false
        var level = 0
        if let current = intValue(dict["CurrentCapacity"]),
           let maximum = intValue(dict["MaxCapacity"]),
           maximum > 0 {
            level = Int((Double(current) / Double(maximum) * 100.0).rounded())
        } else if let current = intValue(dict["CurrentCapacity"]) {
            level = current
        }
        var timeToFull: Int? = nil
        if let t = intValue(dict["TimeToFullCharge"]), t > 0 {
            timeToFull = t
        }
        return IOPSBattery(level: level,
                           charging: charging,
                           plugged: plugged,
                           charged: charged,
                           timeToFull: timeToFull)
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let integer = value as? Int { return integer }
        return nil
    }

    private func emit(_ state: BatteryState) {
        if Thread.isMainThread {
            guard state != lastEmittedState else { return }
            lastEmittedState = state
            onChange?(state)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.emit(state)
            }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        lastEmittedState = PowerMonitor.readState()

        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            let state = PowerMonitor.readState()
            DispatchQueue.main.async {
                monitor.emit(state)
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }

        // 轮询兜底：避免个别系统上 IOKit 通知延迟或漏发导致充电状态显示滞后
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.started else { return }
            self.emit(PowerMonitor.readState())
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        pollTimer?.invalidate()
        pollTimer = nil
        started = false
        lastEmittedState = nil
    }
}
