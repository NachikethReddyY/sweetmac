import XCTest

@testable import Sweetmac

final class CleaningTests: XCTestCase {
  func testHoldsBackTypingButReleasesKeysAlreadyDown() {
    var lock = KeyLock()
    XCTAssertFalse(lock.swallows(.keyUp, key: 36))
    XCTAssertTrue(lock.swallows(.keyDown, key: 0))
    XCTAssertTrue(lock.swallows(.keyUp, key: 0))
    XCTAssertTrue(lock.swallows(.flagsChanged, key: 55))
    XCTAssertTrue(lock.swallows(CGEventType(rawValue: KeyLock.systemDefined)!, key: 0))
    XCTAssertFalse(lock.swallows(.leftMouseDown, key: 0))
  }
}
