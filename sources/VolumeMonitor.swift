import CoreAudio
import Foundation

private func volumePropertyListener(_ objectID: AudioObjectID,
                                    _ numberAddresses: UInt32,
                                    _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
                                    _ clientData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let clientData else { return noErr }
    let monitor = Unmanaged<VolumeMonitor>.fromOpaque(clientData).takeUnretainedValue()
    let selector: AudioObjectPropertySelector
    if numberAddresses > 0 {
        selector = addresses.pointee.mSelector
    } else {
        selector = 0
    }
    monitor.handlePropertyChange(selector: selector)
    return noErr
}

/// 监听系统默认输出设备的音量与静音变化（不注入任何进程）
final class VolumeMonitor {
    var onChange: ((Double, Bool) -> Void)?
    var onDeviceChange: (() -> Void)?
    /// 当前默认输出是否为 AirPlay（投屏）设备
    private(set) var isDefaultOutputAirPlay = false

    private let systemObject = AudioObjectID(kAudioObjectSystemObject)
    private var deviceID: AudioDeviceID = kAudioObjectUnknown
    private var volumeElement: UInt32 = kAudioObjectPropertyElementMain
    private var muteElement: UInt32 = kAudioObjectPropertyElementMain
    private var installed: [(AudioObjectID, AudioObjectPropertyAddress)] = []
    private var defaultDeviceInstalled = false
    private var suppressUntil = Date.distantPast
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        addDefaultDeviceListener()
        bindDefaultDevice()
    }

    func stop() {
        guard started else { return }
        started = false
        removeDeviceListeners()
        if defaultDeviceInstalled {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListener(systemObject, &addr, volumePropertyListener,
                                              Unmanaged.passUnretained(self).toOpaque())
            defaultDeviceInstalled = false
        }
        isDefaultOutputAirPlay = false
    }

    func current() -> (volume: Double, muted: Bool) {
        guard deviceID != kAudioObjectUnknown else { return (0, false) }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                              mScope: kAudioObjectPropertyScopeOutput,
                                              mElement: volumeElement)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value)
        let vol = status == noErr ? Double(max(0, min(1, value))) : 0
        var muteValue: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioObjectPropertyScopeOutput,
                                                  mElement: muteElement)
        let muteStatus = AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muteValue)
        let muted = muteStatus == noErr ? muteValue != 0 : false
        return (vol, muted)
    }

    /// 读取内置扬声器（本机）的音量与静音状态，供投屏期间保持原值显示
    func localOutputCurrent() -> (volume: Double, muted: Bool)? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &devices) == noErr else { return nil }
        for device in devices where device != kAudioObjectUnknown {
            guard transportType(of: device) == kAudioDeviceTransportTypeBuiltIn else { continue }
            var streamAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                        mScope: kAudioDevicePropertyScopeOutput,
                                                        mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streamAddr, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }
            if let state = readState(on: device) { return state }
        }
        return nil
    }

    private func transportType(of device: AudioDeviceID) -> UInt32 {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private func readState(on device: AudioDeviceID) -> (volume: Double, muted: Bool)? {
        let vEl = findElement(for: kAudioDevicePropertyVolumeScalar,
                              defaultElement: kAudioObjectPropertyElementMain,
                              device: device)
        let mEl = findElement(for: kAudioDevicePropertyMute,
                              defaultElement: kAudioObjectPropertyElementMain,
                              device: device)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                              mScope: kAudioObjectPropertyScopeOutput,
                                              mElement: vEl)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
        var muteValue: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioObjectPropertyScopeOutput,
                                                  mElement: mEl)
        let muteStatus = AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &muteSize, &muteValue)
        let muted = muteStatus == noErr ? muteValue != 0 : false
        return (Double(max(0, min(1, value))), muted)
    }

    func setVolume(_ value: Double) {
        guard deviceID != kAudioObjectUnknown else { return }
        suppressUntil = Date().addingTimeInterval(0.35)
        var v = Float32(max(0, min(1, value)))
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                              mScope: kAudioObjectPropertyScopeOutput,
                                              mElement: volumeElement)
        AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    func setMuted(_ muted: Bool) {
        guard deviceID != kAudioObjectUnknown else { return }
        suppressUntil = Date().addingTimeInterval(0.35)
        var m: UInt32 = muted ? 1 : 0
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                              mScope: kAudioObjectPropertyScopeOutput,
                                              mElement: muteElement)
        AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }

    private func addDefaultDeviceListener() {
        guard !defaultDeviceInstalled else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectAddPropertyListener(systemObject, &addr, volumePropertyListener,
                                                    Unmanaged.passUnretained(self).toOpaque())
        defaultDeviceInstalled = status == noErr
    }

    private func removeDeviceListeners() {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        for (object, var addr) in installed {
            AudioObjectRemovePropertyListener(object, &addr, volumePropertyListener, pointer)
        }
        installed.removeAll()
    }

    private func bindDefaultDevice() {
        removeDeviceListeners()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else {
            deviceID = kAudioObjectUnknown
            isDefaultOutputAirPlay = false
            return
        }
        deviceID = device
        isDefaultOutputAirPlay = transportType(of: device) == kAudioDeviceTransportTypeAirPlay

        volumeElement = findElement(for: kAudioDevicePropertyVolumeScalar, defaultElement: kAudioObjectPropertyElementMain)
        muteElement = findElement(for: kAudioDevicePropertyMute, defaultElement: kAudioObjectPropertyElementMain)

        let pointer = Unmanaged.passUnretained(self).toOpaque()
        var volumeAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                    mScope: kAudioObjectPropertyScopeOutput,
                                                    mElement: volumeElement)
        if AudioObjectAddPropertyListener(device, &volumeAddr, volumePropertyListener, pointer) == noErr {
            installed.append((device, volumeAddr))
        }
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                  mScope: kAudioObjectPropertyScopeOutput,
                                                  mElement: muteElement)
        if AudioObjectAddPropertyListener(device, &muteAddr, volumePropertyListener, pointer) == noErr {
            installed.append((device, muteAddr))
        }
    }

    private func findElement(for selector: AudioObjectPropertySelector,
                             defaultElement: UInt32,
                             device: AudioDeviceID? = nil) -> UInt32 {
        let target = device ?? deviceID
        let candidates: [UInt32] = [kAudioObjectPropertyElementMain, 1, 2, 3, 4, 5, 6, 7, 8]
        for element in candidates {
            var addr = AudioObjectPropertyAddress(mSelector: selector,
                                                  mScope: kAudioObjectPropertyScopeOutput,
                                                  mElement: element)
            if AudioObjectHasProperty(target, &addr) {
                var value: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(target, &addr, 0, nil, &size, &value) == noErr {
                    return element
                }
            }
        }
        return defaultElement
    }

    func handlePropertyChange(selector: AudioObjectPropertySelector) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.started else { return }
            if selector == kAudioHardwarePropertyDefaultOutputDevice {
                self.bindDefaultDevice()
                let state = self.current()
                self.onDeviceChange?()
                self.onChange?(state.volume, state.muted)
                return
            }
            if Date() < self.suppressUntil { return }
            let state = self.current()
            self.onChange?(state.volume, state.muted)
        }
    }
}
