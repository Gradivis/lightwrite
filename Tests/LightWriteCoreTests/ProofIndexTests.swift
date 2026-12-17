import Foundation
import XCTest
@testable import LightWriteCore

final class ProofIndexTests: XCTestCase {
    private var dir: URL!
    private var root: URL { dir.appendingPathComponent("LightWrite-Logs") }
    private var indexURL: URL { root.appendingPathComponent("index.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightwrite-index-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Writes a real log through the Watcher: two sessions, the second with a paste.
    private func makeLog(title: String, docPath: String, endSecond: Bool = true) {
        let paths = Storage.folder(root: root, title: title)
        try? FileManager.default.createDirectory(at: paths.folder, withIntermediateDirectories: true)
        func watcher() -> Watcher {
            Watcher(logURL: paths.log, historyURL: paths.history, interval: 20, jump: 40, docName: "\(title).pages",
                    docFile: docPath, keysLabel: "pages-only", clock: { "2026-12-16T10:00:20+00:00" },
                    snapStamp: { "20261216-100020" }, uptime: { 0 })
        }
        let a = watcher()
        a.poll(.text(""), keys: 0)
        a.poll(.text("one two three"), keys: 18)
        a.summary(reason: "test")
        let b = watcher()
        b.poll(.text("one two three"), keys: 0)
        b.poll(.text("one two three " + Array(repeating: "w", count: 60).joined(separator: " ")), keys: 4)
        if endSecond { b.summary(reason: "test") }
    }

    func testScanReadsStartPollsAndSummaries() throws {
        makeLog(title: "Essay", docPath: "/Users/someone/Docs/Essay.pages")
        let text = try String(contentsOf: Storage.folder(root: root, title: "Essay").log, encoding: .utf8)
        let s = try XCTUnwrap(LogScan.scan(text))
        XCTAssertEqual(s.docName, "Essay.pages")
        XCTAssertEqual(s.docPath, "/Users/someone/Docs/Essay.pages")
        XCTAssertEqual(s.words, 63)
        XCTAssertEqual(s.keys, 22)
        XCTAssertEqual(s.flags, 1)
        XCTAssertEqual(s.created, ISO8601DateFormatter().date(from: "2026-12-16T10:00:20Z"))
        XCTAssertNotNil(s.ended)
    }

    func testScanOfUnfinishedSessionHasNoEnd() throws {
        makeLog(title: "Draft", docPath: "unsaved", endSecond: false)
        let text = try String(contentsOf: Storage.folder(root: root, title: "Draft").log, encoding: .utf8)
        let s = try XCTUnwrap(LogScan.scan(text))
        XCTAssertNil(s.ended)
        XCTAssertEqual(s.docPath, "")
        XCTAssertEqual(s.keys, 18)
        XCTAssertNil(LogScan.scan("no start here | 0000000000000000\n"))
    }

    func testFirstLaunchBuildsIndexFromExistingFolders() throws {
        makeLog(title: "Essay", docPath: "/Users/someone/Docs/Essay.pages")
        makeLog(title: "Draft", docPath: "unsaved", endSecond: false)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("not-a-log"), withIntermediateDirectories: true)
        let index = ProofIndex(url: indexURL, root: root)
        XCTAssertEqual(index.records.map(\.title).sorted(), ["Draft", "Essay"])
        let essay = try XCTUnwrap(index.records.first { $0.title == "Essay" })
        XCTAssertEqual(essay.status, .ended)
        XCTAssertEqual(essay.words, 63)
        XCTAssertEqual(essay.keys, 22)
        XCTAssertEqual(essay.flags, 1)
        XCTAssertNil(essay.lastVerify)
        XCTAssertEqual(essay.logURL.path, Storage.folder(root: root, title: "Essay").log.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: indexURL.path))
        XCTAssertEqual(ProofIndex(url: indexURL, root: root).records, index.records)
    }

    func testRecordLifecycleRoundTripsAndRelaunchEndsWatches() throws {
        let index = ProofIndex(url: indexURL, root: root)
        let folder = root.appendingPathComponent("Writing 2026-12-16")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let r = index.begin(title: "Writing 2026-12-16", documentPath: "/Docs/Writing 2026-12-16.pages", folder: folder, now: now)
        XCTAssertEqual(r.status, .watching)
        XCTAssertEqual(r.created, now)
        index.update(r.id, words: 120, keys: ProofRecord.total(base: r.keys, session: 700), flags: 1)
        index.update(r.id, words: nil, keys: 710, flags: 1)
        index.setVerify(r.id, ProofRecord.verifyText(nil))
        index.save()

        let reloaded = ProofIndex(url: indexURL, root: root)
        let back = try XCTUnwrap(reloaded.record(r.id))
        XCTAssertEqual(back.status, .ended, "a watch never survives a relaunch")
        XCTAssertEqual(back.words, 120)
        XCTAssertEqual(back.keys, 710)
        XCTAssertEqual(back.lastVerify, "OK")

        let again = reloaded.begin(title: "Writing 2026-12-16", documentPath: "", folder: folder)
        XCTAssertEqual(again.keys, 710)
        XCTAssertEqual(again.documentPath, "/Docs/Writing 2026-12-16.pages", "an unsaved rewatch keeps the saved path")
        XCTAssertEqual(reloaded.records.count, 1)
        reloaded.end(r.id, at: now)
        XCTAssertEqual(reloaded.record(r.id)?.status, .ended)
        XCTAssertEqual(reloaded.record(r.id)?.ended, now)
        reloaded.setVerify(r.id, ProofRecord.verifyText(7))
        XCTAssertEqual(reloaded.record(r.id)?.lastVerify, "BROKEN line 7")
    }

    func testTotals() {
        XCTAssertNil(ProofRecord.total(base: nil, session: nil))
        XCTAssertEqual(ProofRecord.total(base: nil, session: 5), 5)
        XCTAssertEqual(ProofRecord.total(base: 10, session: nil), 10)
        XCTAssertEqual(ProofRecord.total(base: 10, session: 5), 15)
    }

    func testDefaultTitleAndUniqueNames() {
        var c = DateComponents()
        c.year = 2026; c.month = 3; c.day = 4; c.hour = 12
        XCTAssertEqual(NewWriting.defaultTitle(Calendar.current.date(from: c)!), "Writing 2026-03-04")
        XCTAssertEqual(NewWriting.uniqueTitle("Essay") { _ in false }, "Essay")
        let taken: Set = ["Essay", "Essay 2", "Essay 3"]
        XCTAssertEqual(NewWriting.uniqueTitle("Essay") { taken.contains($0) }, "Essay 4")
    }

    func testShortPath() {
        let home = "/Users/x"
        XCTAssertEqual(ProofRecord.shortPath("/Users/x/Library/Mobile Documents/com~apple~CloudDocs/AI/a.pages", home: home),
                       "iCloud Drive/AI/a.pages")
        XCTAssertEqual(ProofRecord.shortPath("/Users/x/Desktop/a.pages", home: home), "~/Desktop/a.pages")
        XCTAssertEqual(ProofRecord.shortPath("/Volumes/a.pages", home: home), "/Volumes/a.pages")
    }
}
