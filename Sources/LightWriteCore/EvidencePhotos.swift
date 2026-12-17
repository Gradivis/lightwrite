import CryptoKit
import Foundation

/// When the next camera evidence photo is due: a random gap, uniform between 5 and 15 minutes, counted from the
/// first key after the feature is on (or after the last photo). A due photo is taken only while typing, so after
/// a pause it comes with the next key. Times are plain seconds (system uptime in the app).
public struct PhotoSchedule {
    public static let gapRange: ClosedRange<TimeInterval> = 300...900
    /// A key within this many seconds counts as "typing".
    public static let typingWindow: TimeInterval = 60

    public private(set) var dueAt: TimeInterval?

    public init() {}

    public static func gap<G: RandomNumberGenerator>(using rng: inout G) -> TimeInterval {
        .random(in: gapRange, using: &rng)
    }

    /// Watching at least one document, counting keys, and a key pressed within `typingWindow`.
    public static func typing(watching: Int, keysOn: Bool, lastKey: TimeInterval?, now: TimeInterval) -> Bool {
        guard watching > 0, keysOn, let lastKey else { return false }
        return now - lastKey <= typingWindow
    }

    public mutating func arm(now: TimeInterval, gap: TimeInterval) { dueAt = now + gap }
    public mutating func disarm() { dueAt = nil }

    public func shouldCapture(now: TimeInterval, typing: Bool) -> Bool {
        guard typing, let dueAt else { return false }
        return now >= dueAt
    }
}

/// What the camera gave: a JPEG, or the reason there is none (logged so a gap in the photos is explained).
public enum CaptureResult: Equatable {
    case jpeg(Data, camera: String)
    case skipped(reason: String, camera: String)
}

/// The camera, behind a protocol so tests never touch a real one. `done` is called exactly once.
public protocol PhotoCapturing: AnyObject {
    func capture(_ done: @escaping (CaptureResult) -> Void)
}

public enum PhotoLog {
    public static let folderName = "photos"

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A camera name can hold anything; the log's field separator and line breaks cannot.
    static func clean(_ name: String) -> String {
        name.replacingOccurrences(of: "|", with: "/").components(separatedBy: .newlines).joined(separator: " ")
    }
}

extension Watcher {
    /// Saves the photo beside the log (`photos/NNNN-stamp.jpg`) and chains a PHOTO line holding its SHA-256, so a
    /// deleted or swapped photo no longer matches the log. A skipped photo gets a PHOTO-SKIPPED line instead.
    /// `keys` is this session's key count at that moment (nil when key counting is off).
    public func photo(_ result: CaptureResult, keys: Int?) {
        let keysText = keys.map(String.init) ?? "n/a"
        switch result {
        case .skipped(let reason, let camera):
            log.write("\(clock()) | PHOTO-SKIPPED | reason=\(PhotoLog.clean(reason)) | camera=\(PhotoLog.clean(camera)) | keys=\(keysText)")
        case .jpeg(let data, let camera):
            let folder = log.url.deletingLastPathComponent().appendingPathComponent(PhotoLog.folderName)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let count = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0.hasSuffix(".jpg") }.count
            let name = String(format: "%04d-%@.jpg", count + 1, snapStamp())
            do {
                try data.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
            } catch {
                log.write("\(clock()) | PHOTO-SKIPPED | reason=photo not saved: \(PhotoLog.clean(error.localizedDescription)) | camera=\(PhotoLog.clean(camera)) | keys=\(keysText)")
                return
            }
            log.write("\(clock()) | PHOTO | file=\(PhotoLog.folderName)/\(name) | sha256=\(PhotoLog.sha256(data)) | camera=\(PhotoLog.clean(camera)) | keys=\(keysText)")
        }
    }
}

/// Checks every PHOTO line of a log against the file it names, relative to the log's folder.
public struct PhotoCheck: Equatable {
    public var checked = 0
    public var missing: [String] = []
    public var changed: [String] = []
    /// No `photos/` folder at all, as in a proof exported without photos: the hashes are there, the files are not.
    public var notIncluded = false

    public var ok: Bool { missing.isEmpty && changed.isEmpty && !notIncluded }

    public static func check(logText: String, folder: URL) -> PhotoCheck {
        var result = PhotoCheck()
        let photos = folder.appendingPathComponent(PhotoLog.folderName)
        var hashes: [(file: String, sha: String)] = []
        for line in logText.components(separatedBy: "\n") where !line.isEmpty {
            let parts = Chain.split(line).body.components(separatedBy: " | ")
            guard parts.count > 1, parts[1] == "PHOTO" else { continue }
            func value(_ key: String) -> String? {
                parts.first(where: { $0.hasPrefix(key + "=") }).map { String($0.dropFirst(key.count + 1)) }
            }
            if let file = value("file"), let sha = value("sha256") { hashes.append((file, sha)) }
        }
        guard !hashes.isEmpty else { return result }
        guard FileManager.default.fileExists(atPath: photos.path) else {
            result.notIncluded = true
            result.missing = hashes.map(\.file)
            return result
        }
        for (file, sha) in hashes {
            result.checked += 1
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else {
                result.missing.append(file)
                continue
            }
            if PhotoLog.sha256(data) != sha { result.changed.append(file) }
        }
        return result
    }

    /// One line for people: nil when the log has no photos.
    public var summary: String? {
        if checked == 0 && !notIncluded { return nil }
        if notIncluded { return "Photos not included: \(missing.count) photo hashes in the log, no photo files beside it." }
        if ok { return "Photos: all \(checked) match their hashes." }
        var parts: [String] = []
        if !changed.isEmpty { parts.append("changed: \(changed.joined(separator: ", "))") }
        if !missing.isEmpty { parts.append("missing: \(missing.joined(separator: ", "))") }
        return "Photos do not match the log. " + parts.joined(separator: "; ")
    }
}

/// Copies a proof folder (log, snapshots, photos) to `destination/<name> proof`, leaving out the photos unless asked.
/// The photo hashes stay in the log either way.
public enum ProofExport {
    @discardableResult
    public static func export(proofFolder: URL, to destination: URL, includePhotos: Bool) throws -> URL {
        let fm = FileManager.default
        let base = "\(proofFolder.lastPathComponent) proof"
        let name = NewWriting.uniqueTitle(base) { fm.fileExists(atPath: destination.appendingPathComponent($0).path) }
        let out = destination.appendingPathComponent(name)
        try fm.createDirectory(at: out, withIntermediateDirectories: false)
        for item in try fm.contentsOfDirectory(atPath: proofFolder.path) {
            if item == PhotoLog.folderName && !includePhotos { continue }
            try fm.copyItem(at: proofFolder.appendingPathComponent(item), to: out.appendingPathComponent(item))
        }
        return out
    }
}
