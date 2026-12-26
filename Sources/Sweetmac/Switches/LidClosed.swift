import AppKit

/// How long after the display goes off macOS starts asking for the password.
enum LockDelay: Equatable {
  case never, immediately, after(Int)

  /// Reads what `sysadminctl -screenLock status` says.
  static func parse(_ text: String) -> LockDelay? {
    if text.contains("screenLock is off") { return .never }
    if text.contains("screenLock delay is immediate") { return .immediately }
    guard let found = text.range(of: #"screenLock delay is \d+"#, options: .regularExpression),
      let seconds = Int(text[found].split(separator: " ").last!)
    else { return nil }
    return .after(seconds)
  }

  /// Nil when nothing will lock it.
  var warning: String? {
    let when: String
    switch self {
    case .never: return nil
    case .immediately: when = "as soon as"
    case .after(let seconds): when = seconds < 120 ? "\(seconds) seconds after" : "\(seconds / 60) minutes after"
    }
    return "macOS locks \(when) the display turns off, and closing the lid turns it off. To stay unlocked, set “Require password after screen saver begins or display is turned off” to Never."
  }

  static let settings = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")!
}

/// What keeping awake needs from this Mac, so tests can stand in for it.
struct AwakeSystem {
  var power: () -> (pluggedIn: Bool, battery: Int)
  var now: () -> Date
  /// Whether `pmset` has sleep switched off altogether.
  var sleepDisabled: () -> Bool
  /// Runs a shell script as an administrator, after macOS has asked. False if it wasn't run.
  var admin: (_ script: String, _ prompt: String, _ done: @escaping @MainActor (Bool) -> Void) -> Void
  var later: (_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void
  /// Holds a file for as long as sleep should stay off.
  var flags: URL

  static let live = AwakeSystem(
    power: { MainActor.assumeIsolated { KeepAwake.power() } },
    now: { Date() },
    sleepDisabled: { LidClosed.disabled(in: run("/usr/bin/pmset", ["-g"])) },
    admin: { script, prompt, done in
      let source = LidClosed.appleScript(script, prompt: prompt)
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ran = (try? process.run()) != nil
        if ran { process.waitUntilExit() }
        let ok = ran && process.terminationStatus == 0
        DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } }
      }
    },
    later: { seconds, work in
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
    },
    flags: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: "Sweetmac/LidClosed", directoryHint: .isDirectory))

  static func run(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
  }

  static func lockDelay() -> LockDelay? { LockDelay.parse(run("/usr/sbin/sysadminctl", ["-screenLock", "status"])) }
}

/// The commands behind staying awake with the lid closed.
enum LidClosed {
  static let prompt =
    "Sweetmac will stop this Mac sleeping, even with the lid closed, until you turn it off. A closed, busy Mac can get hot and drain its battery: keep it in the open, not in a bag."
  static let restorePrompt = "Sleep is still switched off on this Mac. Sweetmac will switch it back on."

  static func disabled(in settings: String) -> Bool {
    settings.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
  }

  static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  static func restore(pmset: String = "/usr/bin/pmset") -> String { "\(quoted(pmset)) -a disablesleep 0" }

  /// Switches sleep off and leaves a watcher behind, still as administrator, so that switching it
  /// back on needs no second password. It does so once the flag is deleted or the app is gone,
  /// which covers quitting and crashing, and when the Mac shuts down.
  static func script(flag: URL, app: Int32, pmset: String = "/usr/bin/pmset", every seconds: Double = 2) -> String {
    let file = quoted(flag.path)
    let folder = quoted(flag.deletingLastPathComponent().path)
    let on = restore(pmset: pmset)
    // A newer session's flag means sleep is its to restore.
    return """
      \(quoted(pmset)) -a disablesleep 1 || exit 1
      ( trap \(quoted("\(on); exit")) HUP INT TERM
      while [ -e \(file) ] && kill -0 \(app) 2>/dev/null; do sleep \(seconds); done
      rm -f \(file)
      [ -n "$(ls -A \(folder) 2>/dev/null)" ] || \(on) ) </dev/null >/dev/null 2>&1 &
      """
  }

  static func appleScript(_ script: String, prompt: String) -> String {
    func literal(_ text: String) -> String {
      "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    return "do shell script \(literal(script)) with prompt \(literal(prompt)) with administrator privileges"
  }
}
