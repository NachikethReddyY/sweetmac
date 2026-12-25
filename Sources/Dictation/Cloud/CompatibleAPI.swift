import CryptoKit
import Foundation
import Security

extension CloudEndpoint {
    var isLoopback: Bool {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: base)?.host else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }
}

/// Requests for any provider that speaks the OpenAI API: Groq, OpenAI,
/// OpenRouter, or a server on this Mac such as Ollama or LM Studio.
public enum CompatibleAPI {
    /// HTTPS only, except a loopback address for a local server.
    public static func endpoint(_ config: CloudEndpoint, path: String) throws -> URL {
        let base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base), let host = url.host,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
        else {
            throw DictationError("Enter an HTTPS API address, or an HTTP address on this Mac.")
        }
        guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DictationError("Enter the provider's model name.")
        }
        return url.appendingPathComponent(path)
    }

    private static func post(_ config: CloudEndpoint, key: String, path: String) throws -> URLRequest {
        var request = URLRequest(url: try endpoint(config, path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    public static func transcriptionRequest(
        _ config: CloudEndpoint, key: String, samples: [Float], language: String, vocabulary: [String]
    ) throws -> URLRequest {
        var request = try post(config, key: key, path: "audio/transcriptions")
        let boundary = "Sweetmac-" + UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func append(_ text: String) { body.append(contentsOf: text.utf8) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        field("model", config.model)
        field("response_format", "json")
        // Whisper takes a two-letter code, not "en-IN".
        let code = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        if !code.isEmpty { field("language", code) }
        if !vocabulary.isEmpty { field("prompt", vocabulary.prefix(80).joined(separator: ", ")) }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
        body.append(wav(samples))
        append("\r\n--\(boundary)--\r\n")
        request.httpBody = body
        return request
    }

    public static func chatRequest(
        _ config: CloudEndpoint, key: String, system: String,
        examples: [(String, String)], user: String
    ) throws -> URLRequest {
        var request = try post(config, key: key, path: "chat/completions")
        // Local servers may load the model before sending the first byte.
        if config.isLoopback { request.timeoutInterval = CloudSession.localCleanupTimeout }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var messages = [["role": "system", "content": system]]
        for (input, output) in examples {
            messages.append(["role": "user", "content": input])
            messages.append(["role": "assistant", "content": output])
        }
        messages.append(["role": "user", "content": user])
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": config.model, "messages": messages, "stream": false,
        ])
        return request
    }

    /// 16 kHz mono 16-bit PCM.
    public static func wav(_ samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        let size = UInt32(samples.count * 2)
        func put<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        put(size + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(16000)); put(UInt32(32000))
        put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: "data".utf8)
        put(size)
        for sample in samples {
            put(Int16(max(-1, min(1, sample.isFinite ? sample : 0)) * 32767))
        }
        return data
    }

    public static func decodeTranscription(_ data: Data) throws -> String {
        struct Response: Decodable { let text: String }
        return try JSONDecoder().decode(Response.self, from: data).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func decodeChat(_ data: Data) throws -> String {
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message
                let finish_reason: String?
            }
            let choices: [Choice]
        }
        guard let choice = try JSONDecoder().decode(Response.self, from: data).choices.first,
              choice.finish_reason != "length",
              let text = choice.message.content, !text.isEmpty
        else { throw DictationError("The provider returned an incomplete answer.") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Redirects are refused, so a key is never forwarded to another address.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public struct CloudSession: Sendable {
    private let session: URLSession

    // Use the system's full resource lifetime for both waits on loopback chat.
    static let localCleanupTimeout = URLSessionConfiguration.ephemeral.timeoutIntervalForResource

    public init(localCleanup: Bool = false) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = localCleanup ? Self.localCleanupTimeout : 60
        config.timeoutIntervalForResource = localCleanup ? Self.localCleanupTimeout : 120
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DictationError("The provider sent an invalid response.") }
        guard (200..<300).contains(http.statusCode) else {
            let why = switch http.statusCode {
            case 401, 403: "Check the API key and model access."
            case 404, 405: "Check the address and model name."
            case 413: "The recording is too large for this provider."
            case 429: "The provider's rate or usage limit was reached."
            case 300..<400: "Redirects are not followed. Enter the provider's direct address."
            default: "The provider could not complete the request."
            }
            throw DictationError("Cloud request failed (\(http.statusCode)). \(why)")
        }
        return data
    }
}

/// API keys, one per provider address, in the login Keychain.
public enum APIKeychain {
    private static let service = "com.sweetmac.dictation.providers"

    private static func query(_ baseURL: String) -> [String: Any] {
        let normal = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let account = SHA256.hash(data: Data(normal.utf8)).map { String(format: "%02x", $0) }.joined()
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public static func save(_ key: String, for baseURL: String) throws {
        let base = query(baseURL)
        if key.isEmpty {
            SecItemDelete(base as CFDictionary)
            return
        }
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: Data(key.utf8)] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = base
            insert[kSecValueData as String] = Data(key.utf8)
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(insert as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DictationError("The Keychain could not save the key (\(status)).") }
    }

    /// Empty when no key is saved.
    public static func read(for baseURL: String) throws -> String {
        var lookup = query(baseURL)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data else {
            throw DictationError("Unlock the Keychain to use this provider.")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Cleanup through an OpenAI-compatible chat endpoint.
public struct CloudRefiner: TextRefiner {
    private let endpoint: CloudEndpoint
    private let session: CloudSession

    public init(endpoint: CloudEndpoint) {
        self.endpoint = endpoint
        session = CloudSession(localCleanup: endpoint.isLoopback)
    }

    public func prewarm(instructions: String, style: DictationStyle) async {}

    private func chat(system: String, examples: [(String, String)], user: String) async throws -> String {
        let key = try APIKeychain.read(for: endpoint.baseURL)
        let request = try CompatibleAPI.chatRequest(endpoint, key: key, system: system, examples: examples, user: user)
        return try CompatibleAPI.decodeChat(try await session.send(request))
    }

    public func refine(_ text: String, instructions: String, style: DictationStyle) async throws -> String {
        try await chat(
            system: instructions,
            examples: CleanupPrompt.examples.map { (CleanupPrompt.userMessage($0.spoken), $0.written) },
            user: CleanupPrompt.userMessage(text)
        )
    }

    public func edit(selection: String, instruction: String) async throws -> String {
        try await chat(
            system: CleanupPrompt.editInstructions, examples: [],
            user: CleanupPrompt.editMessage(selection: selection, instruction: instruction)
        )
    }
}
