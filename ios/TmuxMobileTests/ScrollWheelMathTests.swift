import XCTest
@testable import TmuxMobile

final class ScrollWheelMathTests: XCTestCase {

    func testVelocityTierSlow() {
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 0), .slow)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 50), .slow)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 80), .slow)
    }

    func testVelocityTierMedium() {
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 80.1), .medium)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 150), .medium)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 200), .medium)
    }

    func testVelocityTierFast() {
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 200.1), .fast)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 500), .fast)
        XCTAssertEqual(ScrollWheelMath.velocityTier(absVelocity: 10_000), .fast)
    }

    func testLinesPerPointPerTier() {
        XCTAssertEqual(ScrollWheelMath.linesPerPoint(for: .slow), 1.0 / 20.0, accuracy: 1e-9)
        XCTAssertEqual(ScrollWheelMath.linesPerPoint(for: .medium), 1.0 / 12.0, accuracy: 1e-9)
        XCTAssertEqual(ScrollWheelMath.linesPerPoint(for: .fast), 1.0 / 6.0, accuracy: 1e-9)
    }

    func testLinesForDeltaSlow() {
        let lines = ScrollWheelMath.lines(forFingerDelta: 100, velocity: 50)
        XCTAssertEqual(lines, 5.0, accuracy: 1e-6)
    }

    func testLinesForDeltaFast() {
        let lines = ScrollWheelMath.lines(forFingerDelta: 100, velocity: 500)
        XCTAssertEqual(lines, 100.0 / 6.0, accuracy: 1e-6)
    }

    func testInertiaDecayMonotonic() {
        let v0 = 500.0
        let v1 = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: 0.1)
        let v2 = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: 0.5)
        let v3 = ScrollWheelMath.inertiaVelocity(initial: v0, elapsed: 1.0)
        XCTAssertGreaterThan(v0, v1)
        XCTAssertGreaterThan(v1, v2)
        XCTAssertGreaterThan(v2, v3)
    }

    func testInertiaDecayApproachesZero() {
        let v = ScrollWheelMath.inertiaVelocity(initial: 500, elapsed: 1.4)
        XCTAssertLessThan(abs(v), 5.0)
    }

    func testInertiaCapsAtMax() {
        let v = ScrollWheelMath.inertiaVelocity(initial: 10_000, elapsed: 0)
        XCTAssertLessThanOrEqual(abs(v), 240.0 + 1e-6)
    }
}
