import Foundation

/// One writing and its proof: the document, the log folder, and the latest numbers read from the log's own lines.
/// Keys and flags are totals over every session of the log; `keys` is nil when no session counted keys.
public struct ProofRecord: Codable, Equatable, Identifiable {
    public enum Status: String, Codable { case watching, ended }

    public var id: String
    public var title: String
    /// Empty for a document that was never saved.
    public var documentPath: String
    public var proofFolder: String
    public var created: Date
    public var ended: Date?
    public var status: Status
    public var words: Int
    public var keys: Int?
    public var flags: Int
    /// nil until verified; then "OK" or "BROKEN line N".
    public var lastVerify: String?

    public init(title: String, documentPath: String, proofFolder: String, created: Date, ended: Date? = nil,
                status: Status, words: Int = 0, keys: Int? = nil, flags: Int = 0, lastVerify: String? = nil) {
        id = proofFolder
        self.title = title
        self.documentPath = documentPath
        self.proofFolder = proofFolder
        self.created = created
        self.ended = ended
        self.status = status
        self.words = words
        self.keys = keys
        self.flags = flags
        self.lastVerify = lastVerify
    }

    public var logURL: URL {
        let folder = URL(fileURLWithPath: proofFolder)
        return folder.appendingPathComponent("\(folder.lastPathComponent)-log.txt")
    }

    /// "OK" or "BROKEN line N", as stored in `lastVerify`.
    public static func verifyText(_ brokenLine: Int?) -> String {
        brokenLine.map { "BROKEN line \($0)" } ?? "OK"
    }

    /// As above, then the photos: "BROKEN photo <file>" for the first changed or missing one, or "OK (photos not
    /// included)" for an export without them.
    public static func verifyText(_ brokenLine: Int?, photos: PhotoCheck) -> String {
        if brokenLine != nil { return verifyText(brokenLine) }
        if photos.notIncluded { return "OK (photos not included)" }
        if let file = photos.changed.first ?? photos.missing.first { return "BROKEN photo \(file)" }
        return "OK"
    }

    /// The path with the home folder as "~" and iCloud Drive by name.
    public static func shortPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let icloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        if path.hasPrefix(icloud) { return "iCloud Drive" + path.dropFirst(icloud.count) }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// A running session's totals: what earlier sessions left in the record plus this session's own.
    public static func total(base: Int?, session: Int?) -> Int? {
        guard base != nil || session != nil else { return nil }
        return (base ?? 0) + (session ?? 0)
    }
}

/// What a log's own START, poll and SUMMARY lines say. Never reads the document or its snapshots.
public struct LogScan: Equatable {
    public var docName = ""
    public var docPath = ""
    public var created: Date?
    public var ended: Date?
    public var words = 0
    public var keys: Int?
    public var flags = 0

    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return f
    }()

    /// nil when the text has no START line.
    public static func scan(_ text: String) -> LogScan? {
        var s = LogScan()
        var sawStart = false
        var endedOnSummary = false
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            let parts = Chain.split(line).body.components(separatedBy: " | ")
            func value(_ key: String) -> String? {
                parts.first(where: { $0.hasPrefix(key + "=") }).map { String($0.dropFirst(key.count + 1)) }
            }
            if parts.count > 1, parts[1] == "START" {
                if !sawStart { s.created = iso.date(from: parts[0]) }
                sawStart = true
                s.docName = value("doc") ?? ""
                let path = value("path") ?? ""
                s.docPath = path == "unsaved" ? "" : path
                endedOnSummary = false
            } else if parts.first == "SUMMARY" {
                endedOnSummary = true
                if let end = value("end") { s.ended = iso.date(from: end) }
                if let k = value("keystrokes").flatMap(Int.init) { s.keys = (s.keys ?? 0) + k }
                if let f = value("flags").flatMap(Int.init) { s.flags += f }
            } else if let w = value("words").flatMap(Int.init) {
                s.words = w
                endedOnSummary = false
            } else {
                endedOnSummary = false
            }
        }
        guard sawStart else { return nil }
        if !endedOnSummary { s.ended = nil }
        return s
    }
}

/// The proof library: one record per log folder, kept as JSON beside the logs (local, never iCloud).
public final class ProofIndex {
    public let url: URL
    public let root: URL
    public private(set) var records: [ProofRecord] = []

    public static let defaultURL = Storage.defaultRoot.appendingPathComponent("index.json")

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Loads the index, adds a record for any log folder it does not know yet (the first launch adds every
    /// existing one), and marks anything still "watching" as ended: no watch survives a relaunch.
    public init(url: URL = ProofIndex.defaultURL, root: URL = Storage.defaultRoot) {
        self.url = url
        self.root = root
        if let data = try? Data(contentsOf: url), let saved = try? Self.decoder.decode([ProofRecord].self, from: data) {
            records = saved
        }
        var changed = false
        for i in records.indices where records[i].status == .watching {
            records[i].status = .ended
            changed = true
        }
        let known = Set(records.map(\.proofFolder))
        // Rebuilt from `root` so the paths match the ones `begin` is given (enumeration may resolve /private).
        let folders = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { root.appendingPathComponent($0.lastPathComponent) }
        for folder in folders.sorted(by: { $0.path < $1.path }) where !known.contains(folder.path) {
            let log = folder.appendingPathComponent("\(folder.lastPathComponent)-log.txt")
            guard let text = try? String(contentsOf: log, encoding: .utf8), let scan = LogScan.scan(text) else { continue }
            let created = scan.created
                ?? (try? FileManager.default.attributesOfItem(atPath: log.path)[.creationDate] as? Date) ?? Date()
            records.append(ProofRecord(title: Storage.title(name: scan.docName, path: scan.docPath),
                                       documentPath: scan.docPath, proofFolder: folder.path, created: created,
                                       ended: scan.ended, status: .ended, words: scan.words, keys: scan.keys,
                                       flags: scan.flags))
            changed = true
        }
        if changed { save() }
    }

    public func record(_ id: String) -> ProofRecord? { records.first { $0.id == id } }

    /// A watch has started on this folder: the existing record (with its totals so far) or a new one.
    @discardableResult
    public func begin(title: String, documentPath: String, folder: URL, now: Date = Date()) -> ProofRecord {
        if let i = records.firstIndex(where: { $0.proofFolder == folder.path }) {
            records[i].status = .watching
            records[i].ended = nil
            records[i].title = title
            if !documentPath.isEmpty { records[i].documentPath = documentPath }
            return records[i]
        }
        let r = ProofRecord(title: title, documentPath: documentPath, proofFolder: folder.path, created: now, status: .watching)
        records.append(r)
        return r
    }

    public func update(_ id: String, words: Int?, keys: Int?, flags: Int) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        if let words { records[i].words = words }
        records[i].keys = keys
        records[i].flags = flags
    }

    public func end(_ id: String, at date: Date = Date()) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].status = .ended
        records[i].ended = date
    }

    public func setVerify(_ id: String, _ result: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].lastVerify = result
    }

    public func save() {
        guard let data = try? Self.encoder.encode(records) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Naming a new writing.
public enum NewWriting {
    public static func defaultTitle(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "Writing \(f.string(from: date))"
    }

    /// The title itself, else "title 2", "title 3"... : the first that `taken` says is free.
    public static func uniqueTitle(_ title: String, taken: (String) -> Bool) -> String {
        if !taken(title) { return title }
        var n = 2
        while taken("\(title) \(n)") { n += 1 }
        return "\(title) \(n)"
    }
}
