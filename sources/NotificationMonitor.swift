import AppKit
import Foundation
import SQLite3

// MARK: - 通知应用图标与名称

enum NotificationAppearance {
    private static var iconCache: [String: NSImage] = [:]
    private static var nameCache: [String: String] = [:]
    private static var resolved = Set<String>()

    static func appName(for bundleIdentifier: String, fallback: String = "") -> String {
        if bundleIdentifier.isEmpty { return fallback.isEmpty ? "系统通知" : fallback }
        if resolved.contains(bundleIdentifier), let cached = nameCache[bundleIdentifier] {
            return cached
        }
        var result = fallback
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let bundle = Bundle(url: url)
            let localized = bundle?.localizedInfoDictionary
            result = (localized?["CFBundleDisplayName"] as? String)
                ?? (localized?["CFBundleName"] as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? fallback
        }
        if result.isEmpty { result = knownNames[bundleIdentifier] ?? "系统通知" }
        nameCache[bundleIdentifier] = result
        resolved.insert(bundleIdentifier)
        return result
    }

    static func prewarm(_ bundleIDs: [String]) {
        DispatchQueue.main.async {
            for id in bundleIDs {
                _ = appName(for: id)
                _ = icon(for: id)
            }
        }
    }

    static func icon(for bundleIdentifier: String) -> NSImage? {
        guard !bundleIdentifier.isEmpty else { return nil }
        if let cached = iconCache[bundleIdentifier] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        iconCache[bundleIdentifier] = image
        return image
    }

    static func bundleIdentifier(forName name: String) -> String? {
        knownNames.first(where: { $0.value == name })?.key
    }

    static func isMessagingApp(_ bundleIdentifier: String) -> Bool {
        messagingBundleIDs.contains(bundleIdentifier.lowercased())
    }

    private static let messagingBundleIDs: Set<String> = [
        "com.tencent.xinwechat",
        "com.alibaba.dingtalkmac",
        "com.electron.dingtalk",
        "com.tencent.weworkmac",
        "com.tencent.wework",
        "com.tencent.enterprisewechat"
    ]

    private static let knownNames: [String: String] = [
        "com.apple.MobileSMS": "信息",
        "com.apple.iChat": "信息",
        "com.apple.mail": "邮件",
        "com.apple.ScriptEditor2": "脚本编辑器",
        "com.apple.iCal": "日历",
        "com.apple.reminders": "提醒事项",
        "com.apple.Music": "音乐",
        "com.apple.finder": "访达",
        "com.apple.Safari": "Safari 浏览器",
        "com.apple.systempreferences": "系统设置",
        "com.tencent.xinWeChat": "微信",
        "com.alibaba.DingTalkMac": "钉钉",
        "com.electron.dingtalk": "钉钉",
        "com.tencent.WeWorkMac": "企业微信",
        "com.tencent.WeWork": "企业微信",
        "com.tencent.qq": "QQ"
    ]
}

// MARK: - 系统通知监听（读取通知中心数据库）

final class NotificationMonitor {
    var onNotification: ((NotificationItem) -> Void)?
    var onAccessChanged: ((Bool) -> Void)?
    var onExistingBannerIDs: (([String]) -> Void)?

    private struct QuerySchema {
        let listSQL: String
        let dataSQL: String
    }

    private struct RawMeta {
        let rowid: Int64
        let identifier: String
        let uuid: String
        let presented: Int?
        let deliveredDate: Double?
        let dataLength: Int
    }

    private struct ParsedContent {
        var title: String
        var subtitle: String
        var body: String
        var bundleIdentifier: String
        var deliveredAt: Date
        var hasAnyText: Bool
        var topKeys: String
    }

    private let queue = DispatchQueue(label: "local.dynamic-island.notifications", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var db: OpaquePointer?
    private var schema: QuerySchema?
    private var baselineReady = false
    private var baselineEstablishedAt = Date()
    private var lastReportedAccess: Bool?
    private var seenKeys = Set<String>()
    private var seenOrder: [String] = []
    private var reportedSchemaError = false
    private var reportedParseWarning = Set<String>()
    private let dbPath: String

    init() {
        if let override = ProcessInfo.processInfo.environment["DYNAMIC_ISLAND_NOTIFICATION_DB"], !override.isEmpty {
            dbPath = override
        } else {
            dbPath = FileManager.default.homeDirectoryForCurrentUser.path
                + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
        }
    }

    var databasePath: String { dbPath }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            // 主路径由辅助功能实时读取横幅；数据库作为回退与去重，降低轮询频率以节省 CPU
            source.schedule(deadline: .now(), repeating: 0.8, leeway: .milliseconds(100))
            source.setEventHandler { [weak self] in
                self?.poll()
            }
            self.timer = source
            source.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil
            if let handle = self.db {
                sqlite3_close(handle)
                self.db = nil
            }
        }
    }

    // MARK: - 轮询

    private func poll() {
        if db == nil {
            guard openDatabase() else { return }
        }
        guard let handle = db, let schema else { return }

        let metaResult = fetchRecentMeta(handle: handle, schema: schema)
        guard let metas = metaResult else { return }

        if !baselineReady {
            for meta in metas {
                remember(rowKey(meta))
            }
            baselineReady = true
            baselineEstablishedAt = Date()
            reportAccess(granted: true)
            let existingIDs = fetchExistingUUIDs(handle: handle)
            if !existingIDs.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    self?.onExistingBannerIDs?(existingIDs)
                }
            }
            return
        }

        let newRows = metas.filter { !seenKeys.contains(rowKey($0)) }.reversed()
        for meta in newRows {
            let key = rowKey(meta)
            remember(key)
            guard let data = fetchData(handle: handle, schema: schema, rowid: meta.rowid) else { continue }
            deliver(meta: meta, data: data, key: key)
        }
    }

    private func openDatabase() -> Bool {
        guard FileManager.default.fileExists(atPath: dbPath) else {
            reportAccess(granted: false)
            return false
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard rc == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            reportAccess(granted: false)
            return false
        }
        sqlite3_busy_timeout(handle, 25)
        guard let discovered = discoverSchema(handle: handle) else {
            sqlite3_close(handle)
            reportAccess(granted: false)
            return false
        }
        db = handle
        schema = discovered
        baselineReady = false
        reportedSchemaError = false
        return true
    }

    private func closeDatabase() {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
        schema = nil
        baselineReady = false
    }

    private func reportAccess(granted: Bool) {
        guard lastReportedAccess != granted else { return }
        lastReportedAccess = granted
        DispatchQueue.main.async { [weak self] in
            self?.onAccessChanged?(granted)
        }
    }

    private func remember(_ key: String) {
        guard !seenKeys.contains(key) else { return }
        seenKeys.insert(key)
        seenOrder.append(key)
        if seenOrder.count > 600 {
            let removed = seenOrder.removeFirst()
            seenKeys.remove(removed)
        }
    }

    private func rowKey(_ meta: RawMeta) -> String {
        if !meta.uuid.isEmpty { return "\(meta.identifier)|\(meta.uuid)" }
        return "\(meta.identifier)|row-\(meta.rowid)-\(Int(meta.deliveredDate ?? 0))-\(meta.dataLength)"
    }

    // MARK: - 数据库结构与查询

    private func tableColumns(handle: OpaquePointer, table: String) -> [String]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        var columns: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            columns.append(columnString(stmt, 1).lowercased())
        }
        return columns
    }

    private func discoverSchema(handle: OpaquePointer) -> QuerySchema? {
        guard let recordCols = tableColumns(handle: handle, table: "record") else { return nil }
        let recordSet = Set(recordCols)
        guard recordSet.contains("data") else {
            if !reportedSchemaError {
                reportedSchemaError = true
                Log.write("系统通知读取失败: 通知数据库缺少 record.data 表结构")
            }
            return nil
        }
        let appCols = Set(tableColumns(handle: handle, table: "app") ?? [])
        let hasAppID = recordSet.contains("app_id")
        let hasUUID = recordSet.contains("uuid")
        let hasPresented = recordSet.contains("presented")
        let hasDelivered = recordSet.contains("delivered_date")
        let hasJoin = hasAppID && appCols.contains("app_id") && appCols.contains("identifier")
        let fields = [
            "r.rowid",
            hasJoin ? "a.identifier" : "NULL",
            hasUUID ? "hex(r.uuid)" : "NULL",
            hasPresented ? "r.presented" : "NULL",
            hasDelivered ? "r.delivered_date" : "NULL",
            "length(r.data)"
        ]
        let from = hasJoin
            ? "FROM record r LEFT JOIN app a ON a.app_id = r.app_id"
            : "FROM record r"
        let listSQL = "SELECT \(fields.joined(separator: ", ")) \(from) ORDER BY r.rowid DESC LIMIT 60"
        let dataSQL = "SELECT r.data FROM record r WHERE r.rowid = ? LIMIT 1"
        return QuerySchema(listSQL: listSQL, dataSQL: dataSQL)
    }

    private func fetchRecentMeta(handle: OpaquePointer, schema: QuerySchema) -> [RawMeta]? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, schema.listSQL, -1, &stmt, nil) == SQLITE_OK else {
            Log.write("系统通知查询失败: \(String(cString: sqlite3_errmsg(handle)))")
            closeDatabase()
            reportAccess(granted: false)
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [RawMeta] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                let rowid = sqlite3_column_int64(stmt, 0)
                let identifier = columnString(stmt, 1)
                let uuid = columnString(stmt, 2)
                let presented: Int? = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 3))
                let delivered: Double? = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 4)
                let length = Int(sqlite3_column_int64(stmt, 5))
                rows.append(RawMeta(rowid: rowid,
                                    identifier: identifier,
                                    uuid: uuid,
                                    presented: presented,
                                    deliveredDate: delivered,
                                    dataLength: length))
            } else if step == SQLITE_DONE || step == SQLITE_BUSY {
                return rows
            } else {
                Log.write("系统通知读取中断: \(String(cString: sqlite3_errmsg(handle)))")
                closeDatabase()
                reportAccess(granted: false)
                return nil
            }
        }
    }

    private func fetchExistingUUIDs(handle: OpaquePointer) -> [String] {
        var stmt: OpaquePointer?
        let sql = "SELECT CASE WHEN typeof(uuid) = 'blob' THEN hex(uuid) ELSE CAST(uuid AS TEXT) END FROM record ORDER BY rowid DESC LIMIT 300"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnString(stmt, 0)
            if !id.isEmpty { ids.append(id) }
        }
        return ids
    }

    private func fetchData(handle: OpaquePointer, schema: QuerySchema, rowid: Int64) -> Data? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, schema.dataSQL, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, rowid)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return columnBlob(stmt, 0)
    }

    private func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let pointer = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self))
    }

    private func columnBlob(_ stmt: OpaquePointer?, _ index: Int32) -> Data {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let pointer = sqlite3_column_blob(stmt, index) else { return Data() }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return Data() }
        return Data(bytes: pointer, count: count)
    }

    // MARK: - 解析并投递通知

    private func deliver(meta: RawMeta, data: Data, key: String) {
        if meta.identifier == "local.dynamic-island.enabler" { return }
        let parsed = parse(meta: meta, data: data)
        // 清空通知中心后，更早的历史记录可能滑入最近窗口，避免把旧通知当成新消息
        if parsed.deliveredAt < baselineEstablishedAt.addingTimeInterval(-5) { return }
        let messaging = NotificationAppearance.isMessagingApp(parsed.bundleIdentifier)
        let hasText = parsed.hasAnyText
        let presented = meta.presented

        // 无正文且未展示的静默记录（例如仅更新角标）不弹出；消息类应用则尽量提示
        if !hasText && !messaging && presented == 0 {
            return
        }
        if parsed.bundleIdentifier.isEmpty && !hasText {
            return
        }

        var title = parsed.title
        var subtitle = parsed.subtitle
        let body = parsed.body
        if title.isEmpty && !subtitle.isEmpty {
            title = subtitle
            subtitle = ""
        }
        if title.isEmpty { title = "新消息" }

        if !hasText, reportedParseWarning.insert(key).inserted {
            Log.write("系统通知(未解析到正文，按应用提示): app=\(parsed.bundleIdentifier) uuid=\(meta.uuid) keys=[\(parsed.topKeys)]")
        }

        let item = NotificationItem(id: key,
                                    bundleIdentifier: parsed.bundleIdentifier,
                                    appName: "",
                                    title: title,
                                    subtitle: subtitle,
                                    body: body,
                                    deliveredAt: parsed.deliveredAt,
                                    appIcon: nil)
        DispatchQueue.main.async { [weak self] in
            self?.onNotification?(item)
        }
    }

    private func parse(meta: RawMeta, data: Data) -> ParsedContent {
        var result = ParsedContent(title: "", subtitle: "", body: "",
                                   bundleIdentifier: meta.identifier,
                                   deliveredAt: dateFromRaw(meta.deliveredDate),
                                   hasAnyText: false, topKeys: "")
        guard !data.isEmpty else { return result }
        var format = PropertyListSerialization.PropertyListFormat.binary
        var plistObject: Any?
        if let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format) {
            plistObject = obj
        } else if let unarchived = try? NSKeyedUnarchiver.unarchiveTopLevelObjectWithData(data) {
            plistObject = unarchived
        }
        guard let plistObject else { return result }
        let dict = plistObject as? [String: Any] ?? [:]
        result.topKeys = dict.keys.sorted().prefix(12).joined(separator: ",")

        var request: [String: Any] = [:]
        if let req = dict["req"] as? [String: Any] {
            request = req
        } else if let reqData = dict["req"] as? Data,
                  let nested = try? PropertyListSerialization.propertyList(from: reqData, options: [], format: nil),
                  let req = nested as? [String: Any] {
            request = req
        } else if let req = dict["request"] as? [String: Any] {
            request = req
        }

        func directText(_ keys: [String]) -> String {
            for source in [request, dict] {
                for key in keys {
                    if let value = source[key] as? String, !value.isEmpty { return value }
                }
            }
            return ""
        }

        var title = directText(["titl", "title"])
        var subtitle = directText(["subt", "subtitle"])
        var body = directText(["body", "message"])

        if title.isEmpty && subtitle.isEmpty && body.isEmpty {
            // 兼容 KeyedArchiver、嵌套字典等非常规结构
            title = recursiveText(plistObject, keys: ["titl", "title"])
            subtitle = recursiveText(plistObject, keys: ["subt", "subtitle"])
            body = recursiveText(plistObject, keys: ["body", "message"])
        }

        if result.bundleIdentifier.isEmpty {
            result.bundleIdentifier = directText(["app", "bundleIdentifier", "bundle"])
        }
        let rawDate = (dict["date"] as? NSNumber)?.doubleValue
            ?? (request["date"] as? NSNumber)?.doubleValue
            ?? meta.deliveredDate
            ?? 0
        result.deliveredAt = dateFromRaw(rawDate)
        result.title = title
        result.subtitle = subtitle
        result.body = body
        result.hasAnyText = !(title.isEmpty && subtitle.isEmpty && body.isEmpty)
        return result
    }

    private func recursiveText(_ object: Any, keys: [String], depth: Int = 0) -> String {
        if depth > 7 { return "" }
        if let dict = object as? [String: Any] {
            for key in keys {
                if let value = dict[key] as? String, !value.isEmpty { return value }
            }
            for (_, value) in dict {
                let found = recursiveText(value, keys: keys, depth: depth + 1)
                if !found.isEmpty { return found }
            }
        } else if let array = object as? [Any] {
            for value in array {
                let found = recursiveText(value, keys: keys, depth: depth + 1)
                if !found.isEmpty { return found }
            }
        }
        return ""
    }

    private func dateFromRaw(_ raw: Double?) -> Date {
        guard let raw, raw > 0 else { return Date() }
        if raw > 1_200_000_000 { return Date(timeIntervalSince1970: raw) }
        return Date(timeIntervalSinceReferenceDate: raw)
    }


    // MARK: - 辅助功能诊断：读取通知中心横幅

    static func dumpNotificationCenterAX(seconds: Double = 8.0) {
        func out(_ line: String) {
            print(line)
            fflush(stdout)
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            ($0.bundleIdentifier ?? "").lowercased().contains("notificationcenter")
        }
        out("trusted=\(AXIsProcessTrusted()) apps=\(apps.map { "\($0.localizedName ?? "?")/\($0.bundleIdentifier ?? "?")/\($0.processIdentifier)" })")
        guard let app = apps.first else { return }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)

        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
            return value
        }
        func text(_ el: AXUIElement, _ name: String) -> String {
            guard let v = attr(el, name) else { return "" }
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            return ""
        }
        func snapshot() -> [String] {
            var lines: [String] = []
            var visited = 0
            func walk(_ el: AXUIElement, depth: Int) {
                if visited > 250 || depth > 12 { return }
                visited += 1
                let role = text(el, "AXRole")
                let subrole = text(el, "AXSubrole")
                let roleDesc = text(el, "AXRoleDescription")
                let title = text(el, "AXTitle")
                let value = text(el, "AXValue")
                let desc = text(el, "AXDescription")
                let help = text(el, "AXHelp")
                let ident = text(el, "AXIdentifier")
                let val = text(el, "AXValue")
                let interesting = !title.isEmpty || !value.isEmpty || !desc.isEmpty || !help.isEmpty || !ident.isEmpty || depth <= 2
                if interesting {
                    lines.append("\(String(repeating: " ", count: depth))[\(role)/\(subrole)] title=[\(title)] value=[\(value)] desc=[\(desc)] help=[\(help)] id=[\(ident)] rd=[\(roleDesc)] val=\(val.prefix(40))")
                }
                if let children = attr(el, "AXChildren") as? [AXUIElement] {
                    for child in children { walk(child, depth: depth + 1) }
                }
            }
            if let children = attr(axApp, "AXChildren") as? [AXUIElement] {
                for child in children { walk(child, depth: 0) }
            }
            return lines
        }

        let end = Date().addingTimeInterval(seconds)
        var last = ""
        while Date() < end {
            let snap = snapshot()
            let joined = snap.joined(separator: "\n")
            if joined != last && !joined.isEmpty {
                last = joined
                out("=== SNAP ref=\(String(format: "%.3f", Date().timeIntervalSinceReferenceDate)) ===")
                for line in snap { out(line) }
            }
            usleep(80_000)
        }
        out("dump end")
    }

    // MARK: - 诊断输出

    static func watchDiagnostic(seconds: Double = 8.0) {
        let path = FileManager.default.homeDirectoryForCurrentUser.path
            + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
        func out(_ line: String) {
            print(line)
            fflush(stdout)
        }
        out(String(format: "watch start ref=%.3f", Date().timeIntervalSinceReferenceDate))
        let end = Date().addingTimeInterval(seconds)
        var last: Int64 = -1
        while Date() < end {
            var handle: OpaquePointer?
            if sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
               let handle {
                var stmt: OpaquePointer?
                let sql = "SELECT COALESCE(MAX(rowid),0), (SELECT COALESCE(delivered_date,0) FROM record ORDER BY rowid DESC LIMIT 1) FROM record"
                if sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK {
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        let rid = sqlite3_column_int64(stmt, 0)
                        let delivered = sqlite3_column_double(stmt, 1)
                        if rid != last {
                            last = rid
                            let now = Date().timeIntervalSinceReferenceDate
                            out(String(format: "rowid=%lld seen_ref=%.3f delivered=%.3f lag=%.3fs", rid, now, delivered, now - delivered))
                        }
                    }
                }
                if let stmt { sqlite3_finalize(stmt) }
                sqlite3_close(handle)
            } else if let handle {
                sqlite3_close(handle)
            }
            usleep(30_000)
        }
        out("watch end")
    }

    static func diagnosticDump(limit: Int = 12) -> String {
        let path = FileManager.default.homeDirectoryForCurrentUser.path
            + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
        var lines: [String] = ["数据库: \(path)"]
        guard FileManager.default.fileExists(atPath: path) else {
            lines.append("文件不存在")
            return lines.joined(separator: "\n")
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard rc == SQLITE_OK, let handle else {
            lines.append("打开失败 rc=\(rc) err=\(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "nil")")
            if let handle { sqlite3_close(handle) }
            return lines.joined(separator: "\n")
        }
        defer { sqlite3_close(handle) }

        func scalarText(_ sql: String) -> String {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
                return "ERR: \(String(cString: sqlite3_errmsg(handle)))"
            }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                return String(cString: UnsafeRawPointer(c).assumingMemoryBound(to: CChar.self))
            }
            return "-"
        }
        lines.append("journal_mode=\(scalarText("PRAGMA journal_mode")) max_rowid=\(scalarText("SELECT COALESCE(MAX(rowid),0) FROM record")) count=\(scalarText("SELECT COUNT(*) FROM record"))")
        lines.append("presented分布=\(scalarText("SELECT GROUP_CONCAT(p || ':' || c, ',') FROM (SELECT presented AS p, COUNT(*) AS c FROM record GROUP BY presented)"))")
        lines.append("record列=\(scalarText("SELECT GROUP_CONCAT(name, ',') FROM pragma_table_info('record')"))")

        let sql = "SELECT r.rowid, COALESCE(a.identifier,''), COALESCE(hex(r.uuid),''), COALESCE(r.presented,-1), COALESCE(r.delivered_date,0), r.data FROM record r LEFT JOIN app a ON a.app_id = r.app_id ORDER BY r.rowid DESC LIMIT \(max(1, limit))"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            lines.append("查询失败: \(String(cString: sqlite3_errmsg(handle)))")
            return lines.joined(separator: "\n")
        }
        defer { sqlite3_finalize(stmt) }
        var n = 0
        while sqlite3_step(stmt) == SQLITE_ROW {
            n += 1
            let rowid = sqlite3_column_int64(stmt, 0)
            let app = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let uuid = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let presented = sqlite3_column_int64(stmt, 3)
            let delivered = sqlite3_column_double(stmt, 4)
            let blobLen = Int(sqlite3_column_bytes(stmt, 5))
            var blobData = Data()
            if let bytes = sqlite3_column_blob(stmt, 5), blobLen > 0 {
                blobData = Data(bytes: bytes, count: blobLen)
            }
            var summary = ""
            if let plist = try? PropertyListSerialization.propertyList(from: blobData, options: [], format: nil) as? [String: Any] {
                let req = (plist["req"] as? [String: Any]) ?? (plist["request"] as? [String: Any]) ?? [:]
                let topKeys = plist.keys.sorted().joined(separator: ",")
                let reqKeys = req.keys.sorted().joined(separator: ",")
                func s(_ d: [String: Any], _ k: String) -> String {
                    if let v = d[k] as? String { return v }
                    if let v = d[k] { return String(describing: v) }
                    return ""
                }
                summary = "title=[\(s(req, "titl"))/\(s(plist, "title"))] subt=[\(s(req, "subt"))] body=[\(s(req, "body"))] topKeys=[\(topKeys)] reqKeys=[\(reqKeys)]"
            } else {
                summary = "plist解析失败"
            }
            lines.append("#\(rowid) app=\(app) uuid=\(uuid) presented=\(presented) delivered=\(Int(delivered)) dataLen=\(blobLen) \(summary)")
        }
        if n == 0 { lines.append("record 表为空") }
        return lines.joined(separator: "\n")
    }
}