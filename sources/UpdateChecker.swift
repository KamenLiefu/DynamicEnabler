import AppKit
import Foundation

// MARK: - 更新状态

struct UpdateState: Equatable {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case downloading
        case downloaded
        case failed
    }

    var phase: Phase = .idle
    var currentVersion: String = UpdateChecker.currentVersion
    var latestVersion: String = ""
    var assetName: String = ""
    var releaseURL: URL? = nil
    var downloadURL: URL? = nil
    var notes: String = ""
    var progress: Double = 0
    var downloadedPath: String? = nil
    var errorMessage: String? = nil
    var checkedAt: Date? = nil

    var isBusy: Bool { phase == .checking || phase == .downloading }

    var chipTitle: String {
        switch phase {
        case .idle: return "更新"
        case .checking: return "检查中…"
        case .upToDate: return "已是最新"
        case .available: return latestVersion.isEmpty ? "发现新版" : "发现 v\(latestVersion)"
        case .downloading: return "下载 \(Int((progress * 100).rounded()))%"
        case .downloaded: return latestVersion.isEmpty ? "可安装" : "安装 v\(latestVersion)"
        case .failed: return "重试更新"
        }
    }

    var chipIcon: String {
        switch phase {
        case .idle: return "arrow.triangle.2.circlepath"
        case .checking: return "arrow.triangle.2.circlepath"
        case .upToDate: return "checkmark.circle.fill"
        case .available: return "arrow.down.circle.fill"
        case .downloading: return "arrow.down.circle"
        case .downloaded: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var menuTitle: String {
        let current = currentVersion.isEmpty ? "" : "（当前 v\(currentVersion)）"
        switch phase {
        case .idle:
            return "检查 GitHub 更新\(current)"
        case .checking:
            return "正在检查 GitHub 更新…"
        case .upToDate:
            return "已是最新版本 v\(currentVersion)（点击重新检查）"
        case .available:
            return "发现新版本 v\(latestVersion)（点击下载）"
        case .downloading:
            return "正在下载新版本 v\(latestVersion)（\(Int((progress * 100).rounded()))%）"
        case .downloaded:
            return "新版本 v\(latestVersion) 已下载（点击打开安装包）"
        case .failed:
            if let errorMessage, !errorMessage.isEmpty {
                return "检查更新失败：\(errorMessage)（点击重试）"
            }
            return "检查更新失败（点击重试）"
        }
    }

    var summary: String {
        switch phase {
        case .idle: return "idle current=\(currentVersion)"
        case .checking: return "checking current=\(currentVersion)"
        case .upToDate: return "upToDate current=\(currentVersion) latest=\(latestVersion)"
        case .available: return "available current=\(currentVersion) latest=\(latestVersion) asset=\(assetName)"
        case .downloading: return String(format: "downloading v%@ %.0f%%", latestVersion, progress * 100)
        case .downloaded: return "downloaded v\(latestVersion) path=\(downloadedPath ?? "")"
        case .failed: return "failed error=\(errorMessage ?? "未知")"
        }
    }
}

// MARK: - GitHub 更新检查与下载

final class UpdateChecker: NSObject, URLSessionDownloadDelegate {
    static let owner = "KamenLiefu"
    static let repo = "DynamicEnabler"
    static let latestReleaseAPI = "https://api.github.com/repos/\(owner)/\(repo)/releases/latest"

    static var currentVersion: String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        return normalizeVersion(raw)
    }

    var onStateChange: ((UpdateState) -> Void)?

    private(set) var state = UpdateState()
    private var apiSession: URLSession?
    private var downloadSession: URLSession?
    private var checkTask: URLSessionDataTask?
    private var downloadTask: URLSessionDownloadTask?
    private var periodicTimer: Timer?
    private var started = false
    private var destinationURL: URL?

    private let checkInterval: TimeInterval = 4 * 3600

    func start(autoCheckDelay: TimeInterval = 4.0) {
        guard !started else { return }
        started = true
        state.currentVersion = Self.currentVersion
        publish()
        let timer = Timer(timeInterval: checkInterval, repeats: true) { [weak self] _ in
            self?.check(manual: false)
        }
        timer.tolerance = 120
        RunLoop.main.add(timer, forMode: .common)
        periodicTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + autoCheckDelay) { [weak self] in
            self?.check(manual: false)
        }
    }

    func stop() {
        started = false
        periodicTimer?.invalidate()
        periodicTimer = nil
        checkTask?.cancel()
        checkTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        apiSession?.invalidateAndCancel()
        apiSession = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        onStateChange = nil
    }

    func check(manual: Bool) {
        if state.phase == .checking || state.phase == .downloading { return }
        if state.phase == .downloaded, let path = state.downloadedPath, FileManager.default.fileExists(atPath: path) {
            if manual {
                Log.write("更新检查: v\(state.latestVersion) 安装包已下载，等待点击安装")
                publish()
            }
            return
        }
        state.currentVersion = Self.currentVersion
        state.errorMessage = nil
        state.phase = .checking
        publish()
        Log.write("更新检查: 开始检查 GitHub 最新版本（当前 v\(state.currentVersion)）")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        apiSession = session
        guard let url = URL(string: Self.latestReleaseAPI) else {
            fail("更新地址无效", manual: manual)
            return
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DynamicEnabler/\(state.currentVersion)", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    if (error as NSError).code == NSURLErrorCancelled { return }
                    self.fail(error.localizedDescription, manual: manual)
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    self.fail("网络响应无效", manual: manual)
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    self.fail("GitHub 返回 HTTP \(http.statusCode)", manual: manual)
                    return
                }
                guard let data, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    self.fail("更新信息解析失败", manual: manual)
                    return
                }
                self.handleCheckResult(.success(object), manual: manual)
            }
        }
        checkTask = task
        task.resume()
    }

    private func handleCheckResult(_ result: Result<[String: Any], Error>, manual: Bool) {
        apiSession?.finishTasksAndInvalidate()
        apiSession = nil
        checkTask = nil
        switch result {
        case .failure(let error):
            if (error as NSError).code == NSURLErrorCancelled { return }
            fail(error.localizedDescription, manual: manual)
        case .success(let json):
            guard let tag = json["tag_name"] as? String, !tag.isEmpty else {
                fail("发布信息缺少版本号", manual: manual)
                return
            }
            let latest = Self.normalizeVersion(tag)
            state.checkedAt = Date()
            state.latestVersion = latest
            state.notes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let html = json["html_url"] as? String, let url = URL(string: html) {
                state.releaseURL = url
            } else {
                state.releaseURL = URL(string: "https://github.com/\(Self.owner)/\(Self.repo)/releases")
            }
            let assets = json["assets"] as? [[String: Any]] ?? []
            var selected: (name: String, url: URL)?
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let urlString = asset["browser_download_url"] as? String,
                      let url = URL(string: urlString) else { continue }
                let lowered = name.lowercased()
                guard lowered.hasSuffix(".dmg") else { continue }
                if lowered.contains("dynamicenabler") || lowered.contains(latest) {
                    selected = (name, url)
                    if lowered.contains(latest) { break }
                } else if selected == nil {
                    selected = (name, url)
                }
            }
            if selected == nil, let urlString = json["zipball_url"] as? String, let url = URL(string: urlString) {
                selected = ("DynamicEnabler-\(latest).zip", url)
            }
            state.assetName = selected?.name ?? "DynamicEnabler-\(latest).dmg"
            state.downloadURL = selected?.url

            if Self.compareVersions(latest, state.currentVersion) > 0 {
                Log.write("更新检查: 发现新版本 v\(latest)（当前 v\(state.currentVersion)），开始同步下载")
                state.phase = .available
                publish()
                if state.downloadURL != nil {
                    startDownload()
                } else {
                    Log.write("更新下载失败: 发布页没有可下载的安装包")
                    state.phase = .failed
                    state.errorMessage = "发布页缺少安装包"
                    publish()
                }
            } else {
                state.phase = .upToDate
                state.progress = 0
                state.downloadedPath = nil
                Log.write("更新检查: 当前已是最新版本 v\(state.currentVersion)（GitHub 最新 v\(latest)）")
                publish()
            }
        }
    }

    private func startDownload() {
        guard let url = state.downloadURL else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let rawName = state.assetName.isEmpty ? "DynamicEnabler-\(state.latestVersion).dmg" : state.assetName
        let safeName = URL(fileURLWithPath: rawName).lastPathComponent
        let destination = downloads.appendingPathComponent(safeName, isDirectory: false)
        destinationURL = destination

        state.phase = .downloading
        state.progress = 0
        state.downloadedPath = nil
        state.errorMessage = nil
        publish()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        downloadSession = session
        var request = URLRequest(url: url)
        request.setValue("DynamicEnabler/\(state.currentVersion)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        downloadTask = task
        Log.write("更新下载: 开始下载 v\(state.latestVersion) \(safeName)")
        task.resume()
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let newProgress = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        if abs(newProgress - state.progress) >= 0.01 || newProgress >= 1.0 {
            state.progress = newProgress
            publish()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let destination = destinationURL else {
            fail("下载目标路径无效", manual: true)
            return
        }
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 64 * 1024 else {
                try? fm.removeItem(at: destination)
                throw makeError("下载文件不完整")
            }
            state.phase = .downloaded
            state.progress = 1
            state.downloadedPath = destination.path
            state.errorMessage = nil
            publish()
            Log.write("更新下载: 完成 v\(state.latestVersion)，已保存到 \(destination.path)（\(size) 字节）")
        } catch {
            state.phase = .failed
            state.errorMessage = "保存安装包失败"
            publish()
            Log.write("更新下载: 保存失败 \(error.localizedDescription)")
        }
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
        self.downloadTask = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if state.phase == .downloaded { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        state.phase = .failed
        state.errorMessage = "下载失败"
        publish()
        Log.write("更新下载: 失败 \(error.localizedDescription)")
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
        self.downloadTask = nil
    }

    // MARK: 安装包与发布页

    func openDownloaded() {
        if let path = state.downloadedPath, FileManager.default.fileExists(atPath: path) {
            Log.write("更新安装: 打开已下载安装包 \(path)")
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        openReleasePage()
    }

    func openReleasePage() {
        if let url = state.releaseURL {
            Log.write("更新安装: 打开 GitHub 发布页 \(url.absoluteString)")
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "https://github.com/\(Self.owner)/\(Self.repo)/releases/latest") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: 辅助

    private func publish() {
        onStateChange?(state)
    }

    private func fail(_ message: String, manual: Bool) {
        Log.write("更新检查: 失败 \(message)")
        if manual {
            state.phase = .failed
            state.errorMessage = message
        } else if state.phase == .checking {
            state.phase = .idle
            state.errorMessage = nil
        }
        publish()
    }

    private func makeError(_ message: String) -> Error {
        NSError(domain: "DynamicEnabler.Update", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func normalizeVersion(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("v") { value.removeFirst() }
        return value
    }

    static func compareVersions(_ a: String, _ b: String) -> Int {
        let left = normalizeVersion(a).split(separator: "-").first.map(String.init) ?? normalizeVersion(a)
        let right = normalizeVersion(b).split(separator: "-").first.map(String.init) ?? normalizeVersion(b)
        let la = left.split(separator: ".").map { Int($0) ?? 0 }
        let rb = right.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(la.count, rb.count)
        for index in 0..<count {
            let x = index < la.count ? la[index] : 0
            let y = index < rb.count ? rb[index] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }
}
