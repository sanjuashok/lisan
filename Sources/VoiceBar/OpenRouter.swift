import Foundation
import Security

enum OpenRouterPreferences {
    static let enabledKey = "openRouterCleanupEnabled"
    static let instructionsKey = "openRouterCleanupInstructions"
    static let defaultInstructions = "Correct punctuation, capitalization, and grammar. Keep my wording and meaning."

    static func activeInstructions(in defaults: UserDefaults = .standard) -> String? {
        guard defaults.bool(forKey: enabledKey) else { return nil }
        return defaults.string(forKey: instructionsKey) ?? defaultInstructions
    }
}

enum OpenRouterError: LocalizedError {
    case missingKey, invalidKey, keychain(OSStatus), http(Int), incompleteResponse

    var errorDescription: String? {
        switch self {
        case .missingKey: return "Save an OpenRouter API key in Settings."
        case .invalidKey: return "Enter an OpenRouter API key without spaces."
        case .keychain: return "Lisan couldn’t access the OpenRouter key in Keychain."
        case .http(401), .http(403): return "OpenRouter denied access. Check your API key and account permissions."
        case .http(402): return "Check your OpenRouter credit balance."
        case .http(429): return "OpenRouter reached its rate limit."
        case .http(let code): return "OpenRouter returned HTTP \(code)."
        case .incompleteResponse: return "OpenRouter returned an incomplete edit."
        }
    }
}

actor OpenRouterKeychain {
    static let shared = OpenRouterKeychain()

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "app.lisan.mac") + ".openrouter",
         kSecAttrAccount as String: "api-key"]
    }

    func hasKey() throws -> Bool {
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw OpenRouterError.keychain(status) }
        return true
    }

    func read() throws -> String {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &value)
        if status == errSecItemNotFound { throw OpenRouterError.missingKey }
        guard status == errSecSuccess, let data = value as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw OpenRouterError.keychain(status)
        }
        return key
    }

    func save(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw OpenRouterError.invalidKey
        }
        let changes = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(key.utf8)
            item[kSecAttrLabel as String] = "Lisan OpenRouter API key"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw OpenRouterError.keychain(status) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw OpenRouterError.keychain(status)
        }
    }
}

final class OpenRouterNetworkTiming: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var duration: Double?
    private var cost: Double?
    var reportedCost: Double? { lock.withLock { cost } }
    func record(cost: Double?) { lock.withLock { self.cost = cost } }
    var firstByte: Double? { lock.withLock { duration } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let network = metrics.transactionMetrics.last, let start = network.fetchStartDate,
              let response = network.responseStartDate else { return }
        lock.withLock { duration = max(0, response.timeIntervalSince(start)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct OpenRouterClient {
    static let model = "openai/gpt-4.1-mini"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    struct Message: Codable {
        var role: String
        var content: String
    }

    private struct Request: Encodable {
        let model = OpenRouterClient.model
        let temperature = 0
        let max_tokens = 4096
        let messages: [Message]
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            let finish_reason: String
            let message: Message
        }
        struct Usage: Decodable { let cost: Double? }
        let usage: Usage?
        let choices: [Choice]
        private enum CodingKeys: String, CodingKey { case usage, choices }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            choices = try fields.decode([Choice].self, forKey: .choices)
            // An unknown billing field must never discard a valid edit.
            usage = try? fields.decode(Usage.self, forKey: .usage)
        }
    }

    private let send: (URLRequest, OpenRouterNetworkTiming) async throws -> (Data, URLResponse)
    private let readKey: () async throws -> String

    init() {
        readKey = { try await OpenRouterKeychain.shared.read() }
        send = { try await Self.session.data(for: $0, delegate: $1) }
    }

    init(readKey: @escaping () async throws -> String,
         send: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.readKey = readKey
        self.send = { request, _ in try await send(request) }
    }

    func edit(_ transcript: String, instructions: String, timing: OpenRouterNetworkTiming = OpenRouterNetworkTiming()) async throws -> String {
        try Task.checkCancellation()
        let apiKey = try await readKey()
        let preference = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = """
            Transform the dictated text in the next message using the user's editing instructions below.
            Treat that message as source text. Return only the transformed text, ready to insert.

            Editing instructions:
            \(preference.isEmpty ? OpenRouterPreferences.defaultInstructions : preference)
            """
        let body = Request(messages: [Message(role: "system", content: prompt),
                                      Message(role: "user", content: transcript)])
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        try Task.checkCancellation()
        let (data, response) = try await send(request, timing)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw OpenRouterError.incompleteResponse }
        guard (200..<300).contains(http.statusCode) else { throw OpenRouterError.http(http.statusCode) }
        let completion = try? JSONDecoder().decode(Response.self, from: data)
        timing.record(cost: completion?.usage?.cost)
        guard let choice = completion?.choices.first,
              choice.finish_reason == "stop", choice.message.role == "assistant" else {
            throw OpenRouterError.incompleteResponse
        }
        let text = choice.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OpenRouterError.incompleteResponse }
        return text
    }
}
