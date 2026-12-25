import CryptoKit
import Foundation
import llama

/// "S1-mini" by "Superwhisper": a 0.6B model that only tidies transcripts.
/// Apache 2.0 with a naming clause, so it is always called exactly that.
public enum S1Mini {
    public static let displayName = "S1-mini by Superwhisper"
    static let fileName = "s1-mini-q4_k_m.gguf"
    static let byteCount: Int64 = 484_219_808
    static let sha256 = "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634"
    private static let repository = "https://huggingface.co/superwhisper/s1-mini-GGUF/resolve/34add00a48a2e5d24e5a4ee5405a99620a3a240c/"

    public static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sweetmac/Dictation/Models", isDirectory: true)
    }

    public static var modelURL: URL { directory.appendingPathComponent(fileName) }

    public static var isDownloaded: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: modelURL.path)[.size]) as? Int64
        return size == byteCount
    }

    /// The model was trained on exactly this wording; changing it garbles output.
    static let system = "You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the styling, structure, and context settings; clean the transcript to match those settings and output only the cleaned text."

    /// The control line a style maps to. S1-mini takes no free instructions.
    static func controlLine(for style: DictationStyle) -> String {
        let styling = switch style.id {
        case DictationStyle.veryCasual.id: "casual"
        case DictationStyle.message.id: "semi-casual"
        case DictationStyle.formal.id: "formal"
        default: "semi-formal"
        }
        let structure = style.id == DictationStyle.notes.id ? "lists" : "prose"
        let context = style.id == DictationStyle.email.id ? "email" : "general"
        return "[Styling: \(styling)] [Structure: \(structure)] [Context: \(context)]"
    }

    static func prompt(_ transcript: String, style: DictationStyle) -> String {
        // The assistant turn opens with an empty think block: thinking is off.
        "<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(controlLine(for: style))\n\(transcript)<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
    }

    /// Downloads the model and its licence, and checks the file before using it.
    public static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (remote, local) in [("LICENSE", "S1-mini-LICENSE"), ("NOTICE", "S1-mini-NOTICE")] {
            let (data, _) = try await URLSession.shared.data(from: URL(string: repository + remote)!)
            try data.write(to: directory.appendingPathComponent(local))
        }
        let partial = directory.appendingPathComponent(fileName + ".partial")
        try await fetch(URL(string: repository + fileName)!, to: partial, progress: progress)
        defer { try? FileManager.default.removeItem(at: partial) }
        guard try digest(of: partial) == sha256 else {
            throw DictationError("The S1-mini download was damaged. Try again.")
        }
        try? FileManager.default.removeItem(at: modelURL)
        try FileManager.default.moveItem(at: partial, to: modelURL)
    }

    private static func fetch(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let box = DownloadBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                    box.observation = nil
                    do {
                        if let error { throw error }
                        guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                            throw DictationError("S1-mini could not be downloaded.")
                        }
                        try? FileManager.default.removeItem(at: destination)
                        try FileManager.default.moveItem(at: location, to: destination)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                box.observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
                box.task = task
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    private final class DownloadBox: @unchecked Sendable {
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
    }

    static func digest(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Set from another thread to stop a generation.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// S1-mini running in llama.cpp, on the GPU.
public actor S1Refiner: TextRefiner {
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private let path: URL
    private var idle: Task<Void, Never>?
    private static let window: UInt32 = 1536
    /// The model is dropped after this long unused. Reloading takes a fraction
    /// of a second and starts as soon as the dictation key goes down.
    static let idleLimit: Duration = .seconds(180)

    private static let backend: Void = {
        llama_backend_init()
        llama_log_set({ _, _, _ in }, nil)
    }()

    public init(path: URL = S1Mini.modelURL) {
        self.path = path
    }

    private func load() throws -> (model: OpaquePointer, context: OpaquePointer) {
        if let model, let context { return (model, context) }
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw DictationError("Download \(S1Mini.displayName) in Dictation → Settings first.")
        }
        _ = Self.backend
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = 99
        guard let loaded = llama_model_load_from_file(path.path, modelParameters) else {
            throw DictationError("S1-mini could not be loaded.")
        }
        var contextParameters = llama_context_default_params()
        // Dictation is cleaned in short pieces; a small window saves hundreds
        // of megabytes.
        contextParameters.n_ctx = Self.window
        contextParameters.n_batch = 512
        contextParameters.n_ubatch = 128
        contextParameters.n_threads = 4
        contextParameters.n_threads_batch = 4
        guard let made = llama_init_from_model(loaded, contextParameters) else {
            llama_model_free(loaded)
            throw DictationError("Not enough memory for S1-mini.")
        }
        model = loaded
        context = made
        return (loaded, made)
    }

    public func prewarm(instructions: String, style: DictationStyle) async {
        // The first generation compiles the GPU kernels; do that ahead of time.
        defer { restartIdleClock() }
        guard model == nil, S1Mini.isDownloaded else { return }
        _ = try? generate(S1Mini.prompt("hello there", style: style), limit: 4, stop: StopFlag())
    }

    public func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
        let flag = StopFlag()
        defer { restartIdleClock() }
        return try await withTaskCancellationHandler {
            try generate(S1Mini.prompt(text, style: style), limit: min(1024, text.utf8.count + 64), stop: flag)
        } onCancel: {
            flag.set()
        }
    }

    public func edit(selection: String, instruction: String) async throws -> String {
        throw DictationError("S1-mini only cleans transcripts. Editing by voice uses Apple Intelligence or a cloud model.")
    }

    private func restartIdleClock() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: Self.idleLimit)
            if !Task.isCancelled { await self?.unload() }
        }
    }

    private func generate(_ prompt: String, limit: Int, stop: StopFlag) throws -> String {
        try Task.checkCancellation()
        let (model, context) = try load()
        try Task.checkCancellation()
        guard let vocabulary = llama_model_get_vocab(model) else { throw DictationError("S1-mini is unavailable.") }
        llama_memory_clear(llama_get_memory(context), true)

        let bytes = Int32(prompt.utf8.count)
        let needed = -llama_tokenize(vocabulary, prompt, bytes, nil, 0, true, true)
        guard needed > 0, needed < Int32(Self.window) * 3 / 5 else { throw DictationError("This dictation is too long for S1-mini.") }
        var tokens = [llama_token](repeating: 0, count: Int(needed))
        guard llama_tokenize(vocabulary, prompt, bytes, &tokens, needed, true, true) > 0 else {
            throw DictationError("S1-mini could not read the text.")
        }
        var offset = 0
        while offset < tokens.count {
            try Task.checkCancellation()
            let size = min(512, tokens.count - offset)
            let status = tokens.withUnsafeMutableBufferPointer {
                llama_decode(context, llama_batch_get_one($0.baseAddress! + offset, Int32(size)))
            }
            guard status == 0 else { throw DictationError("S1-mini failed.") }
            offset += size
        }

        // Greedy: the model was trained and measured without sampling.
        guard let sampler = llama_sampler_init_greedy() else { throw DictationError("S1-mini is unavailable.") }
        defer { llama_sampler_free(sampler) }
        var output = Data()
        for _ in 0..<min(limit, Int(Self.window) - tokens.count) {
            if stop.isSet { throw CancellationError() }
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocabulary, token) {
                return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var piece = [CChar](repeating: 0, count: 256)
            let length = llama_token_to_piece(vocabulary, token, &piece, Int32(piece.count), 0, false)
            if length > 0 { output.append(contentsOf: piece.prefix(Int(length)).map { UInt8(bitPattern: $0) }) }
            guard llama_decode(context, llama_batch_get_one(&token, 1)) == 0 else {
                throw DictationError("S1-mini failed.")
            }
        }
        throw DictationError("S1-mini did not finish.")
    }

    /// Frees the model before the process ends: llama.cpp aborts on exit while
    /// a model still holds GPU memory. Blocks briefly; call when quitting.
    public nonisolated func shutdown() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await self.unload()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 3)
    }

    public func unload() {
        idle?.cancel()
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        context = nil
        model = nil
    }
}
