import Foundation
import IOKit.ps

/// 电池与电源事件监听（IOKit Power Sources）
final class PowerMonitor {
    var onChange: ((BatteryState) -> Void)?
    private var runLoopSource: CFRunLoopSource?
    private var started = false

    static func readState() -> BatteryState {
        var result = BatteryState()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return result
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
            result = BatteryState(available: true,
                                  level: max(0, min(100, level)),
                                  isCharging: charging,
                                  isPluggedIn: plugged,
                                  isCharged: charged,
                                  timeToFull: timeToFull)
            return result
        }
        return result
    }

    func start() {
        guard !started else { return }
        started = true
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            let state = PowerMonitor.readState()
            DispatchQueue.main.async {
                monitor.onChange?(state)
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        started = false
    }
}
