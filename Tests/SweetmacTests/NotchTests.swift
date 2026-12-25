import XCTest

@testable import Sweetmac

final class NotchTests: XCTestCase {
  func testPlayerNotifications() {
    let playing = NotchPlayer.music.track(from: ["Name": "Song", "Artist": "Band", "Player State": "Playing"])
    XCTAssertEqual(playing, Track(player: .music, title: "Song", artist: "Band", playing: true))
    XCTAssertEqual(NotchPlayer.spotify.track(from: ["Name": "Song", "Player State": "Paused"])?.playing, false)
    XCTAssertNil(NotchPlayer.music.track(from: ["Name": "Song", "Player State": "Stopped"]))
    XCTAssertNil(NotchPlayer.music.track(from: [:]))
  }

  func testOnlyNotablePowerChangesInterrupt() {
    let battery = PowerState(percent: 21, pluggedIn: false)
    XCTAssertTrue(PowerState(percent: 20, pluggedIn: false).notable(after: battery))
    XCTAssertFalse(PowerState(percent: 19, pluggedIn: false).notable(after: .init(percent: 20, pluggedIn: false)))
    XCTAssertTrue(PowerState(percent: 21, pluggedIn: true).notable(after: battery))
    XCTAssertFalse(PowerState(percent: 81, pluggedIn: true).notable(after: .init(percent: 80, pluggedIn: true)))
  }
}
