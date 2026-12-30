import Foundation

/// Codex 写入本机会话的最近一次限额快照。周期由服务返回，不能假定 primary 总是 5 小时。
struct CodexQuota: Equatable {
    struct Window: Equatable {
        let minutes: Int
        let used: Double
        let reset: Date

        var period: String {
            if minutes.isMultiple(of: 1440) { return "\(minutes / 1440)天" }
            if minutes.isMultiple(of: 60) { return "\(minutes / 60)小时" }
            return "\(minutes)分钟"
        }

        var shortPeriod: String {
            if minutes.isMultiple(of: 1440) { return "\(minutes / 1440)d" }
            if minutes.isMultiple(of: 60) { return "\(minutes / 60)h" }
            return "\(minutes)m"
        }

        var percent: String { "\(Int(used.rounded()))%" }
        var usageText: String { "\(shortPeriod) 已用 \(percent)" }
    }

    let recordedAt: Date
    let windows: [Window]
}

enum CodexQuotaState: Equatable {
    case disabled, loading, missing, expired, unreadable
    case available(CodexQuota)

    var message: String {
        switch self {
        case .disabled: return "未开启"
        case .loading: return "正在读取"
        case .missing: return "暂无记录"
        case .expired: return "等待更新"
        case .unreadable: return "读取失败"
        case .available: return "已检测到额度"
        }
    }
}

final class CodexQuotaReader {
    static var sessionsURL: URL {
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        let home = env.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            : URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        return home.appendingPathComponent("sessions", isDirectory: true)
    }

    private struct Event: Decodable {
        struct Payload: Decodable {
            struct Limits: Decodable {
                struct Window: Decodable {
                    let used_percent: Double?
                    let window_minutes: Int?
                    let resets_at: TimeInterval?

                    var value: CodexQuota.Window? {
                        guard let used = used_percent, used.isFinite, used >= 0,
                              let minutes = window_minutes, minutes > 0,
                              let reset = resets_at, reset > 0 else { return nil }
                        return .init(minutes: minutes, used: min(100, used),
                                     reset: Date(timeIntervalSince1970: reset))
                    }
                }

                let limit_id: String?
                let primary: Window?
                let secondary: Window?
            }
            let type: String
            let rate_limits: Limits?
        }
        let type: String
        let timestamp: String
        let payload: Payload
    }

    private let decoder = JSONDecoder()
    private let seconds = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format
    }()

    // 仅在额度队列上访问。保存最近文件的位置和已解析的限额，不缓存会话正文。
    private struct Session: Equatable {
        let url: URL
        let modified: Date
        let size: Int
    }
    private var rootURL: URL?
    private var recent: [Session] = []
    private var snapshots: [URL: CodexQuota] = [:]
    private var lastScan: Date?
    private(set) var fullScanCount = 0

    func read(at root: URL = CodexQuotaReader.sessionsURL, now: Date = Date(), forceScan: Bool = false) -> CodexQuotaState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else {
            rootURL = nil
            recent.removeAll()
            snapshots.removeAll()
            return .missing
        }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        var failed = false
        var candidates: [Session] = []
        func consider(_ file: URL) {
            guard file.pathExtension == "jsonl", file.lastPathComponent.hasPrefix("rollout-"),
                  let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true, let modified = info.contentModificationDate,
                  let size = info.fileSize else { return }
            candidates.append(Session(url: file, modified: modified, size: size))
        }
        let age = lastScan.map { now.timeIntervalSince($0) } ?? .infinity
        if forceScan || rootURL != root || !(0..<300).contains(age) {
            guard let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                            options: [.skipsHiddenFiles], errorHandler: { _, _ in
                failed = true
                return true
            }) else { return .unreadable }
            for case let file as URL in files { consider(file) }
            lastScan = failed ? nil : now
            rootURL = root
            fullScanCount += 1
        } else {
            // 新会话可能跨时区或跨日。只列根目录和当天目录的直接子项，再检查最近的旧会话。
            var folders: Set<URL> = [root]
            for zone in [TimeZone.current, TimeZone(secondsFromGMT: 0)!] {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                let date = calendar.dateComponents([.year, .month, .day], from: now)
                let path = String(format: "%04d/%02d/%02d", date.year!, date.month!, date.day!)
                folders.insert(root.appendingPathComponent(path, isDirectory: true))
            }
            for folder in folders where fm.fileExists(atPath: folder.path) {
                do {
                    guard (try folder.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { continue }
                    try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                               options: .skipsHiddenFiles).forEach(consider)
                } catch { failed = true }
            }
            let listed = Set(candidates.map(\.url))
            for file in recent where !listed.contains(file.url) {
                consider(URL(fileURLWithPath: file.url.path))
            }
        }
        let previous = recent
        recent = Array(candidates.sorted { $0.modified > $1.modified }.prefix(20))
        let oldSnapshots = snapshots
        snapshots.removeAll(keepingCapacity: true)
        var latest: CodexQuota?
        for file in recent {
            if let latest, file.modified < latest.recordedAt { break }
            do {
                let snapshot: CodexQuota?
                if !forceScan, previous.contains(file), let cached = oldSnapshots[file.url] {
                    snapshot = cached
                } else {
                    snapshot = try lastSnapshot(file.url)
                }
                guard let found = snapshot else { continue }
                snapshots[file.url] = found
                if found.recordedAt > (latest?.recordedAt ?? .distantPast) { latest = found }
            } catch { failed = true }
        }
        guard let latest else { return failed ? .unreadable : .missing }
        let valid = latest.windows.filter { $0.reset > now }
        guard !valid.isEmpty else { return .expired }
        return .available(CodexQuota(recordedAt: latest.recordedAt, windows: valid))
    }

    /// 只向后分块查找 token_count 事件，跳过截断行和其他限额池，不记录会话内容。
    private func lastSnapshot(_ url: URL) throws -> CodexQuota? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset = try handle.seekToEnd()
        var suffix = Data()
        let marker = Data("\"rate_limits\"".utf8)
        // 每个文件最多读 2 MiB，通常只需最后 64 KiB。
        for _ in 0..<32 where offset > 0 {
            let size = min(offset, 65536)
            offset -= size
            try handle.seek(toOffset: offset)
            guard var block = try handle.read(upToCount: Int(size)), !block.isEmpty else { break }
            block.append(suffix)
            let lines = block.split(separator: 0x0a, omittingEmptySubsequences: false)
            let start = offset == 0 ? 0 : 1
            for line in lines.dropFirst(start).reversed() where line.range(of: marker) != nil {
                guard let event = try? decoder.decode(Event.self, from: line),
                      event.type == "event_msg", event.payload.type == "token_count",
                      let limits = event.payload.rate_limits,
                      limits.limit_id == nil || limits.limit_id == "codex",
                      let date = fractional.date(from: event.timestamp) ?? seconds.date(from: event.timestamp)
                else { continue }
                let windows = [limits.primary?.value, limits.secondary?.value].compactMap { $0 }
                if !windows.isEmpty { return CodexQuota(recordedAt: date, windows: windows) }
            }
            suffix = Data(lines[0])
        }
        return nil
    }
}

final class CodexQuotaStore {
    static let shared = CodexQuotaStore()
    static let didChange = Notification.Name("LumaRow.CodexQuotaChanged")
    private let queue = DispatchQueue(label: "io.lumarow.mac.codex-quota", qos: .utility)
    private let reader = CodexQuotaReader()
    private var refreshing = false
    private(set) var state: CodexQuotaState = .disabled

    func refresh(forceScan: Bool = false) {
        guard Settings.showQuotaWidgets else {
            update(.disabled)
            return
        }
        guard !refreshing else { return }
        refreshing = true
        if state == .disabled { update(.loading) }
        queue.async {
            let result = self.reader.read(forceScan: forceScan)
            DispatchQueue.main.async {
                self.refreshing = false
                self.update(Settings.showQuotaWidgets ? result : .disabled)
            }
        }
    }

    private func update(_ result: CodexQuotaState) {
        guard state != result else { return }
        state = result
        if case let .available(quota) = result {
            DebugLog.write("CodexQuota windows=\(quota.windows.map(\.shortPeriod))")
        } else {
            DebugLog.write("CodexQuota \(result.message)")
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
