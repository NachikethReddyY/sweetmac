import AppKit
import CoreAudio
import Foundation
import OSLog

@MainActor
public protocol MediaPausing: AnyObject {
    func pause()
    func resume()
}

/// Pauses what is playing while you dictate, and resumes only what it paused.
///
/// Music and Spotify are asked directly, which needs the Automation permission.
/// Anything else, such as a video in a browser, gets the system's pause command;
/// it is resumed only if that app then stopped making sound.
@MainActor
public final class SystemMediaPauser: MediaPausing {
    private static let log = Logger(subsystem: "com.nachikethreddyy.sweetmac", category: "Dictation")
    private static let players = ["com.apple.Music": "Music", "com.spotify.client": "Spotify"]

    private var pausedPlayers: Task<[String], Never>?
    private var pausedProcesses: Set<pid_t> = []

    public init() {}

    public func pause() {
        guard pausedPlayers == nil, pausedProcesses.isEmpty else { return }
        let running = NSWorkspace.shared.runningApplications
        let names = running.compactMap { Self.players[$0.bundleIdentifier ?? ""] }
        let playerPIDs = Set(running.filter { Self.players[$0.bundleIdentifier ?? ""] != nil }.map(\.processIdentifier))
        pausedPlayers = Task.detached {
            names.filter { Self.script("""
                tell application "\($0)"
                    if player state is playing then
                        pause
                        return "paused"
                    end if
                end tell
                """) == "paused" }
        }
        let others = Self.playingProcesses().subtracting(playerPIDs)
        if !others.isEmpty, Self.send(.pause) { pausedProcesses = others }
    }

    public func resume() {
        let players = pausedPlayers
        pausedPlayers = nil
        let processes = pausedProcesses
        pausedProcesses = []
        Task {
            for name in await players?.value ?? [] {
                await Task.detached { _ = Self.script("tell application \"\(name)\" to play") }.value
            }
            guard !processes.isEmpty else { return }
            // Play is sent only once the paused app has gone quiet; otherwise
            // the pause did nothing, and "play" could start something else.
            for attempt in 0..<2 {
                if processes.isDisjoint(with: Self.playingProcesses()) {
                    _ = Self.send(.play)
                    return
                }
                if attempt == 0 { try? await Task.sleep(for: .seconds(2.5)) }
            }
            Self.log.notice("media was not resumed: it never stopped")
        }
    }

    private nonisolated static func script(_ source: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return "" }
        process.waitUntilExit()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum Command: UInt32 {
        case play = 0
        case pause = 1
    }

    /// The same commands as the media keys, sent to whatever is Now Playing.
    private static func send(_ command: Command) -> Bool {
        typealias Send = @convention(c) (UInt32, CFDictionary?) -> Bool
        guard let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
              let symbol = dlsym(framework, "MRMediaRemoteSendCommand")
        else { return false }
        return unsafeBitCast(symbol, to: Send.self)(command.rawValue, nil)
    }

    /// Other processes currently sending sound to an output.
    static func playingProcesses() -> Set<pid_t> {
        var property = AudioDevices.address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &objects) == noErr else { return [] }
        var result: Set<pid_t> = []
        for object in objects {
            var playing: UInt32 = 0
            var pid: pid_t = 0
            if AudioDevices.read(object, kAudioProcessPropertyIsRunningOutput, into: &playing), playing != 0,
               AudioDevices.read(object, kAudioProcessPropertyPID, into: &pid), pid != getpid() {
                result.insert(pid)
            }
        }
        return result
    }
}
