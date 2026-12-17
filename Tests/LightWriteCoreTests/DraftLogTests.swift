import Foundation
import XCTest
@testable import LightWriteCore

/// Written by pageswatch.py's own Watcher (fake text and keys, fixed clock), copied verbatim.
private let pythonLog = """
2026-12-16T10:00:20+00:00 | START | doc=Essay.pages | path=/Users/someone/Documents/Essay.pages | interval=20s | keys=pages-only | 4e39938589f3af76
2026-12-16T10:00:20+00:00 | words=0 | chars=0 | delta=+0 | keys=0 | BASELINE | 85967b683e31f73f
2026-12-16T10:00:20+00:00 | words=3 | chars=13 | delta=+3 | keys=18 | - | 8a415ebb0965e83f
2026-12-16T10:00:20+00:00 | words=63 | chars=313 | delta=+60 | keys=4 | PASTE-SIZED JUMP | 4b066a5d1ee48fac
2026-12-16T10:00:20+00:00 | words=4 | chars=20 | delta=-59 | keys=0 | TEXT-CHANGED-NO-KEYS | 8b5d75ed4e1ebf6c
SUMMARY | stopped=document closed or Pages quit | 980346dad1c65e7a
SUMMARY | start=2026-12-16T10:00:20+00:00 | end=2026-12-16T10:00:20+00:00 | 248818114f99807a
SUMMARY | elapsed=0s | active=40s (intervals with keystrokes x interval) | b7cfe50e0ac1ece3
SUMMARY | keystrokes=22 | snapshots=4 | flags=2 | c93058d230d8bf2d
SUMMARY | log_folder=/tmp/claude-501/lwfix | 029cfbf78754e0e7
SUMMARY | final_hash=8b5d75ed4e1ebf6c | 571aa53cd872bd22

"""

final class DraftLogTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightwrite-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var logURL: URL { dir.appendingPathComponent("Essay-log.txt") }
    private var historyURL: URL { dir.appendingPathComponent("Essay-history") }

    /// Each uptime reading is one interval (20 s) later than the last, as when every read came from the timer.
    private func watcher(keys: Bool = true, jump: Int = 40, step: TimeInterval = 20,
                         uptime: (() -> TimeInterval)? = nil) -> Watcher {
        var now = -step
        return Watcher(logURL: logURL, historyURL: historyURL, interval: 20, jump: jump, docName: "Essay.pages",
                       docFile: "/Users/someone/Documents/Essay.pages", keysLabel: keys ? "pages-only" : nil,
                       clock: { "2026-12-16T10:00:20+00:00" }, snapStamp: { "20261216-100020" },
                       uptime: uptime ?? { now += step; return now })
    }

    private func lines() throws -> [String] {
        try String(contentsOf: logURL, encoding: .utf8).components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    func testPythonLogVerifies() {
        XCTAssertNil(Chain.verify(text: pythonLog))
    }

    func testPythonLogTamperIsFound() {
        XCTAssertEqual(Chain.verify(text: pythonLog.replacingOccurrences(of: "keys=18", with: "keys=81")), 3)
    }

    func testSameRunWritesTheSameBytesAsPython() throws {
        // pageswatch.py's run: the two reads with keys fell in different intervals, and the clock read for
        // elapsed was back at the start (elapsed=0s), as the fixture was written with a frozen clock.
        var readings: [TimeInterval] = [0, 20, 40, 0]
        let w = watcher(uptime: { readings.removeFirst() })
        let paste = Array(repeating: "word", count: 60).joined(separator: " ")
        let reads: [(ReadResult, Int)] = [(.text(""), 0), (.text("one two three"), 18), (.text("one two three " + paste), 4),
                                          (.text("one two three edited"), 0), (.gone, 0)]
        for (r, k) in reads where !w.poll(r, keys: k) { break }
        w.summary(reason: "document closed or Pages quit")
        let expected = pythonLog.components(separatedBy: "\n").filter { !$0.isEmpty }
        let got = try lines()
        XCTAssertEqual(Array(got.prefix(9)), Array(expected.prefix(9)))
        XCTAssertEqual(got.last.map { Chain.split($0).body }, "SUMMARY | final_hash=8b5d75ed4e1ebf6c")
        XCTAssertNil(Chain.verify(text: try String(contentsOf: logURL, encoding: .utf8)))
    }

    func testFlagsSnapshotsPollFailedAndSummary() throws {
        let w = watcher()
        let paste = Array(repeating: "word", count: 200).joined(separator: " ")
        let reads: [(ReadResult, Int)] = [(.text(""), 0), (.text("one two three"), 60), (.text("one two three"), 0),
                                          (.text("one two three " + paste), 5), (.text("one two three edited"), 0),
                                          (.failed, 3), (.gone, 0)]
        for (r, k) in reads where !w.poll(r, keys: k) { break }
        w.summary(reason: "test")
        let l = try lines()
        XCTAssertTrue(l[1].contains("BASELINE"))
        XCTAssertTrue(l[2].contains("delta=+3 | keys=60 | -"))
        XCTAssertTrue(l[4].contains("PASTE-SIZED JUMP"))
        XCTAssertTrue(l[5].contains("TEXT-CHANGED-NO-KEYS"))
        XCTAssertTrue(l[6].contains("words=- | chars=- | delta=- | keys=3 | POLL-FAILED"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: historyURL.path).count, 4)
        let summary = l.filter { $0.hasPrefix("SUMMARY") }.joined(separator: "\n")
        XCTAssertTrue(summary.contains("keystrokes=68 | snapshots=4 | flags=3"))
        XCTAssertTrue(summary.contains("active=60s"))
        XCTAssertEqual(w.lastFlag, "POLL-FAILED")
        XCTAssertNil(Chain.verify(text: try String(contentsOf: logURL, encoding: .utf8)))
    }

    func testKeysOffNeverFlags() throws {
        let w = watcher(keys: false)
        w.poll(.text("a"), keys: nil)
        w.poll(.text(Array(repeating: "x", count: 500).joined(separator: " ")), keys: nil)
        w.summary(reason: "test")
        let text = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(text.contains("| keys=off |"))
        XCTAssertTrue(text.contains("keys=n/a | -"))
        XCTAssertTrue(text.contains("keystrokes=n/a"))
        XCTAssertNil(w.lastFlag)
    }

    func testFastTypingIsNotAPaste() {
        XCTAssertEqual(Watcher.flags(delta: 50, keys: 300, changed: true, jump: 40), [])
        XCTAssertEqual(Watcher.flags(delta: 50, keys: 100, changed: true, jump: 40), ["PASTE-SIZED JUMP"])
        XCTAssertEqual(Watcher.flags(delta: 41, keys: 0, changed: true, jump: 40), ["PASTE-SIZED JUMP", "TEXT-CHANGED-NO-KEYS"])
        XCTAssertEqual(Watcher.flags(delta: -30, keys: 0, changed: true, jump: 40), ["TEXT-CHANGED-NO-KEYS"])
        XCTAssertEqual(Watcher.flags(delta: 99, keys: nil, changed: true, jump: 40), [])
    }

    func testWordAndCharCountsMatchPython() {
        XCTAssertEqual(Watcher.wordCount("  one\ttwo\nthree\u{00A0}four  "), 4)
        XCTAssertEqual(Watcher.wordCount(""), 0)
    }

    func testRewatchContinuesChainAndSnapshotNumbers() throws {
        let a = watcher()
        a.poll(.text("a"), keys: 0)
        a.summary(reason: "test")
        let b = watcher()
        b.poll(.text("a b"), keys: 1)
        b.summary(reason: "test")
        XCTAssertNil(Chain.verify(text: try String(contentsOf: logURL, encoding: .utf8)))
        XCTAssertEqual(try lines().filter { $0.contains("| START |") }.count, 2)
        let snaps = try FileManager.default.contentsOfDirectory(atPath: historyURL.path).sorted()
        XCTAssertEqual(snaps, ["0001-20261216-100020.txt", "0002-20261216-100020.txt"])
    }

    func testNoteIsChained() throws {
        let w = watcher()
        w.note("pointer file not written beside document: denied")
        XCTAssertTrue(try lines()[1].contains("| NOTE | pointer file not written"))
        XCTAssertNil(Chain.verify(text: try String(contentsOf: logURL, encoding: .utf8)))
    }

    func testSafeNameTitleAndFolder() {
        XCTAssertEqual(Storage.safeName("A/B\\C:D"), "A_B_C_D")
        XCTAssertEqual(Storage.safeName("  ..hidden "), "hidden")
        XCTAssertEqual(Storage.safeName("/"), "_")
        XCTAssertEqual(Storage.safeName(""), "Untitled")
        XCTAssertEqual(Storage.title(name: "Essay.pages", path: "/Docs/My Essay.pages/"), "My Essay")
        XCTAssertEqual(Storage.title(name: "Untitled 2", path: ""), "Untitled 2")
        let f = Storage.folder(root: URL(fileURLWithPath: "/root"), title: "My/Essay")
        XCTAssertEqual(f.folder.path, "/root/My_Essay")
        XCTAssertEqual(f.log.path, "/root/My_Essay/My_Essay-log.txt")
        XCTAssertEqual(f.history.path, "/root/My_Essay/My_Essay-history")
        XCTAssertTrue(Storage.defaultRoot.path.hasSuffix("/LightWrite-Logs"))
    }

    func testPointerWrittenOnceAndFailureReported() throws {
        let doc = dir.appendingPathComponent("Essay.pages").path
        let pointer = dir.appendingPathComponent("Essay-lightwrite.txt")
        let logs = URL(fileURLWithPath: "/logs/Essay")
        XCTAssertNil(Storage.writePointer(docFile: doc, title: "Essay", folder: logs))
        let old = Date(timeIntervalSince1970: 0)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: pointer.path)
        XCTAssertNil(Storage.writePointer(docFile: doc, title: "Essay", folder: logs))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: pointer.path)[.modificationDate] as? Date, old)
        XCTAssertNil(Storage.writePointer(docFile: doc, title: "Essay", folder: URL(fileURLWithPath: "/other/Essay")))
        XCTAssertTrue(try String(contentsOf: pointer, encoding: .utf8).contains("/other/Essay"))
        XCTAssertNotNil(Storage.writePointer(docFile: "/nonexistent-lightwrite-dir/X.pages", title: "X", folder: logs))
    }

    func testKeysAfterLastReadAreLoggedAsFinalUnread() throws {
        let w = watcher()
        w.poll(.text("one two"), keys: 10)
        XCTAssertFalse(w.poll(.gone, keys: 7))
        w.summary(reason: "document closed or Pages quit")
        let l = try lines()
        XCTAssertEqual(Chain.split(l[2]).body, "2026-12-16T10:00:20+00:00 | words=- | chars=- | delta=- | keys=7 | FINAL-UNREAD")
        XCTAssertTrue(l.contains { $0.contains("keystrokes=17 | snapshots=1 | flags=0") })
        let text = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertNil(Chain.verify(text: text))
        XCTAssertEqual(Chain.verify(text: text.replacingOccurrences(of: "keys=7 |", with: "keys=0 |")), 3)
    }

    func testNoFinalUnreadLineWithoutKeys() throws {
        let w = watcher()
        w.poll(.text("one"), keys: 3)
        w.poll(.gone, keys: 0)
        let off = watcher(keys: false)
        off.poll(.gone, keys: nil)
        XCTAssertFalse(try String(contentsOf: logURL, encoding: .utf8).contains("FINAL-UNREAD"))
    }

    func testActiveCountsIntervalsNotReads() throws {
        let w = watcher(step: 4)
        for _ in 0..<10 { w.poll(.text("a"), keys: 5) }
        w.summary(reason: "test")
        // Ten reads 4 s apart with keys span 0 to 40 s: three 20 s intervals.
        XCTAssertTrue(try lines().contains { $0.contains("active=60s (intervals with keystrokes x interval)") })
        XCTAssertEqual(w.stats.active, 3)
    }
}

final class PollSchedulerTests: XCTestCase {
    func testNothingDueWithoutKeysOrRequests() {
        XCTAssertNil(PollScheduler().delay(now: 100))
    }

    func testDebounceIsReArmedOnEveryKey() {
        var s = PollScheduler()
        s.key(at: 10, command: false)
        XCTAssertEqual(s.delay(now: 10), 1.5)
        s.key(at: 11, command: false)
        XCTAssertEqual(s.delay(now: 11), 1.5)
        XCTAssertEqual(s.delay(now: 12.5), 0)
    }

    func testContinuousTypingIsReadAtLeastEveryFiveSeconds() {
        var s = PollScheduler()
        var t = 10.0
        while t < 14.5 {
            s.key(at: t, command: false)
            t += 0.2
        }
        XCTAssertEqual(s.delay(now: 14.5)!, 0.5, accuracy: 1e-9)
        XCTAssertTrue(s.begin())
        s.finish()
        s.key(at: 15.2, command: false)
        XCTAssertEqual(s.delay(now: 15.2), 1.5)
    }

    func testCommandChordAndRequestAreImmediate() {
        var s = PollScheduler()
        s.key(at: 10, command: true)
        XCTAssertEqual(s.delay(now: 10), 0)
        XCTAssertTrue(s.begin())
        s.finish()
        XCTAssertNil(s.delay(now: 10))
        s.request()
        XCTAssertEqual(s.delay(now: 10), 0)
    }

    func testOneReadAtATimeAndRequestsWaitForTheNext() {
        var s = PollScheduler()
        XCTAssertTrue(s.begin())
        s.key(at: 10, command: true)
        XCTAssertNil(s.delay(now: 10))
        XCTAssertFalse(s.begin())
        XCTAssertTrue(s.running)
        s.finish()
        XCTAssertEqual(s.delay(now: 10), 0)
        XCTAssertTrue(s.begin())
        XCTAssertFalse(s.begin())
        s.finish()
        // The refused begin above asked for one more read, and only one.
        XCTAssertEqual(s.delay(now: 11), 0)
        XCTAssertTrue(s.begin())
        s.finish()
        XCTAssertNil(s.delay(now: 11))
    }

    func testKeysDuringAReadAreDueAfterIt() {
        var s = PollScheduler()
        XCTAssertTrue(s.begin())
        s.key(at: 20, command: false)
        s.finish()
        XCTAssertEqual(s.delay(now: 20.5), 1.0)
    }
}
