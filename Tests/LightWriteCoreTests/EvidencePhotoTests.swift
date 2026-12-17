import Foundation
import XCTest
@testable import LightWriteCore

/// A camera that hands back whatever it was given: no real camera in tests.
private final class FakeCamera: PhotoCapturing {
    let result: CaptureResult
    private(set) var calls = 0
    init(_ result: CaptureResult) { self.result = result }
    func capture(_ done: @escaping (CaptureResult) -> Void) {
        calls += 1
        done(result)
    }
}

/// Deterministic generator (SplitMix64), so the gap bounds are tested on many fixed draws.
private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class EvidencePhotoTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightwrite-photo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var logURL: URL { dir.appendingPathComponent("Essay-log.txt") }

    private func watcher() -> Watcher {
        Watcher(logURL: logURL, historyURL: dir.appendingPathComponent("Essay-history"), interval: 20, jump: 40,
                docName: "Essay.pages", docFile: "/Users/someone/Documents/Essay.pages", keysLabel: "pages-only",
                clock: { "2026-12-17T10:00:00+00:00" }, snapStamp: { "20261217-100000" }, uptime: { 0 })
    }

    private func logText() throws -> String { try String(contentsOf: logURL, encoding: .utf8) }

    func testGapsStayBetweenFiveAndFifteenMinutes() {
        var rng = SeededRNG(state: 42)
        let gaps = (0..<5000).map { _ in PhotoSchedule.gap(using: &rng) }
        XCTAssertGreaterThanOrEqual(gaps.min()!, 300)
        XCTAssertLessThanOrEqual(gaps.max()!, 900)
        // Uniform: both ends of the range get used.
        XCTAssertLessThan(gaps.min()!, 320)
        XCTAssertGreaterThan(gaps.max()!, 880)
        var again = SeededRNG(state: 42)
        XCTAssertEqual(PhotoSchedule.gap(using: &again), gaps[0], "the generator is injected, so draws repeat")
    }

    func testTypingGate() {
        XCTAssertTrue(PhotoSchedule.typing(watching: 1, keysOn: true, lastKey: 100, now: 130))
        XCTAssertFalse(PhotoSchedule.typing(watching: 0, keysOn: true, lastKey: 100, now: 130), "not watching")
        XCTAssertFalse(PhotoSchedule.typing(watching: 1, keysOn: false, lastKey: 100, now: 130), "keys not counted")
        XCTAssertFalse(PhotoSchedule.typing(watching: 1, keysOn: true, lastKey: nil, now: 130), "no key yet")
        XCTAssertFalse(PhotoSchedule.typing(watching: 1, keysOn: true, lastKey: 100, now: 161), "stopped typing")
    }

    func testPhotoIsDueOnlyAfterTheGapAndOnlyWhileTyping() {
        var s = PhotoSchedule()
        XCTAssertFalse(s.shouldCapture(now: 10_000, typing: true), "never armed")
        s.arm(now: 1000, gap: 300)
        XCTAssertFalse(s.shouldCapture(now: 1299, typing: true))
        XCTAssertTrue(s.shouldCapture(now: 1300, typing: true))
        XCTAssertFalse(s.shouldCapture(now: 5000, typing: false), "due but idle: wait for the next key")
        s.disarm()
        XCTAssertFalse(s.shouldCapture(now: 5000, typing: true))
    }

    func testPhotoLineJoinsTheChainWithTheFileHash() throws {
        let w = watcher()
        w.poll(.text("one two"), keys: 12)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0x01, 0x02, 0x03])
        let camera = FakeCamera(.jpeg(jpeg, camera: "FaceTime HD Camera"))
        camera.capture { w.photo($0, keys: 12) }
        w.poll(.text("one two three"), keys: 6)
        w.summary(reason: "test")

        let text = try logText()
        XCTAssertNil(Chain.verify(text: text))
        let line = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.contains("| PHOTO |") })
        XCTAssertTrue(line.hasPrefix("2026-12-17T10:00:00+00:00 | PHOTO | file=photos/0001-20261217-100000.jpg | sha256=\(PhotoLog.sha256(jpeg)) | camera=FaceTime HD Camera | keys=12 | "))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("photos/0001-20261217-100000.jpg")), jpeg)
        XCTAssertEqual(PhotoCheck.check(logText: text, folder: dir), PhotoCheck(checked: 1))
        XCTAssertTrue(PhotoCheck.check(logText: text, folder: dir).ok)
        // The log's own scan is unchanged by photo lines.
        XCTAssertEqual(LogScan.scan(text)?.words, 3)
    }

    func testSkippedPhotoIsLoggedAndChained() throws {
        let w = watcher()
        FakeCamera(.skipped(reason: "no camera available", camera: "Desk | Cam")).capture { w.photo($0, keys: nil) }
        let text = try logText()
        XCTAssertNil(Chain.verify(text: text))
        XCTAssertTrue(text.contains("| PHOTO-SKIPPED | reason=no camera available | camera=Desk / Cam | keys=n/a | "))
        XCTAssertNil(PhotoCheck.check(logText: text, folder: dir).summary, "no photo lines, nothing to check")
    }

    func testVerifyFailsOnAChangedOrMissingPhoto() throws {
        let w = watcher()
        w.photo(.jpeg(Data([1, 2, 3]), camera: "Cam"), keys: 1)
        w.photo(.jpeg(Data([4, 5, 6]), camera: "Cam"), keys: 2)
        let text = try logText()
        let photos = dir.appendingPathComponent("photos")
        try Data([9, 9, 9]).write(to: photos.appendingPathComponent("0001-20261217-100000.jpg"))
        try FileManager.default.removeItem(at: photos.appendingPathComponent("0002-20261217-100000.jpg"))

        let check = PhotoCheck.check(logText: text, folder: dir)
        XCTAssertFalse(check.ok)
        XCTAssertEqual(check.changed, ["photos/0001-20261217-100000.jpg"])
        XCTAssertEqual(check.missing, ["photos/0002-20261217-100000.jpg"])
        XCTAssertNil(Chain.verify(text: text), "the log itself is intact; only the photos are wrong")
        XCTAssertEqual(ProofRecord.verifyText(nil, photos: check), "BROKEN photo photos/0001-20261217-100000.jpg")
        XCTAssertEqual(ProofRecord.verifyText(4, photos: check), "BROKEN line 4")
    }

    func testSwappingAPhotoHashInTheLogBreaksTheChain() throws {
        let w = watcher()
        w.photo(.jpeg(Data([1, 2, 3]), camera: "Cam"), keys: 1)
        w.summary(reason: "test")
        let text = try logText()
        let forged = text.replacingOccurrences(of: PhotoLog.sha256(Data([1, 2, 3])), with: PhotoLog.sha256(Data([7, 7, 7])))
        XCTAssertEqual(Chain.verify(text: forged), 2)
    }

    func testExportLeavesPhotosOutUnlessTicked() throws {
        let w = watcher()
        w.poll(.text("hello"), keys: 5)
        w.photo(.jpeg(Data([1, 2, 3]), camera: "Cam"), keys: 5)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("lightwrite-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dest) }

        let without = try ProofExport.export(proofFolder: dir, to: dest, includePhotos: false)
        XCTAssertEqual(without.lastPathComponent, "\(dir.lastPathComponent) proof")
        XCTAssertFalse(FileManager.default.fileExists(atPath: without.appendingPathComponent("photos").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: without.appendingPathComponent("Essay-history").path))
        let exportedLog = try String(contentsOf: without.appendingPathComponent("Essay-log.txt"), encoding: .utf8)
        XCTAssertTrue(exportedLog.contains("sha256="), "the hashes are always in the log")
        let check = PhotoCheck.check(logText: exportedLog, folder: without)
        XCTAssertTrue(check.notIncluded)
        XCTAssertFalse(check.ok)
        XCTAssertEqual(ProofRecord.verifyText(nil, photos: check), "OK (photos not included)")

        let with = try ProofExport.export(proofFolder: dir, to: dest, includePhotos: true)
        XCTAssertEqual(with.lastPathComponent, "\(dir.lastPathComponent) proof 2")
        XCTAssertTrue(PhotoCheck.check(logText: exportedLog, folder: with).ok)
    }
}
