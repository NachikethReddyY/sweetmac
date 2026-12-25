import AppKit

/// macOS has no public way to set a screen's brightness. This asks the system's own framework,
/// and is nil if that has gone or changed.
struct ScreenBrightness {
  private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
  private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
  private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
  private let get: Get
  private let set: Set
  private let canChange: CanChange

  static let shared: ScreenBrightness? = {
    guard
      let framework = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
      let get = dlsym(framework, "DisplayServicesGetBrightness"),
      let set = dlsym(framework, "DisplayServicesSetBrightness"),
      let canChange = dlsym(framework, "DisplayServicesCanChangeBrightness")
    else { return nil }
    return ScreenBrightness(
      get: unsafeBitCast(get, to: Get.self), set: unsafeBitCast(set, to: Set.self),
      canChange: unsafeBitCast(canChange, to: CanChange.self))
  }()

  /// Nil for a display whose brightness can't be read or changed, as with many external ones.
  func level(_ display: CGDirectDisplayID) -> Float? {
    var value: Float = 0
    guard canChange(display), get(display, &value) == 0, value.isFinite else { return nil }
    return min(1, max(0, value))
  }

  func set(_ level: Float, on display: CGDirectDisplayID) -> Bool {
    set(display, min(1, max(0, level))) == 0
  }
}
