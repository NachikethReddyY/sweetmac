@preconcurrency import AVFoundation
import CoreAudio
import Foundation

enum AudioConvert {
    /// Converts a whole buffer to another format.
    static func convert(_ input: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio + 1024)
        guard let converter = AVAudioConverter(from: input.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
        else { throw DictationError("Could not convert the audio.") }
        nonisolated(unsafe) var consumed = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let failure { throw failure }
        return output
    }

    /// Reads any audio file as 16 kHz mono samples. Up to one hour.
    static func readFile(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, Double(file.length) / file.processingFormat.sampleRate <= 3600,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        else { throw DictationError("Choose an audio file shorter than one hour.") }
        try file.read(into: buffer)
        let output = try convert(buffer, to: target)
        guard let channel = output.floatChannelData?[0] else { throw DictationError("Could not read the audio file.") }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

/// Records the microphone into memory as 16 kHz mono. Nothing is written to disk.
public protocol AudioRecording: AnyObject {
    /// `microphoneID` is a Core Audio unique ID, or empty for the macOS input.
    func start(microphoneID: String) throws
    /// Stops and returns everything recorded.
    func stop() -> [Float]
    /// Stops and throws the audio away.
    func abort()
    /// Loudness from 0 to 1, for the waveform.
    var level: Float { get }
    var seconds: Double { get }
    /// How long since sound last arrived; large when a device has gone quiet.
    var secondsSinceAudio: Double { get }
    /// How long to leave the microphone running after `stop`.
    func keepOpen(for seconds: TimeInterval)
    /// Turns the microphone off now.
    func close()
    /// The last few seconds of the recording in progress.
    func recent(seconds: Double) -> [Float]
    /// A stable range in the current take. No overlap with the next segment.
    func samples(in range: Range<Int>) -> [Float]?
}

public extension AudioRecording {
    func abort() { _ = stop() }
    var secondsSinceAudio: Double { 0 }
    func keepOpen(for seconds: TimeInterval) {}
    func close() {}
    func recent(seconds: Double) -> [Float] { [] }
    func samples(in range: Range<Int>) -> [Float]? { nil }
}

/// Reads one input device straight from Core Audio. It starts in a few tens of
/// milliseconds and works the same for built-in, USB and Bluetooth devices.
public final class DictationRecorder: AudioRecording, @unchecked Sendable {
    public static let maximumSamples = 16_000 * 60 * 10
    /// Sound from just before the press, kept while the mic is left open.
    private static let leadSamples = 16_000 * 3 / 10

    private struct Session {
        let device: AudioDeviceID
        let proc: AudioDeviceIOProcID
    }

    /// Core Audio delivers buffers here.
    private let io = DispatchQueue(label: "com.sweetmac.dictation.audio", qos: .userInteractive)
    private var session: Session?
    private var formatListener: AudioObjectPropertyListenerBlock?
    /// Touched only on `io`.
    private var resampler: Resampler?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var meter: Float = 0
    private var lastAudio: TimeInterval = 0
    /// False while the microphone is open between dictations.
    private var recording = false
    private var lead: [Float] = []
    private var linger: TimeInterval = 0
    private var closing: DispatchWorkItem?
    /// Whether the current recording began on an already open microphone.
    private var startedOpen = false

    public init() {}

    public var level: Float { lock.withLock { meter } }
    public var seconds: Double { lock.withLock { Double(samples.count) / 16_000 } }
    public var secondsSinceAudio: Double {
        lock.withLock { lastAudio == 0 ? 0 : ProcessInfo.processInfo.systemUptime - lastAudio }
    }

    public func keepOpen(for seconds: TimeInterval) {
        linger = max(0, seconds)
        if linger == 0, !lock.withLock({ recording }) { close() }
    }

    public func samples(in range: Range<Int>) -> [Float]? {
        lock.withLock {
            guard recording, range.lowerBound >= 0, range.upperBound <= samples.count else { return nil }
            return Array(samples[range])
        }
    }

    public func recent(seconds: Double) -> [Float] {
        lock.withLock { Array(samples.suffix(Int(seconds * 16_000))) }
    }

    public func start(microphoneID: String) throws {
        closing?.cancel()
        let chosen = microphoneID.isEmpty ? nil : AudioDevices.device(uniqueID: microphoneID)
        guard let device = chosen ?? AudioDevices.defaultInput else {
            close()
            throw DictationError("No usable microphone is connected.")
        }
        // Already open on this device: recording begins with no wait at all.
        if let session, session.device == device, lock.withLock({ !recording && !lead.isEmpty }) {
            lock.withLock {
                samples = lead
                lead = []
                recording = true
            }
            startedOpen = true
            return
        }
        close()
        startedOpen = false
        let first = try Resampler(device: device)
        io.sync { resampler = first }
        var proc: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcIDWithBlock(&proc, device, io) { [weak self] _, input, _, _, _ in
            self?.receive(input)
        }
        guard created == noErr, let proc else { throw DictationError("The microphone could not be opened.") }
        let started = AudioDeviceStart(device, proc)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(device, proc)
            throw DictationError("The microphone could not start (\(started)).")
        }
        session = Session(device: device, proc: proc)
        lock.withLock { recording = true }
        watchFormat(of: device)
    }

    /// A Bluetooth headset can change its sample rate once recording begins.
    private func watchFormat(of device: AudioDeviceID) {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Delivered on `io`.
            if let updated = try? Resampler(device: device) { self?.resampler = updated }
        }
        var property = AudioDevices.address(kAudioDevicePropertyStreamFormat, scope: kAudioDevicePropertyScopeInput)
        AudioObjectAddPropertyListenerBlock(device, &property, io, block)
        formatListener = block
        // It may already have changed while starting.
        io.async { [weak self] in
            if let current = try? Resampler(device: device), current.rate != self?.resampler?.rate { self?.resampler = current }
        }
    }

    private func receive(_ input: UnsafePointer<AudioBufferList>) {
        guard let resampler, let converted = resampler.convert(input), !converted.isEmpty else { return }
        var sum: Float = 0
        for value in converted { sum += value * value }
        let loudness = Self.meterLevel(rms: (sum / Float(converted.count)).squareRoot())
        lock.withLock {
            if recording {
                samples.append(contentsOf: converted.prefix(max(0, Self.maximumSamples - samples.count)))
                meter = loudness
            } else {
                // Nothing but a rolling fraction of a second is held.
                lead = Array((lead + converted).suffix(Self.leadSamples))
            }
            lastAudio = ProcessInfo.processInfo.systemUptime
        }
    }

    /// Maps -50 dB...-10 dB onto 0...1.
    static func meterLevel(rms: Float) -> Float {
        guard rms > 0, rms.isFinite else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 40))
    }

    public func stop() -> [Float] {
        let result = takeRecording()
        if linger > 0, session != nil { closeAfterLinger() } else { close() }
        return result
    }

    /// A tap that turned out not to be a dictation does not open the
    /// microphone for longer, unless it was open already.
    public func abort() {
        _ = takeRecording()
        if startedOpen, linger > 0 { closeAfterLinger() } else { close() }
    }

    private func takeRecording() -> [Float] {
        // Lets a buffer already on its way finish first.
        io.sync {}
        return lock.withLock {
            let result = recording ? samples : []
            samples = []
            meter = 0
            recording = false
            lead = []
            return result
        }
    }

    private func closeAfterLinger() {
        closing?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close() }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + linger, execute: work)
    }

    public func close() {
        closing?.cancel()
        closing = nil
        if let session {
            if let formatListener {
                var property = AudioDevices.address(kAudioDevicePropertyStreamFormat, scope: kAudioDevicePropertyScopeInput)
                AudioObjectRemovePropertyListenerBlock(session.device, &property, io, formatListener)
            }
            AudioDeviceStop(session.device, session.proc)
            AudioDeviceDestroyIOProcID(session.device, session.proc)
            self.session = nil
            formatListener = nil
        }
        io.sync { resampler = nil }
        lock.withLock {
            samples = []
            lead = []
            recording = false
            meter = 0
            lastAudio = 0
        }
    }
}

/// Turns a device's buffers into 16 kHz mono.
final class Resampler {
    let rate: Double
    private let source: AVAudioFormat
    private let target: AVAudioFormat
    private let converter: AVAudioConverter

    convenience init(device: AudioDeviceID) throws {
        var stream = AudioStreamBasicDescription()
        guard AudioDevices.read(device, kAudioDevicePropertyStreamFormat, into: &stream, scope: kAudioDevicePropertyScopeInput),
              stream.mSampleRate > 0, stream.mFormatFlags & kAudioFormatFlagIsFloat != 0, stream.mBitsPerChannel == 32
        else { throw DictationError("This microphone's audio format is not supported.") }
        try self.init(sampleRate: stream.mSampleRate)
    }

    init(sampleRate: Double) throws {
        rate = sampleRate
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target)
        else { throw DictationError("This microphone's audio could not be converted.") }
        self.source = source
        self.target = target
        self.converter = converter
    }

    /// Averages the channels of the first stream, then resamples.
    func convert(_ list: UnsafePointer<AudioBufferList>) -> [Float]? {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first, let data = first.mData else { return nil }
        let channels = max(1, Int(first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        guard frames > 0,
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
              let mono = input.floatChannelData?[0]
        else { return nil }
        let raw = data.assumingMemoryBound(to: Float.self)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels { sum += raw[frame * channels + channel] }
            mono[frame] = sum / Float(channels)
        }
        input.frameLength = AVAudioFrameCount(frames)
        let capacity = AVAudioFrameCount(Double(frames) * 16_000 / rate + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let pending = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return pending
        }
        guard failure == nil, let channel = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
