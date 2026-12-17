import CryptoKit
import Foundation

/// The hash chain, byte-compatible with pageswatch.py: each line ends " | <hash>", where hash is the first 16 hex
/// characters of sha256(previous hash + line without its hash), starting from sixteen zeros.
public enum Chain {
    public static let genesis = String(repeating: "0", count: 16)

    public static func hash(_ prev: String, _ body: String) -> String {
        SHA256.hash(data: Data((prev + body).utf8)).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    public static func split(_ line: String) -> (body: String, hash: String) {
        guard let r = line.range(of: " | ", options: .backwards) else { return (line, "") }
        return (String(line[..<r.lowerBound]), String(line[r.upperBound...]))
    }

    /// The 1-based number of the first line whose hash does not match, or nil when the chain is intact.
    public static func verify(text: String) -> Int? {
        var prev = genesis
        for (i, line) in text.components(separatedBy: "\n").enumerated() where !line.isEmpty {
            let (body, h) = split(line)
            if hash(prev, body) != h { return i + 1 }
            prev = h
        }
        return nil
    }

    static func lastHash(of url: URL) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let last = text.components(separatedBy: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        else { return genesis }
        return split(last).hash
    }
}

/// Appends hash-chained lines to a log, continuing the chain of whatever the file already holds.
public final class ChainedLog {
    public let url: URL
    public private(set) var prev: String

    public init(url: URL) {
        self.url = url
        prev = Chain.lastHash(of: url)
    }

    /// The chain only advances when the line reached the disk, so a failed write never leaves a gap.
    @discardableResult
    public func write(_ body: String) -> Bool {
        let h = Chain.hash(prev, body)
        let data = Data("\(body) | \(h)\n".utf8)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return false }
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch { return false }
        prev = h
        return true
    }
}

public enum ReadResult: Equatable {
    case text(String)
    case failed
    case gone
}

public enum Stamp {
    private static let iso: DateFormatter = formatter("yyyy-MM-dd'T'HH:mm:ssxxx")
    private static let file: DateFormatter = formatter("yyyyMMdd-HHmmss")

    /// Local time with its offset, as Python's isoformat(timespec="seconds") writes it (+00:00, never Z).
    public static func now() -> String { iso.string(from: Date()) }
    public static func snapshot() -> String { file.string(from: Date()) }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
}

/// One watched document: a poll per interval, snapshots on change, flags, and the closing SUMMARY block.
/// Text and key counts are passed in, so it runs in tests without Pages or any permission.
public final class Watcher {
    public struct Stats { public var polls = 0, active = 0, keys = 0, snapshots = 0, flags = 0 }

    public let log: ChainedLog
    public let keysOn: Bool
    public let started: String
    public private(set) var stats = Stats()
    public private(set) var words = 0
    public private(set) var lastFlag: String?

    private let history: URL
    private let interval: Int
    private let jump: Int
    let clock: () -> String
    let snapStamp: () -> String
    private let uptime: () -> TimeInterval
    private let startUptime: TimeInterval
    private var snapNo: Int
    private var prevText: String?
    private var activeIntervals: Set<Int> = []

    /// `keysLabel` nil means key counting is off for this watch.
    public init(logURL: URL, historyURL: URL, interval: Int, jump: Int, docName: String, docFile: String,
                keysLabel: String?, clock: @escaping () -> String = Stamp.now,
                snapStamp: @escaping () -> String = Stamp.snapshot,
                uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        log = ChainedLog(url: logURL)
        history = historyURL
        self.interval = interval
        self.jump = jump
        self.clock = clock
        self.snapStamp = snapStamp
        self.uptime = uptime
        keysOn = keysLabel != nil
        try? FileManager.default.createDirectory(at: historyURL, withIntermediateDirectories: true)
        snapNo = ((try? FileManager.default.contentsOfDirectory(atPath: historyURL.path)) ?? [])
            .filter { $0.hasSuffix(".txt") }.count
        started = clock()
        startUptime = uptime()
        log.write("\(started) | START | doc=\(docName) | path=\(docFile) | interval=\(interval)s | keys=\(keysLabel ?? "off")")
    }

    public static func flags(delta: Int, keys: Int?, changed: Bool, jump: Int) -> [String] {
        guard let keys else { return [] }
        var flags: [String] = []
        if delta > max(jump, keys / 3) { flags.append("PASTE-SIZED JUMP") }
        if changed && keys == 0 { flags.append("TEXT-CHANGED-NO-KEYS") }
        return flags
    }

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// One read. Returns false once the document is gone; that read logs only a FINAL-UNREAD line, and only when
    /// keys were pressed since the last read.
    @discardableResult
    public func poll(_ result: ReadResult, keys rawKeys: Int?) -> Bool {
        let keys = keysOn ? rawKeys ?? 0 : nil
        if let keys {
            stats.keys += keys
            if keys > 0 {
                // Reads now come more often than once per interval, so "active" counts interval-long stretches
                // since START that had keys, not reads with keys.
                activeIntervals.insert(Int((uptime() - startUptime) / Double(max(interval, 1))))
                stats.active = activeIntervals.count
            }
        }
        let ts = clock()
        let keysText = keys.map(String.init) ?? "n/a"
        let text: String
        switch result {
        case .gone:
            // Keys pressed after the last good read would otherwise vanish with the document.
            if let keys, keys > 0 {
                log.write("\(ts) | words=- | chars=- | delta=- | keys=\(keys) | FINAL-UNREAD")
            }
            return false
        case .failed:
            stats.flags += 1
            lastFlag = "POLL-FAILED"
            log.write("\(ts) | words=- | chars=- | delta=- | keys=\(keysText) | POLL-FAILED")
            return true
        case .text(let t):
            text = t
        }
        stats.polls += 1
        let count = Self.wordCount(text)
        let baseline = prevText == nil
        let changed = text != prevText
        let delta = count - words
        let flags = baseline ? ["BASELINE"] : Self.flags(delta: delta, keys: keys, changed: changed, jump: jump)
        if changed { snapshot(text) }
        let real = flags.filter { $0 != "BASELINE" }
        stats.flags += real.count
        if !real.isEmpty { lastFlag = real.joined(separator: ", ") }
        let deltaText = delta >= 0 ? "+\(delta)" : "\(delta)"
        log.write("\(ts) | words=\(count) | chars=\(text.unicodeScalars.count) | delta=\(deltaText) | keys=\(keysText) | \(flags.isEmpty ? "-" : flags.joined(separator: ", "))")
        prevText = text
        words = count
        return true
    }

    public func note(_ text: String) {
        log.write("\(clock()) | NOTE | \(text)")
    }

    public var elapsed: Int { Int(uptime() - startUptime) }

    /// Writes the SUMMARY block and returns the final hash (the chain head before the block, as pageswatch.py did).
    @discardableResult
    public func summary(reason: String) -> String {
        let active = keysOn ? "\(stats.active * interval)s" : "n/a"
        let keys = keysOn ? String(stats.keys) : "n/a"
        let final = log.prev
        for body in [
            "SUMMARY | stopped=\(reason)",
            "SUMMARY | start=\(started) | end=\(clock())",
            "SUMMARY | elapsed=\(elapsed)s | active=\(active) (intervals with keystrokes x interval)",
            "SUMMARY | keystrokes=\(keys) | snapshots=\(stats.snapshots) | flags=\(stats.flags)",
            "SUMMARY | log_folder=\(log.url.deletingLastPathComponent().path)",
            "SUMMARY | final_hash=\(final)",
        ] {
            log.write(body)
        }
        return final
    }

    private func snapshot(_ text: String) {
        snapNo += 1
        let name = String(format: "%04d-%@.txt", snapNo, snapStamp())
        try? text.write(to: history.appendingPathComponent(name), atomically: true, encoding: .utf8)
        stats.snapshots += 1
    }
}

/// Where a document's log lives, and the small pointer file beside the document.
public enum Storage {
    public static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("LightWrite-Logs")

    public static func safeName(_ title: String) -> String {
        let replaced = String(title.unicodeScalars.map { s -> Character in
            s == "/" || s == "\\" || s == ":" || s.value < 0x20 ? "_" : Character(s)
        })
        let trimmed = replaced.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "." })
        return trimmed.isEmpty ? "Untitled" : String(trimmed)
    }

    /// The document title: the file name without ".pages" when saved, else the Pages window name.
    public static func title(name: String, path: String) -> String {
        let base = path.isEmpty ? name : (path.hasSuffix("/") ? String(path.dropLast()) : path).components(separatedBy: "/").last ?? name
        return base.hasSuffix(".pages") ? String(base.dropLast(6)) : base
    }

    public static func folder(root: URL, title: String) -> (folder: URL, log: URL, history: URL) {
        let name = safeName(title)
        let folder = root.appendingPathComponent(name)
        return (folder, folder.appendingPathComponent("\(name)-log.txt"), folder.appendingPathComponent("\(name)-history"))
    }

    /// Writes <title>-lightwrite.txt beside the document only when missing or out of date.
    /// Returns nil on success or no change, else the error text.
    public static func writePointer(docFile: String, title: String, folder: URL) -> String? {
        let doc = URL(fileURLWithPath: docFile)
        let pointer = doc.deletingLastPathComponent().appendingPathComponent("\(title)-lightwrite.txt")
        let content = "LightWrite log folder: \(folder.path)\nDocument: \(doc.path)\n"
        if (try? String(contentsOf: pointer, encoding: .utf8)) == content { return nil }
        do {
            try content.write(to: pointer, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        return nil
    }
}
