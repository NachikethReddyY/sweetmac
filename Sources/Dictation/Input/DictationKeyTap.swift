import ApplicationServices
import CoreGraphics
import Foundation

/// A key event reduced to what dictation needs.
public enum DictationKeyEvent: Equatable, Sendable {
    case modifier(keyCode: UInt16, flags: UInt64)
    case key(keyCode: UInt16, isRepeat: Bool = false)
    case keyUp(keyCode: UInt16)
    /// The system switched the tap off; key state may have been missed.
    case interrupted
}

/// Converts a `CGEvent` timestamp to seconds of system uptime.
enum KeyEventTime {
    /// Timestamps are documented only as "roughly nanoseconds", and some come in
    /// Mach ticks, so the reading closer to now is used. A value near neither
    /// (zero on made-up events) falls back to now.
    static func seconds(
        _ timestamp: UInt64,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        secondsPerTick: Double = machSecondsPerTick
    ) -> TimeInterval {
        let readings = [Double(timestamp) / 1e9, Double(timestamp) * secondsPerTick]
        let best = readings.min { abs($0 - now) < abs($1 - now) } ?? now
        return abs(best - now) < 10 ? best : now
    }

    static let machSecondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(max(info.denom, 1)) / 1e9
    }()
}

@MainActor
public protocol DictationKeyTapping: AnyObject {
    /// `handler` gets the event and when the key moved, in seconds of system
    /// uptime. It returns true to swallow the event.
    func start(handler: @escaping @MainActor (DictationKeyEvent, TimeInterval) -> Bool) -> Bool
    func stop()
}

/// A `CGEventTap` on modifier and key events. Needs Accessibility.
@MainActor
public final class DictationKeyTap: DictationKeyTapping {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var handler: (@MainActor (DictationKeyEvent, TimeInterval) -> Bool)?

    public init() {}

    isolated deinit { stop() }

    public func start(handler: @escaping @MainActor (DictationKeyEvent, TimeInterval) -> Bool) -> Bool {
        stop()
        guard AXIsProcessTrusted() else { return false }
        self.handler = handler
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info, event.getIntegerValueField(.eventSourceUserData) != SyntheticEvent.marker else {
                    return Unmanaged.passUnretained(event)
                }
                let owner = Unmanaged<DictationKeyTap>.fromOpaque(info).takeUnretainedValue()
                let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
                let flags = event.flags.rawValue
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                // When the key moved, not when we got round to it: starting the
                // microphone can hold the main thread long enough to make a
                // quick tap look like a hold.
                let time = KeyEventTime.seconds(event.timestamp)
                // The tap's source is on the main run loop.
                let swallow = MainActor.assumeIsolated {
                    owner.receive(type: type, keyCode: keyCode, flags: flags, isRepeat: isRepeat, time: time)
                }
                return swallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            self.handler = nil
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func receive(type: CGEventType, keyCode: UInt16, flags: UInt64, isRepeat: Bool, time: TimeInterval) -> Bool {
        guard let handler else { return false }
        switch type {
        case .flagsChanged:
            // Modifier changes are never swallowed: other apps must stay in step.
            _ = handler(.modifier(keyCode: keyCode, flags: flags), time)
            return false
        case .keyDown:
            return handler(.key(keyCode: keyCode, isRepeat: isRepeat), time)
        case .keyUp:
            return handler(.keyUp(keyCode: keyCode), time)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            _ = handler(.interrupted, ProcessInfo.processInfo.systemUptime)
            return false
        default:
            return false
        }
    }

    public func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        handler = nil
    }
}
