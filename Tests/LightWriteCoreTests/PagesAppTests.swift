import XCTest
@testable import LightWriteCore

final class PagesAppTests: XCTestCase {
    let new = PagesApp.creatorStudio
    let old = PagesApp.iWork

    func testRunningBeatsInstalled() {
        XCTAssertEqual(PagesApp.resolve(running: [old], installed: [new, old]), old)
    }

    func testBothRunningPrefersCreatorStudio() {
        XCTAssertEqual(PagesApp.resolve(running: [old, new], installed: [new, old]), new)
    }

    func testNothingRunningPrefersInstalledCreatorStudio() {
        XCTAssertEqual(PagesApp.resolve(running: [], installed: [old, new]), new)
    }

    func testFallsBackToOldPages() {
        XCTAssertEqual(PagesApp.resolve(running: [], installed: [old]), old)
    }

    func testOtherAppsIgnored() {
        XCTAssertNil(PagesApp.resolve(running: ["com.apple.Numbers"], installed: ["com.apple.Keynote"]))
    }
}
