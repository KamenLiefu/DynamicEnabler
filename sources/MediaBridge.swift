import AppKit
import Foundation

/// 通过 /usr/bin/perl（Apple 签名进程）桥接 MediaRemote。
/// 在 SIP 完全开启时也能读取系统“正在播放”并发送播放/暂停/上一首/下一首/进度命令。
final class MediaController {
    private weak var model: IslandModel?
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var pollTimer: Timer?
    private var restartWorkItem: DispatchWorkItem?
    private var stopping = false
    private var bridgeRunning = false
    private var lastArtworkID = ""
    private var cachedArtwork: NSImage?
    private var missingPollCount = 0

    init(model: IslandModel) {
        self.model = model
    }

    func start() {
        guard let model else { return }
        model.mediaToggleHandler = { [weak self] in self?.send("cmd 2") }
        model.mediaNextHandler = { [weak self] in self?.send("cmd 4") }
        model.mediaPreviousHandler = { [weak self] in self?.send("cmd 5") }
        model.mediaSeekHandler = { [weak self] seconds in
            self?.send(String(format: "seek %.3f", seconds))
        }
        launchBridge()
        let timer = Timer(timeInterval: 0.40, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        stopping = true
        pollTimer?.invalidate()
        pollTimer = nil
        restartWorkItem?.cancel()
        restartWorkItem = nil
        send("quit")
        stdinHandle?.closeFile()
        stdinHandle = nil
        if let process, process.isRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if process.isRunning { process.terminate() }
            }
        }
    }

    private var bridgeResources: (script: URL, dylib: URL)? {
        let dir = Bundle.main.resourceURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
        let script = dir.appendingPathComponent("mrbridge.pl")
        let dylib = dir.appendingPathComponent("libDynamicIslandBridge.dylib")
        guard FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: dylib.path) else { return nil }
        return (script, dylib)
    }

    private func launchBridge() {
        guard !stopping, !bridgeRunning else { return }
        guard let resources = bridgeResources else {
            Log.write("MediaRemote 桥接资源缺失，媒体功能停用")
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [resources.script.path, resources.dylib.path]
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self else { return }
                self.bridgeRunning = false
                self.stdinHandle = nil
                self.buffer.removeAll()
                self.lastArtworkID = ""
                self.cachedArtwork = nil
                if !self.stopping {
                    Log.write("MediaRemote 桥接已退出（status=\(finished.terminationStatus)），2 秒后重启")
                    self.model?.applyMedia(MediaState())
                    self.scheduleRestart()
                }
            }
        }
        do {
            try proc.run()
            process = proc
            stdinHandle = inPipe.fileHandleForWriting
            bridgeRunning = true
            Log.write("MediaRemote 桥接已启动（Apple 签名 perl 进程）")
        } catch {
            Log.write("MediaRemote 桥接启动失败: \(error.localizedDescription)")
            scheduleRestart()
        }
    }

    private func scheduleRestart() {
        restartWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.launchBridge()
        }
        restartWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func poll() {
        guard !stopping else { return }
        if bridgeRunning {
            send("get")
        }
    }

    private func send(_ line: String) {
        guard let handle = stdinHandle else { return }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            Log.write("向 MediaRemote 桥接发送命令失败: \(error.localizedDescription)")
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        let newline = Data([0x0A])
        while let range = buffer.range(of: newline) {
            let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                handle(line: line)
            }
        }
        if buffer.count > 8_000_000 {
            buffer.removeAll()
        }
    }

    private static func number(_ value: Any?) -> Double {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) ?? 0 }
        return 0
    }

    private func handle(line: String) {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        let hasInfo = (object["hasInfo"] as? Bool) ?? false
        if !hasInfo {
            missingPollCount += 1
            // MediaRemote 在调节音量/亮度时可能短暂返回无媒体信息；连续约 1 秒为空才真正清空，避免封面与歌词闪断
            if missingPollCount < 4 {
                return
            }
            model?.applyMedia(MediaState())
            return
        }
        missingPollCount = 0

        let title = (object["title"] as? String) ?? ""
        let artist = (object["artist"] as? String) ?? ""
        let album = (object["album"] as? String) ?? ""
        let duration = MediaController.number(object["duration"])
        let artworkID = (object["artworkID"] as? String) ?? ""
        let previous = model?.media
        let sameTrack = previous?.hasInfo == true
            && previous?.title == title
            && previous?.artist == artist
            && previous?.album == album
            && abs((previous?.duration ?? 0) - duration) < 0.5

        if artworkID.isEmpty {
            if !sameTrack {
                cachedArtwork = nil
                lastArtworkID = ""
            }
        } else if artworkID != lastArtworkID {
            if let b64 = object["artwork"] as? String, !b64.isEmpty,
               let raw = Data(base64Encoded: b64), let image = NSImage(data: raw) {
                cachedArtwork = image
            } else if !sameTrack {
                cachedArtwork = nil
            }
            lastArtworkID = artworkID
        }

        let playing = (object["playing"] as? Bool) ?? false
        let elapsed = MediaController.number(object["elapsed"])
        var rate = MediaController.number(object["rate"])
        if playing && rate <= 0 { rate = 1 }
        if !playing { rate = 0 }

        var state = MediaState()
        state.hasInfo = true
        state.title = title
        state.artist = artist
        state.album = album
        state.duration = duration
        state.elapsed = elapsed
        state.rate = rate
        state.isPlaying = playing
        state.artworkID = artworkID.isEmpty && sameTrack ? lastArtworkID : artworkID
        state.artwork = cachedArtwork
        state.isDemo = false
        model?.applyMedia(state)
    }
}
