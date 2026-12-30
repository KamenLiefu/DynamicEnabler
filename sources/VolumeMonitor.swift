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
            return
        }
        deviceID = device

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

    private func findElement(for selector: AudioObjectPropertySelector, defaultElement: UInt32) -> UInt32 {
        let candidates: [UInt32] = [kAudioObjectPropertyElementMain, 1, 2, 3, 4, 5, 6, 7, 8]
        for element in candidates {
            var addr = AudioObjectPropertyAddress(mSelector: selector,
                                                  mScope: kAudioObjectPropertyScopeOutput,
                                                  mElement: element)
            if AudioObjectHasProperty(deviceID, &addr) {
                var value: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr {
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
