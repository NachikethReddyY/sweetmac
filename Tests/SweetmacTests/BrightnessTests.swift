import XCTest

@testable import Sweetmac

final class BrightnessTests: XCTestCase {
  func testOnlyDisplaysWithRealHeadroomAreSupported() {
    XCTAssertFalse(BrightnessRules.supports(potential: 1))
    // An ordinary Mac display, such as a MacBook Air's.
    XCTAssertFalse(BrightnessRules.supports(potential: 2))
    XCTAssertTrue(BrightnessRules.supports(potential: 5))
    XCTAssertTrue(BrightnessRules.supports(potential: 16))
  }

  func testTheMultiplierStaysWithinTheHeadroom() {
    // No headroom yet: just enough to ask for it.
    XCTAssertEqual(BrightnessRules.multiplier(headroom: 1), BrightnessRules.asking)
    XCTAssertFalse(BrightnessRules.open(headroom: 1))
    XCTAssertEqual(BrightnessRules.multiplier(headroom: 1.3), 1.3)
    XCTAssertTrue(BrightnessRules.open(headroom: 1.3))
    XCTAssertEqual(BrightnessRules.multiplier(headroom: 3.2), BrightnessRules.most)
    XCTAssertEqual(BrightnessRules.multiplier(headroom: 16), BrightnessRules.most)
  }

  func testStopsOnALowBatteryOnly() {
    XCTAssertTrue(BrightnessRules.tooLow(pluggedIn: false, battery: 20))
    XCTAssertFalse(BrightnessRules.tooLow(pluggedIn: false, battery: 21))
    XCTAssertFalse(BrightnessRules.tooLow(pluggedIn: true, battery: 5))
  }

  /// Draws plain white into a cover that is never put on screen.
  @MainActor func testACoverDrawsAndLetsClicksThrough() throws {
    let cover = try XCTUnwrap(BrightnessCover())
    XCTAssertTrue(cover.draw(1))
    XCTAssertFalse(cover.window.isVisible)
    XCTAssertTrue(cover.window.ignoresMouseEvents)
    XCTAssertFalse(cover.window.canBecomeKey)
    cover.close()
  }

  /// Never turns it on, so the real screen is left alone.
  @MainActor func testTheSwitchShowsOnlyWhereItWorksAndStartsOff() {
    let brightness = ExtraBrightness.shared
    print("supported here:", brightness.supported)
    XCTAssertFalse(brightness.on)
    XCTAssertEqual(MacSwitches.shared.available.contains(.bright), brightness.supported)
    // Switches is off in the tests, so asking does nothing.
    brightness.start()
    XCTAssertFalse(brightness.on)
  }
}
