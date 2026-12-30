import AppKit
import ApplicationServices
import CoreAudio
import CoreMediaIO
import Foundation
import SystemConfiguration

// MARK: - 辅助功能读取工具

func axStringValue(_ element: AXUIElement, _ attribute: String) -> String {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value else { return "" }
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return n.stringValue }
    if let a = value as? NSAttributedString { return a.string }
    return ""
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success, let value else { return [] }
    return (value as? [AXUIElement]) ?? []
}

struct AXNodeInfo {
    let element: AXUIElement
    let role: String
    let title: String
    let desc: String
    let value: String
    let identifier: String

    var allLabels: [String] { [title, desc, value, identifier] }
}

func collectAXNodes(root: AXUIElement, maxNodes: Int = 140, maxDepth: Int = 6) -> [AXNodeInfo] {
    var result: [AXNodeInfo] = []
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var head = 0
    while head < queue.count && result.count < maxNodes {
        let (element, depth) = queue[head]
        head += 1
        let info = AXNodeInfo(element: element,
                              role: axStringValue(element, kAXRoleAttribute as String),
                              title: axStringValue(element, kAXTitleAttribute as String),
                              desc: axStringValue(element, kAXDescriptionAttribute as String),
                              value: axStringValue(element, kAXValueAttribute as String),
                              identifier: axStringValue(element, kAXIdentifierAttribute as String))
        result.append(info)
        if depth < maxDepth {
            for child in axChildren(element) {
                queue.append((child, depth + 1))
            }
        }
    }
    return result
}

@discardableResult
func axPress(_ element: AXUIElement) -> Bool {
    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
}

func labelMatches(_ label: String, keywords: [String]) -> Bool {
    let l = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !l.isEmpty else { return false }
    for keyword in keywords {
        let k = keyword.lowercased()
        if l == k || l.contains(k) { return true }
    }
    return false
}

// MARK: - 系统状态总监控（音频/隐私/专注/热点/录屏）

final class SystemStatusMonitor {
    var onAirPodsConnected: ((String) -> Void)?
    var onMicChange: ((Bool) -> Void)?
    var onCameraChange: ((Bool) -> Void)?
    var onFocusChange: ((FocusState) -> Void)?
    var onHotspotChange: ((String?) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private let systemObject = AudioObjectID(kAudioObjectSystemObject)
    private var timer: Timer?
    private var tickCount = 0
    private var started = false
    private var lastAirPodsName: String?
    private var didInitialAudioScan = false
    private(set) var micInUse = false
    private(set) var cameraInUse = false
    private(set) var callAudioActivity: [String: (input: Bool, output: Bool)] = [:]
    private var lastFocus = FocusState()
    private var lastHotspotName: String?
    private var lastRecording = false
    private var loggedFocusSample = false
    private var loggedFocusSample2 = false

    func start() {
        guard !started else { return }
        started = true
        pollAudio()
        pollCamera()
        pollFocus()
        pollRecording()
        pollHotspot()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = 0.22
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard started else { return }
        started = false
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        tickCount += 1
        pollAudio()
        if tickCount % 2 == 0 {
            pollCamera()
        }
        if tickCount % 6 == 0 {
            pollRecording()
            pollFocus()
            pollHotspot()
        }
    }

    // MARK: 音频设备（AirPods 与麦克风使用）

    private func readDeviceName(_ device: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &name)
        guard status == noErr else { return "" }
        return name as String
    }

    private func readTransport(_ device: AudioDeviceID) -> UInt32 {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private func hasInputStreams(_ device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioObjectPropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        let channels = list.reduce(0) { $0 + Int($1.mNumberChannels) }
        return channels > 0
    }

    private func isRunningSomewhere(_ device: AudioDeviceID) -> Bool {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    private func pollAudio() {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr, size > 0 else { return }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &devices) == noErr else { return }

        var airpods: String? = nil
        var micRunning = false
        for device in devices where device != kAudioObjectUnknown {
            let name = readDeviceName(device)
            let transport = readTransport(device)
            let lower = name.lowercased()
            if lower.contains("airpods") {
                airpods = name
            }
            if hasInputStreams(device) && isRunningSomewhere(device) {
                // 排除虚拟/聚合音频设备，避免被常驻虚拟声卡误判为麦克风占用
                if transport != kAudioDeviceTransportTypeVirtual && transport != kAudioDeviceTransportTypeAggregate {
                    micRunning = true
                }
            }
        }

        if airpods != lastAirPodsName {
            let previous = lastAirPodsName
            lastAirPodsName = airpods
            if didInitialAudioScan, let airpods {
                Log.write("音频设备: \(airpods) 已连接")
                onAirPodsConnected?(airpods)
            } else if let previous, airpods == nil {
                Log.write("音频设备: \(previous) 已断开")
            }
        }
        didInitialAudioScan = true

        if micRunning != micInUse {
            micInUse = micRunning
            Log.write("隐私指示: 麦克风\(micRunning ? "使用中" : "已释放")")
            onMicChange?(micRunning)
        }
    }

    private func isCallRelatedBundle(_ bundle: String) -> Bool {
        let l = bundle.lowercased()
        guard !l.isEmpty else { return false }
        let markers = ["wechat", "xinwechat", "flue", "dingtalk", "wecom", "facetime", "avconferenced", "tencent.meeting", "wemeet", "zoom.xos", "lark", "telegram", "teams", "discord", "skype"]
        return markers.contains(where: { l.contains($0) }) || l == "com.tencent.qq"
    }

    private func pollProcessAudio() {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr, size > 0 else {
            callAudioActivity = [:]
            return
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &objects) == noErr else {
            callAudioActivity = [:]
            return
        }
        var result: [String: (input: Bool, output: Bool)] = [:]
        for obj in objects {
            var baddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                    mScope: kAudioObjectPropertyScopeGlobal,
                                                    mElement: kAudioObjectPropertyElementMain)
            var bundle: CFString? = nil
            var bsize = UInt32(MemoryLayout<CFString?>.size)
            let bstatus = withUnsafeMutablePointer(to: &bundle) { ptr in
                AudioObjectGetPropertyData(obj, &baddr, 0, nil, &bsize, ptr)
            }
            guard bstatus == noErr, let bundleString = bundle as String?, isCallRelatedBundle(bundleString) else { continue }
            var running: UInt32 = 0
            var input: UInt32 = 0
            var output: UInt32 = 0
            var raddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunning, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var rsize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(obj, &raddr, 0, nil, &rsize, &running)
            var iaddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var isize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(obj, &iaddr, 0, nil, &isize, &input)
            var oaddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var osize = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioObjectGetPropertyData(obj, &oaddr, 0, nil, &osize, &output)
            if running != 0 || input != 0 || output != 0 {
                let prev = result[bundleString] ?? (false, false)
                result[bundleString] = (prev.input || input != 0, prev.output || output != 0)
            }
        }
        callAudioActivity = result
    }

    func callAudioActivity(for bundleID: String) -> (input: Bool, output: Bool) {
        let lower = bundleID.lowercased()
        var input = false
        var output = false
        for (bundle, activity) in callAudioActivity {
            let bl = bundle.lowercased()
            if bl == lower || bl.hasPrefix(lower) || lower.hasPrefix(bl) || bl.contains(lower) {
                input = input || activity.input
                output = output || activity.output
            }
        }
        return (input, output)
    }

    func audioDiagnosticSummary() -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr, size > 0 else { return "audio=none" }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &devices) == noErr else { return "audio=err" }
        var parts: [String] = []
        for device in devices where device != kAudioObjectUnknown {
            let name = readDeviceName(device)
            let input = hasInputStreams(device)
            let running = isRunningSomewhere(device)
            parts.append("\(name)(in=\(input ? 1 : 0),run=\(running ? 1 : 0))")
        }
        let procText = callAudioActivity.map { "\($0.key)(in=\($0.value.input ? 1 : 0),out=\($0.value.output ? 1 : 0))" }.joined(separator: ",")
        return "audio=[\(parts.joined(separator: ", "))] proc=[\(procText)] micInUse=\(micInUse) camInUse=\(cameraInUse)"
    }

    func logAudioDiagnostics() {
        Log.write("音频诊断: \(audioDiagnosticSummary())")
    }

    // MARK: 摄像头隐私指示

    private func pollCamera() {
        var addr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                             mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                             mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        var active = false
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        if CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 {
            let count = Int(size) / MemoryLayout<CMIOObjectID>.size
            var devices = [CMIOObjectID](repeating: 0, count: count)
            var used: UInt32 = 0
            if CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &devices) == noErr {
                for device in devices {
                    var running: UInt32 = 0
                    var runningSize = UInt32(MemoryLayout<UInt32>.size)
                    var paddr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                          mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                          mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
                    var runningUsed: UInt32 = 0
                    if CMIOObjectGetPropertyData(device, &paddr, 0, nil, runningSize, &runningUsed, &running) == noErr, running != 0 {
                        active = true
                        break
                    }
                }
            }
        }
        if active != cameraInUse {
            cameraInUse = active
            Log.write("隐私指示: 摄像头\(active ? "使用中" : "已释放")")
            onCameraChange?(active)
        }
    }

    // MARK: 专注模式

    private var assertionsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
    }

    private var modeConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB/ModeConfigurations.json")
    }

    private func pollFocus() {
        guard let data = try? Data(contentsOf: assertionsURL) else {
            if !loggedFocusSample {
                loggedFocusSample = true
                Log.write("专注模式: 无法读取 Assertions.json（可能需要完全磁盘访问权限）")
            }
            return
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) else { return }
        var identifiers: [String] = []
        func walk(_ any: Any) {
            if let dict = any as? [String: Any] {
                // macOS 15+ 结构：assertionDetails.assertionDetailsModeIdentifier（仅 storeAssertionRecords 中为活动断言）
                if let modeID = dict["assertionDetailsModeIdentifier"] as? String {
                    let lower = modeID.lowercased()
                    if lower.contains("donotdisturb") || lower.contains("focus") {
                        identifiers.append(modeID)
                    }
                }
                var ident = dict["assertionIdentifier"] as? String
                if ident == nil, let type = dict["assertionType"] as? String, type.lowercased().contains("disturb") || type.lowercased().contains("focus") {
                    ident = type
                }
                if let ident, ident.lowercased().contains("disturb") || ident.lowercased().contains("focus") {
                    let enabled = enabledValue(in: dict)
                    if enabled != false, !ident.contains("availability") {
                        identifiers.append(ident)
                    }
                }
                for (key, value) in dict {
                    if key.lowercased().contains("invalidation") { continue }
                    walk(value)
                }
            } else if let array = any as? [Any] {
                for value in array { walk(value) }
            }
        }
        walk(root)
        let isActive = !identifiers.isEmpty
        var state = FocusState()
        if isActive {
            state.active = true
            let fallbackName: String = {
                if identifiers.contains(where: { $0.lowercased().contains("mode.default") || $0.lowercased().contains("donotdisturb.mode.default") }) { return "勿扰模式" }
                return "专注模式"
            }()
            if identifiers.contains(where: { $0.lowercased().contains("mode.default") }) {
                state.name = "勿扰模式"
            } else if let resolved = resolveFocusName(identifiers: identifiers) {
                state.name = resolved == "Do Not Disturb" ? "勿扰模式" : resolved
            } else {
                state.name = fallbackName
            }
        }
        if state != lastFocus {
            lastFocus = state
            Log.write(state.active ? "专注模式: 已开启（\(state.name)）" : "专注模式: 已关闭")
            onFocusChange?(state)
        }
    }

    private func enabledValue(in dict: [String: Any]) -> Bool? {
        for key in ["enabled", "isEnabled", "active"] {
            if let number = dict[key] as? NSNumber { return number.intValue != 0 }
            if let bool = dict[key] as? Bool { return bool }
        }
        if let state = dict["state"] as? String {
            let s = state.lowercased()
            if s.contains("enable") || s.contains("active") || s.contains("on") { return true }
            if s.contains("disable") || s.contains("inactive") || s.contains("off") { return false }
        }
        return nil
    }

    private func resolveFocusName(identifiers: [String]) -> String? {
        guard let data = try? Data(contentsOf: modeConfigURL),
              let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var found: String? = nil
        func walk(_ any: Any) {
            if found != nil { return }
            if let dict = any as? [String: Any] {
                if let name = dict["name"] as? String, !name.isEmpty {
                    let idText = [dict["id"] as? String ?? "", dict["identifier"] as? String ?? "", dict["modeIdentifier"] as? String ?? ""].joined(separator: " ").lowercased()
                    if identifiers.contains(where: { id in
                        let lower = id.lowercased()
                        return !idText.isEmpty && (idText.contains(lower) || lower.contains(idText))
                    }) {
                        found = name
                        return
                    }
                    if found == nil && (dict["symbolImageName"] != nil || dict["symbolImage"] != nil || dict["modeIdentifier"] != nil) {
                        found = name
                    }
                }
                for (_, value) in dict { walk(value) }
            } else if let array = any as? [Any] {
                for value in array { walk(value) }
            }
        }
        walk(root)
        return found
    }

    // MARK: 个人热点

    private func pollHotspot() {
        let name = detectHotspot()
        if name != lastHotspotName {
            lastHotspotName = name
            Log.write(name.map { "个人热点: 已连接（\($0)）" } ?? "个人热点: 已断开")
            onHotspotChange?(name)
        }
    }

    private func detectHotspot() -> String? {
        let terms = ["iphone", "ipad", "personal hotspot", "hotspot", "热点", "android", "bnep", "tethering"]
        func matches(_ text: String) -> Bool {
            let lower = text.lowercased()
            return terms.contains(where: { lower.contains($0) })
        }
        if let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for iface in interfaces {
                let display = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?) ?? ""
                let bsd = (SCNetworkInterfaceGetBSDName(iface) as String?) ?? ""
                let type = (SCNetworkInterfaceGetInterfaceType(iface) as String?) ?? ""
                if matches(display) || matches(bsd) || matches(type) {
                    let config = SCNetworkInterfaceGetConfiguration(iface)
                    if config != nil {
                        return display.isEmpty ? "个人热点" : display
                    }
                }
            }
        }
        return nil
    }

    // MARK: 屏幕录制状态

    private let recorderBundleIDs: Set<String> = [
        "com.apple.QuickTimePlayerX",
        "com.obsproject.obs-studio",
        "com.telestream.screenflow9",
        "com.telestream.screenflow10",
        "com.loom.desktop",
        "com.techsmith.Camtasia2024",
        "com.techsmith.Camtasia2023"
    ]

    private struct RecordingProcess {
        let pid: pid_t
        let name: String
    }

    private enum RecordingController {
        case none
        case system([RecordingProcess])
        case app(pid: pid_t, bundleID: String)
    }

    private var recordingController: RecordingController = .none
    private var recordingPausedBySuspend = false
    private var recordingPaused = false
    private var recordingSuppressedUntil = Date.distantPast

    private func pollRecording() {
        if Date() < recordingSuppressedUntil { return }
        var active = false
        var controller: RecordingController = .none
        let entries = processEntries()
        let systemProcs = entries.filter { entry in
            let lower = entry.name.lowercased()
            return lower.contains("screencapture") || lower.contains("screenrecord")
        }
        if !systemProcs.isEmpty {
            active = true
            controller = .system(systemProcs)
        }
        if !active {
            for app in NSWorkspace.shared.runningApplications {
                guard let bundle = app.bundleIdentifier, recorderBundleIDs.contains(bundle) else { continue }
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                      let windows = value as? [AXUIElement] else { continue }
                for window in windows {
                    let title = axStringValue(window, kAXTitleAttribute as String).lowercased()
                    let nodes = collectAXNodes(root: window, maxNodes: 110, maxDepth: 5)
                    let labels = nodes.flatMap { $0.allLabels }.map { $0.lowercased() }
                    let hasStopRecording = labels.contains(where: { label in
                        label == "停止" || label == "stop" || label.contains("停止录制") || label.contains("结束录制") || label.contains("stop recording")
                    })
                    let mentionsRecording = title.contains("屏幕录制") || title.contains("正在录制") || title.contains("screen recording") || title.contains("recording") ||
                        labels.contains(where: { $0.contains("正在录制") || $0.contains("recording in progress") || $0.contains("屏幕录制中") })
                    if mentionsRecording && (hasStopRecording || labels.contains(where: { $0.contains("正在录制") || $0.contains("recording in progress") })) {
                        active = true
                        controller = .app(pid: app.processIdentifier, bundleID: bundle)
                        break
                    }
                }
                if active { break }
            }
        }
        if active != lastRecording {
            lastRecording = active
            if active {
                recordingController = controller
                recordingPaused = false
                recordingPausedBySuspend = false
                Log.write("屏幕录制: 检测到正在录制")
            } else {
                recordingController = .none
                recordingPaused = false
                recordingPausedBySuspend = false
                Log.write("屏幕录制: 已结束")
            }
            onRecordingChange?(active)
        } else if active {
            recordingController = controller
        }
    }

    func setRecordingPaused(_ shouldPause: Bool) -> Bool {
        guard lastRecording else {
            Log.write("录屏操作失败: 当前没有进行中的录制")
            return false
        }
        if shouldPause == recordingPaused { return true }
        if shouldPause {
            if pressRecordingControl(controller: recordingController,
                                     strict: ["暂停录制", "暂停屏幕录制", "暂停录屏", "pause recording"],
                                     relaxed: ["暂停", "pause"]) {
                recordingPaused = true
                Log.write("录屏操作: 已暂停")
                return true
            }
            if case .system(let procs) = recordingController, !procs.isEmpty {
                for proc in procs { _ = kill(proc.pid, SIGSTOP) }
                recordingPausedBySuspend = true
                recordingPaused = true
                Log.write("录屏操作: 已暂停（系统录制进程）")
                return true
            }
        } else {
            if pressRecordingControl(controller: recordingController,
                                     strict: ["继续录制", "恢复录制", "继续屏幕录制", "resume recording", "continue recording"],
                                     relaxed: ["继续", "恢复", "resume", "continue"]) {
                recordingPaused = false
                Log.write("录屏操作: 已继续录制")
                return true
            }
            if case .system(let procs) = recordingController, recordingPausedBySuspend, !procs.isEmpty {
                for proc in procs { _ = kill(proc.pid, SIGCONT) }
                recordingPausedBySuspend = false
                recordingPaused = false
                Log.write("录屏操作: 已继续录制（系统录制进程）")
                return true
            }
        }
        Log.write("录屏操作未生效: 未找到\(shouldPause ? "暂停" : "继续")控件")
        return false
    }

    @discardableResult
    func stopRecording() -> Bool {
        guard lastRecording else {
            Log.write("录屏操作失败: 当前没有进行中的录制")
            return false
        }
        var stopped = pressRecordingControl(controller: recordingController,
                                            strict: ["停止录制", "结束录制", "停止屏幕录制", "stop recording", "finish recording", "end recording"],
                                            relaxed: ["停止", "stop"])
        if !stopped, case .system(let procs) = recordingController, !procs.isEmpty {
            if recordingPausedBySuspend {
                for proc in procs { _ = kill(proc.pid, SIGCONT) }
            }
            var killedAny = false
            for proc in procs {
                let lower = proc.name.lowercased()
                let signal: Int32 = lower == "screencapture" ? SIGINT : SIGTERM
                if kill(proc.pid, signal) == 0 {
                    killedAny = true
                } else if kill(proc.pid, SIGTERM) == 0 {
                    killedAny = true
                }
            }
            stopped = killedAny
        }
        guard stopped else {
            Log.write("录屏操作未生效: 未找到停止录制控件")
            return false
        }
        recordingPaused = false
        recordingPausedBySuspend = false
        recordingController = .none
        lastRecording = false
        recordingSuppressedUntil = Date().addingTimeInterval(3.0)
        Log.write("录屏操作: 已停止录制")
        onRecordingChange?(false)
        return true
    }

    private func pressRecordingControl(controller: RecordingController, strict: [String], relaxed: [String]) -> Bool {
        var targets: [(pid: pid_t, allowRelaxed: Bool)] = []
        switch controller {
        case .none:
            return false
        case .app(let pid, _):
            targets = [(pid, true)]
        case .system:
            let bundles: Set<String> = ["com.apple.controlcenter", "com.apple.SystemUIServer", "com.apple.screencaptureui", "com.apple.Screenshot", "com.apple.screenrecording"]
            for app in NSWorkspace.shared.runningApplications {
                let bid = app.bundleIdentifier ?? ""
                let name = (app.localizedName ?? "").lowercased()
                let isHelper = name.contains("screenshot") || name.contains("screencapture") || name.contains("截屏") || name.contains("屏幕录制")
                guard bundles.contains(bid) || isHelper else { continue }
                let allowRelaxed = !(bid == "com.apple.controlcenter" || bid == "com.apple.SystemUIServer")
                targets.append((app.processIdentifier, allowRelaxed))
            }
        }
        var seen = Set<pid_t>()
        let myPID = getpid()
        let uniqueTargets = targets.filter { $0.pid != myPID && seen.insert($0.pid).inserted }
        for keywordSet in [strict, relaxed] {
            for target in uniqueTargets {
                if keywordSet == relaxed && !target.allowRelaxed { continue }
                let axApp = AXUIElementCreateApplication(target.pid)
                var roots: [AXUIElement] = []
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                   let windows = value as? [AXUIElement] {
                    roots.append(contentsOf: windows)
                }
                for attr in [kAXMenuBarAttribute as String, "AXExtrasMenuBar"] {
                    var barValue: CFTypeRef?
                    if AXUIElementCopyAttributeValue(axApp, attr as CFString, &barValue) == .success,
                       let bar = barValue {
                        roots.append(bar as! AXUIElement)
                    }
                }
                for root in roots {
                    let nodes = collectAXNodes(root: root, maxNodes: 240, maxDepth: 6)
                    for node in nodes {
                        let role = node.role
                        guard role == (kAXButtonRole as String) || role == (kAXMenuItemRole as String) || role == (kAXMenuBarItemRole as String) || role == "AXLink" else { continue }
                        if node.allLabels.contains(where: { labelMatches($0, keywords: keywordSet) }) {
                            if axPress(node.element) { return true }
                        }
                    }
                }
            }
        }
        return false
    }

    private func processEntries() -> [RecordingProcess] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: size_t = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let actual = min(count, size / MemoryLayout<kinfo_proc>.stride)
        var result: [RecordingProcess] = []
        result.reserveCapacity(actual)
        for index in 0..<actual {
            let pid = procs[index].kp_proc.p_pid
            let name = withUnsafePointer(to: procs[index].kp_proc.p_comm) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { cString in
                    String(cString: cString)
                }
            }
            result.append(RecordingProcess(pid: pid, name: name))
        }
        return result
    }
}

// MARK: - 通话监控（FaceTime / 微信 / 钉钉 / 企业微信 / QQ 等）

final class CallMonitor {
    var onChange: ((CallState?) -> Void)?
    var micInUseProvider: (() -> Bool)?
    var cameraInUseProvider: (() -> Bool)?
    var audioActivityProvider: ((String) -> (input: Bool, output: Bool))?
    var diagnosticProvider: (() -> String)?
    private var lastDiagKey = ""
    private var lastDiagAt = Date.distantPast

    private var timer: Timer?
    private var started = false
    private var current: CallState?
    private var lastNotificationAt = Date.distantPast
    private var missedPolls = 0
    private var pollCounter = 0

    private let callBundleIDs: Set<String> = [
        "com.apple.FaceTime",
        "com.tencent.xinWeChat",
        "com.tencent.flue.WeChatAppEx",
        "com.alibaba.DingTalkMac",
        "com.tencent.WeWorkMac",
        "com.tencent.qq",
        "com.tencent.meeting",
        "us.zoom.xos",
        "com.electron.lark",
        "com.bytedance.lark",
        "com.tencent.wechat"
    ]

    private let appNames: [String: String] = [
        "com.apple.FaceTime": "FaceTime 通话",
        "com.tencent.xinWeChat": "微信",
        "com.tencent.flue.WeChatAppEx": "微信",
        "com.alibaba.DingTalkMac": "钉钉",
        "com.tencent.WeWorkMac": "企业微信",
        "com.tencent.qq": "QQ",
        "com.tencent.meeting": "腾讯会议",
        "us.zoom.xos": "Zoom",
        "com.electron.lark": "飞书",
        "com.bytedance.lark": "飞书",
        "com.tencent.wechat": "微信"
    ]

    private let callKeywords = ["语音通话", "视频通话", "通话中", "正在通话", "语音聊天", "视频聊天", "正在呼叫", "呼叫中", "邀请你进行", "facetime 通话", "facetime 视频", "facetime 音频", "incoming call", "voice call", "video call", "on call"]
    private let incomingKeywords = ["接听", "接受", "answer", "accept", "接听来电", "同意接听"]
    private let hangupKeywords = ["挂断", "结束通话", "结束呼叫", "hang up", "hangup", "end call", "挂断电话"]
    private let rejectKeywords = ["拒绝", "忽略", "拒绝来电", "decline"]
    private let muteKeywords = ["静音", "取消静音", "mute", "unmute"]
    private let speakerKeywords = ["扬声器", "免提", "音频路由", "扬声器模式", "speaker", "audio route"]

    func start() {
        guard !started else { return }
        started = true
        let t = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
            self?.poll()
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard started else { return }
        started = false
        timer?.invalidate()
        timer = nil
    }

    /// 识别来电通知，返回 true 表示已作为通话事件处理（不再作为普通通知弹出）
    func handleNotification(_ item: NotificationItem) -> Bool {
        guard let parsed = parseCallNotification(item) else { return false }
        lastNotificationAt = Date()
        let appName = appNames[item.bundleIdentifier] ?? (item.appName.isEmpty ? "语音通话" : item.appName)
        // 已有同一应用进行中的通话时不重置
        if let existing = current, existing.appName == appName || existing.bundleID == item.bundleIdentifier {
            if existing.phase == .active { return true }
            if existing.caller == parsed.caller {
                return true
            }
        }
        let runningPID = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == item.bundleIdentifier })?.processIdentifier ?? 0
        let state = CallState(appName: appName,
                              bundleID: item.bundleIdentifier,
                              caller: parsed.caller,
                              callType: parsed.callType,
                              phase: .incoming,
                              startedAt: nil,
                              isMuted: false,
                              speakerOn: false,
                              isVideo: parsed.isVideo,
                              pid: runningPID)
        Log.write("通话来电: [\(appName)] \(parsed.caller)（\(parsed.callType)）")
        update(state)
        return true
    }

    private func parseCallNotification(_ item: NotificationItem) -> (caller: String, callType: String, isVideo: Bool)? {
        let bundle = item.bundleIdentifier
        let appText = (item.appName + " " + bundle).lowercased()
        let isCallApp = callBundleIDs.contains(bundle) || appText.contains("wechat") || appText.contains("weixin") || appText.contains("dingtalk") || appText.contains("facetime") || appText.contains("钉钉") || appText.contains("微信") || appText.contains("企业微信") || appText.contains("qq") || appText.contains("feishu") || appText.contains("lark") || appText.contains("飞书") || appText.contains("zoom") || appText.contains("腾讯会议")
        guard isCallApp else { return nil }
        let combined = [item.title, item.subtitle, item.body].joined(separator: " ")
        let lower = combined.lowercased()
        if lower.contains("未接") || lower.contains("missed") || lower.contains("已取消") || lower.contains("已结束") || lower.contains("通话时长") || lower.contains("已拒绝") {
            return nil
        }
        let inviteKeywords = ["邀请你进行语音通话", "邀请你进行视频通话", "邀请你语音通话", "邀请你视频通话", "邀请你加入语音通话", "邀请你加入视频通话", "邀请你加入群聊语音通话", "语音通话来电", "视频通话来电", "来电", "incoming call", "voice call", "video call", "facetime 通话", "facetime 视频", "facetime 音频", "call from"]
        // 微信 4.x 来电通知常见格式：标题为联系人，正文为 "[视频通话]" / "[语音通话]"
        let tagCharacters = CharacterSet(charactersIn: "[]【】()（） ")
        let bodyTrim = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyTag = bodyTrim.trimmingCharacters(in: tagCharacters)
        let titleTag = item.title.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: tagCharacters)
        let callTags: Set<String> = ["视频通话", "语音通话", "语音聊天", "视频聊天", "通话中", "正在通话", "视频聊天中", "语音聊天中"]
        let tagMatched = callTags.contains(bodyTag) || callTags.contains(titleTag)
        let matchedInvite = tagMatched || inviteKeywords.contains(where: { lower.contains($0) }) || callKeywords.contains(where: { lower.contains($0) })
        guard matchedInvite else { return nil }
        // 普通聊天消息里提到“语音通话”字样时不误判：要求带通话标记、邀请/来电/正在呼叫类措辞
        let strongKeywords = ["邀请你", "来电", "incoming call", "正在呼叫", "呼叫中", "facetime 通话", "voice call", "video call", "call from"]
        guard tagMatched || strongKeywords.contains(where: { lower.contains($0) }) else { return nil }
        let isVideo = lower.contains("视频")
        let callType = isVideo ? "视频通话" : "语音通话"
        var caller = ""
        let generic = ["微信", "wechat", "钉钉", "dingtalk", "企业微信", "facetime", "facetime 通话", "qq", "飞书", "通知", "来电", "语音通话", "视频通话"]
        for raw in [item.title, item.subtitle, item.body] {
            var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let cleaned = text
                .replacingOccurrences(of: "邀请你进行视频通话", with: "")
                .replacingOccurrences(of: "邀请你进行语音通话", with: "")
                .replacingOccurrences(of: "邀请你视频通话", with: "")
                .replacingOccurrences(of: "邀请你语音通话", with: "")
                .replacingOccurrences(of: "邀请你加入视频通话", with: "")
                .replacingOccurrences(of: "邀请你加入语音通话", with: "")
                .replacingOccurrences(of: "邀请你加入群聊语音通话", with: "")
                .replacingOccurrences(of: "发起了语音通话", with: "")
                .replacingOccurrences(of: "发起了视频通话", with: "")
                .replacingOccurrences(of: "邀请你", with: "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。.!！-—【】[]()（）")))
            let lowerClean = cleaned.lowercased()
            if cleaned.count >= 1 && cleaned.count <= 24 && !generic.contains(where: { lowerClean == $0 || lowerClean.hasPrefix($0 + " ") }) && !cleaned.contains("通话") && !cleaned.contains("邀请") {
                caller = cleaned
                break
            }
        }
        if caller.isEmpty { caller = "未知来电" }
        return (caller, callType, isVideo)
    }

    private func isCallBundle(_ bundle: String) -> Bool {
        return callBundleIDs.contains(bundle)
    }

    private func displayName(for app: NSRunningApplication) -> String {
        let bundle = app.bundleIdentifier ?? ""
        if let named = appNames[bundle] { return named }
        let lower = bundle.lowercased()
        if lower.contains("flue") || lower.contains("xinwechat") || lower.contains("wechat") || (app.localizedName?.contains("微信") == true) { return "微信" }
        return app.localizedName ?? "通话"
    }

    private func isGenericCallWindowTitle(_ lower: String, genericTitles: Set<String>) -> Bool {
        if genericTitles.contains(lower) { return true }
        let prefixes = ["微信", "wechat", "钉钉", "dingtalk", "企业微信", "wecom", "qq", "飞书", "lark", "zoom", "腾讯会议", "facetime", "window"]
        if prefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        return false
    }

    private func poll() {
        let now = Date()
        let deviceMicActive = micInUseProvider?() ?? false
        let cameraActive = cameraInUseProvider?() ?? false
        pollCounter += 1
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostBundle = frontmostApp?.bundleIdentifier
        let runningApps = NSWorkspace.shared.runningApplications.filter { app in
            guard let bundle = app.bundleIdentifier else { return false }
            return isCallBundle(bundle)
        }
        // 通过 CoreAudio 进程对象判断通话应用自身是否正在使用音频输入/输出，
        // 比只看设备占用更准确，也能在麦克风设备状态未及时更新时兜底。
        let frontProcessAudio: (input: Bool, output: Bool) = frontmostBundle.map { audioActivityProvider?($0) ?? (input: false, output: false) } ?? (input: false, output: false)
        let processInputActive = frontProcessAudio.input || runningApps.contains { app in
            guard let bundle = app.bundleIdentifier else { return false }
            let a: (input: Bool, output: Bool) = audioActivityProvider?(bundle) ?? (input: false, output: false)
            return a.input
        }
        let callProcessOutputActive = frontProcessAudio.output || runningApps.contains { app in
            guard let bundle = app.bundleIdentifier else { return false }
            let a: (input: Bool, output: Bool) = audioActivityProvider?(bundle) ?? (input: false, output: false)
            return a.output
        }
        let globalBidirectionalCall = processInputActive && callProcessOutputActive
        let micActive = deviceMicActive || processInputActive
        let outputActive = callProcessOutputActive
        // 空闲时降低查询频率，避免持续扫描微信/钉钉窗口；通话应用在前台时也做窗口探测
        let scanningCall = micActive || cameraActive || current != nil
        let frontCallApp = runningApps.first(where: { $0.bundleIdentifier == frontmostBundle })
        let canProbe = scanningCall || frontCallApp != nil || pollCounter % 8 == 0
        if !canProbe && current == nil { return }

        var detected: CallState? = nil
        var fallbackCandidate: CallState? = nil
        let genericTitles: Set<String> = ["微信", "wechat", "钉钉", "dingtalk", "企业微信", "wecom", "qq", "飞书", "lark", "zoom", "腾讯会议", "facetime", "facetime 通话", ""]
        var diagSummaries: [String] = []
        var diagDetail = ""
        if canProbe {
        for app in runningApps {
            let bundle = app.bundleIdentifier ?? ""
            let appName = displayName(for: app)
            let appIsFrontmost = bundle == frontmostBundle
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { continue }
            let titles = windows.map { axStringValue($0, kAXTitleAttribute as String) }
            diagSummaries.append("\(appName)[\(windows.count)]:\(titles.prefix(6).joined(separator: "|"))")
            for (windowIndex, window) in windows.enumerated() {
                let title = windowIndex < titles.count ? titles[windowIndex] : axStringValue(window, kAXTitleAttribute as String)
                let lowerTitle = title.lowercased()
                let titleIsCall = callKeywords.contains(where: { lowerTitle.contains($0) })
                // 仅对可能是通话窗口的窗口做深度遍历，避免每秒扫描微信/钉钉主窗口导致高 CPU：
                // 1) 标题包含通话关键词；2) FaceTime 窗口；3) 麦克风/摄像头正在占用或已有通话状态；4) 通话应用在前台且存在非主窗口
                let isFaceTimeApp = bundle == "com.apple.FaceTime"
                let isGenericWindow = isGenericCallWindowTitle(lowerTitle, genericTitles: genericTitles)
                if appIsFrontmost && !scanningCall && !titleIsCall && !isFaceTimeApp && isGenericWindow {
                    continue
                }
                guard scanningCall || titleIsCall || isFaceTimeApp || appIsFrontmost else { continue }
                let nodes = collectAXNodes(root: window, maxNodes: 90, maxDepth: 5)
                if !isGenericWindow && diagDetail.isEmpty {
                    let sample = nodes.flatMap { $0.allLabels }.filter { !$0.isEmpty }.prefix(16).joined(separator: ",")
                    diagDetail = "detail=[\(appName)/\(title)] labels=[\(sample)]"
                }
                let allLabels = nodes.flatMap { $0.allLabels }
                let callTitle = titleIsCall
                let hasHangup = allLabels.contains(where: { labelMatches($0, keywords: hangupKeywords) })
                let hasIncoming = allLabels.contains(where: { labelMatches($0, keywords: incomingKeywords) })
                let hasReject = allLabels.contains(where: { labelMatches($0, keywords: rejectKeywords) })
                let hasMute = allLabels.contains(where: { labelMatches($0, keywords: muteKeywords) })
                let hasSpeaker = allLabels.contains(where: { labelMatches($0, keywords: speakerKeywords) })
                let combinedLower = (title + " " + allLabels.joined(separator: " ")).lowercased()
                let hasCallText = callKeywords.contains(where: { combinedLower.contains($0) }) || combinedLower.contains("邀请你") || combinedLower.contains("incoming call")
                let isFaceTime = bundle == "com.apple.FaceTime"
                let windowLooksLikeCall = hasHangup || callTitle || (hasIncoming && (hasReject || hasMute || hasSpeaker || hasCallText || isFaceTime))
                guard windowLooksLikeCall else {
                    // 兜底：微信/钉钉等客户端通话窗口可能使用自绘界面，辅助功能树没有挂断/静音按钮文字。
                    // 此时若通话应用在前台、麦克风或摄像头正在占用，并且存在独立窗口（非聊天主窗口），按通话中处理。
                    let appAudio: (input: Bool, output: Bool) = bundle == frontmostBundle ? frontProcessAudio : (audioActivityProvider?(bundle) ?? (input: false, output: false))
                    let frontWindowSignal = appIsFrontmost && windows.count >= 2
                    let bidirectionalCall = globalBidirectionalCall || (appAudio.input && appAudio.output)
                    let mediaSignal = micActive || cameraActive || appAudio.input || bidirectionalCall
                    let ringSignal = appIsFrontmost && windows.count >= 2 && (appAudio.output || outputActive)
                    let windowEligible = bundle == frontmostBundle || micActive || cameraActive || appAudio.input
                    // 微信/钉钉主窗口标题也可能是通用标题（如“微信 (窗口)”），但双向音频占用或响铃 + 多窗口仍可信为通话
                    let genericTitleButCall = isGenericWindow && appIsFrontmost && (bidirectionalCall || (windows.count >= 2 && (appAudio.output || outputActive)))
                    if (mediaSignal || frontWindowSignal || ringSignal), windowEligible, (!isGenericWindow || genericTitleButCall), fallbackCandidate == nil {
                        var caller = isGenericWindow ? "正在通话" : extractCaller(title: title, nodes: nodes, appName: appName)
                        if caller.isEmpty || caller == "未知来电" { caller = "通话中" }
                        var fb = CallState(appName: appName,
                                           bundleID: bundle,
                                           caller: caller,
                                           callType: (cameraActive || combinedLower.contains("视频") || combinedLower.contains("video")) ? "视频通话" : "语音通话",
                                           phase: .active,
                                           startedAt: now,
                                           isMuted: false,
                                           speakerOn: false,
                                           isVideo: cameraActive || combinedLower.contains("视频") || combinedLower.contains("video"),
                                           pid: app.processIdentifier)
                        if let existing = current, existing.bundleID == bundle || existing.appName == appName {
                            fb.startedAt = existing.startedAt ?? now
                            fb.isMuted = existing.isMuted
                            fb.speakerOn = existing.speakerOn
                            if !existing.caller.isEmpty && existing.caller != "未知来电" { fb.caller = existing.caller }
                        }
                        if fallbackCandidate == nil {
                            Log.write("通话兜底检测: [\(appName)] \(fb.caller)（\(fb.callType)，麦克风=\(micActive) 摄像头=\(cameraActive)）")
                        }
                        fallbackCandidate = fb
                    }
                    continue
                }
                let isIncoming = hasIncoming || (!hasMute && !hasSpeaker && (hasReject || lowerTitle.contains("来电") || combinedLower.contains("邀请你") || combinedLower.contains("incoming call")))
                // 排除仅是聊天窗口提到“语音通话”而没有挂断/接听/通话控制按钮的窗口
                if !hasHangup && !hasIncoming && !hasReject && !hasMute && !hasSpeaker && !isFaceTime && !callTitle { continue }
                let phase: CallState.Phase = isIncoming ? .incoming : .active
                let caller = extractCaller(title: title, nodes: nodes, appName: appName)
                var state = CallState(appName: appName,
                                      bundleID: bundle,
                                      caller: caller,
                                      callType: "语音通话",
                                      phase: phase,
                                      startedAt: phase == .active ? now : nil,
                                      isMuted: false,
                                      speakerOn: false,
                                      isVideo: combinedLower.contains("视频") || combinedLower.contains("video"),
                                      pid: app.processIdentifier)
                if state.caller.isEmpty { state.caller = phase == .incoming ? "未知来电" : "\(appName) 通话" }
                if let existing = current, (existing.bundleID == bundle || existing.appName == appName) {
                    if !existing.caller.isEmpty && existing.caller != "未知来电" && existing.caller != "\(appName) 通话" && (caller.isEmpty || caller == appName) {
                        state.caller = existing.caller
                    }
                    if state.phase == .active {
                        if existing.startedAt != nil && existing.phase == .active {
                            state.startedAt = existing.startedAt
                        }
                        state.isMuted = existing.isMuted
                        state.speakerOn = existing.speakerOn
                    }
                }
                if detected == nil || state.phase == .incoming {
                    detected = state
                }
                if state.phase == .incoming { break }
            }
        }
        }

        let diagKey = "\(frontmostBundle ?? "")|\(micActive)|\(cameraActive)|\(current?.phase == .incoming ? "in" : (current != nil ? "act" : "nil"))|\(diagSummaries.joined(separator: ";"))"
        if canProbe && (micActive || cameraActive || current != nil || (frontCallApp != nil && diagKey != lastDiagKey)) {
            if diagKey != lastDiagKey || now.timeIntervalSince(lastDiagAt) > 3.0 {
                lastDiagKey = diagKey
                lastDiagAt = now
                Log.write("通话诊断: front=\(frontmostBundle ?? "-") mic=\(micActive) cam=\(cameraActive) \(diagDetail) \(diagnosticProvider?() ?? "")")
            }
        }
        if detected == nil { detected = fallbackCandidate }

        // 已有通话状态但辅助功能没有读到通话窗口时的兜底保持/接通判断
        if let existing = current {
            let appRunning = runningApps.contains(where: { $0.bundleIdentifier == existing.bundleID || $0.processIdentifier == existing.pid })
            if detected == nil {
                if existing.phase == .incoming, appRunning, (micActive || cameraActive) {
                    var state = existing
                    state.phase = .active
                    state.startedAt = now
                    Log.write("通话接通: [\(state.appName)] \(state.caller)（麦克风/摄像头已占用）")
                    detected = state
                } else if existing.phase == .active, appRunning, (micActive || cameraActive) {
                    // 通话仍在进行（麦克风/摄像头仍被占用），保持当前通话状态与计时
                    return
                }
            }
        }

        if let detected {
            missedPolls = 0
            var state = detected
            if let existing = current {
                let sameCall = existing.bundleID == state.bundleID || existing.appName == state.appName
                if sameCall {
                    if state.caller.isEmpty || state.caller == "未知来电" || state.caller == "\(state.appName) 通话" {
                        if !existing.caller.isEmpty { state.caller = existing.caller }
                    }
                    if existing.phase == .incoming && state.phase == .active {
                        state.startedAt = state.startedAt ?? now
                        state.isMuted = existing.isMuted
                        state.speakerOn = existing.speakerOn
                        Log.write("通话接通: [\(state.appName)] \(state.caller)")
                    } else if existing.phase == .active && state.phase == .active {
                        state.startedAt = existing.startedAt ?? state.startedAt ?? now
                        state.isMuted = existing.isMuted
                        state.speakerOn = existing.speakerOn
                    } else if existing.phase == .incoming && state.phase == .incoming {
                        // 保留通知中解析出的来电方
                        if existing.caller != "未知来电" && (state.caller.isEmpty || state.caller == "未知来电" || state.caller == "\(state.appName) 通话") {
                            state.caller = existing.caller
                        }
                    }
                }
            }
            if state.phase == .active && state.startedAt == nil { state.startedAt = now }
            update(state)
            return
        }

        // 通知已识别但应用窗口尚未出现（例如全屏来电界面或自定义渲染）：保留来电状态一段时间
        if let existing = current {
            if existing.phase == .incoming {
                if now.timeIntervalSince(lastNotificationAt) < 30 {
                    return
                }
            } else {
                missedPolls += 1
                if missedPolls <= 2 { return }
            }
        }
        update(nil)
    }

    private func extractCaller(title: String, nodes: [AXNodeInfo], appName: String) -> String {
        var candidates: [String] = [title]
        for node in nodes {
            if node.role == (kAXStaticTextRole as String) || node.role == (kAXTextFieldRole as String) {
                if !node.value.isEmpty { candidates.append(node.value) }
                if !node.title.isEmpty { candidates.append(node.title) }
            }
        }
        let generic = callKeywords + ["微信", "钉钉", "企业微信", "facetime", "qq", "飞书", "来电", "接听", "拒绝", "挂断", "静音", "扬声器", "取消", "wechat", "dingtalk", "facetime 通话"]
        for raw in candidates {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 1, text.count <= 24 else { continue }
            let lower = text.lowercased()
            if text.range(of: #"^\d{1,2}:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil { continue }
            if lower.contains(appName.lowercased()) { continue }
            if generic.contains(where: { lower == $0 || lower.contains($0) }) { continue }
            if text.contains("通话") || text.contains("邀请") || text.contains("正在") { continue }
            if text == "FaceTime" { continue }
            return text
        }
        return ""
    }

    private func update(_ newValue: CallState?) {
        let previous = current
        if previous == newValue { return }
        current = newValue
        if let newValue, previous == nil {
            if newValue.phase == .incoming {
                Log.write("通话来电显示: [\(newValue.appName)] \(newValue.caller)")
            } else if newValue.caller != "未知来电" && newValue.caller != "\(newValue.appName) 通话" {
                Log.write("通话进行中: [\(newValue.appName)] \(newValue.caller)")
            }
        } else if let newValue, let previous, (previous.phase != newValue.phase || previous.caller != newValue.caller || previous.isMuted != newValue.isMuted || previous.speakerOn != newValue.speakerOn) {
            if previous.phase == .incoming && newValue.phase == .active {
                Log.write("通话接通显示: [\(newValue.appName)] \(newValue.caller)")
            }
        } else if newValue == nil, let previous, previous.phase == .active {
            Log.write("通话结束: [\(previous.appName)] \(previous.caller)")
        }
        onChange?(newValue)
    }

    func logDiagnostics() {
        let mic = micInUseProvider?() ?? false
        let cam = cameraInUseProvider?() ?? false
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        var lines: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let bundle = app.bundleIdentifier, isCallBundle(bundle) else { continue }
            let appName = displayName(for: app)
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else {
                lines.append("\(appName)[no-windows]")
                continue
            }
            var winTexts: [String] = []
            for (idx, window) in windows.enumerated() {
                let title = axStringValue(window, kAXTitleAttribute as String)
                let nodes = collectAXNodes(root: window, maxNodes: 80, maxDepth: 5)
                let labels = nodes.flatMap { $0.allLabels }.filter { !$0.isEmpty }.prefix(20).joined(separator: ",")
                winTexts.append("#\(idx) title=[\(title)] labels=[\(labels)]")
            }
            lines.append("\(appName)\(bundle)[\(windows.count)]{\(winTexts.joined(separator: " || "))}")
        }
        Log.write("通话诊断快照: front=\(front) mic=\(mic) cam=\(cam) current=\(current?.appName ?? "-")/\(current?.phase == .incoming ? "incoming" : (current != nil ? "active" : "-")) \(diagnosticProvider?() ?? "")")
        Log.write("通话窗口快照: \(lines.joined(separator: " ; "))")
    }

    func perform(_ action: CallAction) {
        guard var state = current else {
            Log.write("通话操作失败: 当前没有进行中的通话")
            return
        }
        let keywords: [String]
        switch action {
        case .accept:
            keywords = incomingKeywords
        case .hangup:
            keywords = state.phase == .incoming ? (rejectKeywords + hangupKeywords) : hangupKeywords
        case .mute:
            keywords = muteKeywords
        case .speaker:
            keywords = speakerKeywords
        }
        var pressed = pressMatchingElement(in: state, keywords: keywords)
        if !pressed {
            pressed = pressMenuItem(bundleID: state.bundleID, pid: state.pid, keywords: keywords)
        }
        let actionName: String
        switch action {
        case .accept: actionName = "接听"
        case .hangup: actionName = "挂断"
        case .mute: actionName = state.isMuted ? "取消静音" : "静音"
        case .speaker: actionName = state.speakerOn ? "关闭扬声器" : "切换扬声器"
        }
        guard pressed else {
            Log.write("通话操作未生效: 未找到\(actionName)控件（[\(state.appName)] \(state.caller)）")
            return
        }
        switch action {
        case .accept:
            state.phase = .active
            state.startedAt = Date()
            current = state
            Log.write("通话操作: 已接听 [\(state.appName)] \(state.caller)")
            onChange?(state)
        case .hangup:
            Log.write("通话操作: 已挂断 [\(state.appName)] \(state.caller)")
            update(nil)
        case .mute:
            state.isMuted.toggle()
            current = state
            Log.write("通话操作: \(state.isMuted ? "已静音" : "取消静音")")
            onChange?(state)
        case .speaker:
            state.speakerOn.toggle()
            current = state
            Log.write("通话操作: 扬声器\(state.speakerOn ? "已开启" : "已关闭")")
            onChange?(state)
        }
    }

    private func pressMatchingElement(in state: CallState, keywords: [String]) -> Bool {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier == state.pid || $0.bundleIdentifier == state.bundleID
        }
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                  let windows = value as? [AXUIElement] else { continue }
            for window in windows {
                let title = axStringValue(window, kAXTitleAttribute as String).lowercased()
                let nodes = collectAXNodes(root: window, maxNodes: 180, maxDepth: 7)
                let labels = nodes.flatMap { $0.allLabels }
                let looksCall = callKeywords.contains(where: { title.contains($0) }) || labels.contains(where: { labelMatches($0, keywords: hangupKeywords + incomingKeywords + muteKeywords + speakerKeywords) })
                guard looksCall else { continue }
                for node in nodes {
                    if node.role == (kAXButtonRole as String) || node.role == (kAXMenuItemRole as String) || node.role == "AXLink" {
                        if node.allLabels.contains(where: { labelMatches($0, keywords: keywords) }) {
                            if axPress(node.element) { return true }
                        }
                    }
                }
            }
        }
        return false
    }

    private func pressMenuItem(bundleID: String, pid: pid_t, keywords: [String]) -> Bool {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier == pid || $0.bundleIdentifier == bundleID
        }
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &value) == .success,
                  let menuBar = value else { continue }
            let element = menuBar as! AXUIElement
            let nodes = collectAXNodes(root: element, maxNodes: 260, maxDepth: 8)
            for node in nodes where node.role == (kAXMenuItemRole as String) {
                if node.allLabels.contains(where: { labelMatches($0, keywords: keywords) }) {
                    if axPress(node.element) { return true }
                }
            }
        }
        return false
    }
}
