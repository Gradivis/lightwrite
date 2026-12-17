import LightWriteCore
import XCTest

final class WriteRingGlowTests: XCTestCase {
    func testDimWhileNothingIsWatched() {
        XCTAssertEqual(WriteRingGlow.brightness(watching: 0, keys: 9000, keysOn: true), WriteRingGlow.idle)
    }

    func testRisesWithKeysAndStaysUnderOne() {
        let none = WriteRingGlow.brightness(watching: 1, keys: 0, keysOn: true)
        let some = WriteRingGlow.brightness(watching: 1, keys: 800, keysOn: true)
        let lots = WriteRingGlow.brightness(watching: 2, keys: 50_000, keysOn: true)
        XCTAssertGreaterThan(none, WriteRingGlow.idle)
        XCTAssertGreaterThan(some, none)
        XCTAssertGreaterThan(lots, some)
        XCTAssertLessThanOrEqual(lots, 1)
    }

    func testSteadyWhenKeysAreOff() {
        XCTAssertEqual(WriteRingGlow.brightness(watching: 1, keys: 500, keysOn: false), WriteRingGlow.watchingWithoutKeys)
    }

    func testFlickerIsBriefAndRare() {
        let on = stride(from: 0.0, to: 34, by: 0.02).filter { WriteRingGlow.flickers(at: $0) }.count
        XCTAssertGreaterThan(on, 0)
        XCTAssertLessThan(Double(on) / 1700, 0.05)
    }
}
