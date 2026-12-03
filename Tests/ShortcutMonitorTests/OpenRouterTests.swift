import Foundation
import XCTest
@testable import VoiceBar

final class OpenRouterTests: XCTestCase {
    private func service(status: Int, body: String, inspect: @escaping (URLRequest) throws -> Void = { _ in }) -> SpeechService {
        SpeechService(openRouter: OpenRouterClient(readKey: { "test-only-secret" }, send: { request in
            try inspect(request)
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                         httpVersion: "HTTP/1.1", headerFields: nil))
            return (Data(body.utf8), response)
        }))
    }

    func testDefaultsAndLocalModeNeverReadTheKeyOrSendTheTranscript() async throws {
        let name = "app.lisan.test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(OpenRouterPreferences.activeInstructions(in: defaults))
        defaults.set(true, forKey: OpenRouterPreferences.enabledKey)
        defaults.set("Fix Lisan's spelling", forKey: OpenRouterPreferences.instructionsKey)
        XCTAssertEqual(OpenRouterPreferences.activeInstructions(in: defaults), "Fix Lisan's spelling")

        let local = SpeechService(openRouter: OpenRouterClient(readKey: {
            XCTFail("Accessed Keychain in local mode")
            throw OpenRouterError.missingKey
        }, send: { _ in
            XCTFail("Sent transcript in local mode")
            throw URLError(.badURL)
        }))
        let result = try await local.postProcess("hello world", intelligent: false, instructions: "", remoteInstructions: nil)
        XCTAssertEqual(result.text, "Hello world.")
        XCTAssertNil(result.notice)
    }

    func testEditsTextUsingInstructionsAndKeepsKeyInHeader() async throws {
        let speech = service(status: 200, body: #"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"  Lisan is ready.  "}}]}"#) { request in
            XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-only-secret")
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("test-only-secret"))
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(payload["model"] as? String, OpenRouterClient.model)
            let messages = try XCTUnwrap(payload["messages"] as? [[String: String]])
            XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
            XCTAssertTrue(messages.first?["content"]?.contains("Spell Lisa on as Lisan") == true)
            XCTAssertEqual(messages.last?["content"], "lisa on is ready")
        }
        let result = try await speech.postProcess("lisa on is ready", intelligent: false, instructions: "",
                                                  remoteInstructions: "Spell Lisa on as Lisan")
        XCTAssertEqual(result.text, "Lisan is ready.")
        XCTAssertNil(result.notice)
    }

    func testRejectedAndTruncatedEditsFallBackToLocalText() async throws {
        for (status, body) in [(401, "{}"), (429, "{}"), (200, "broken"),
            (200, #"{"choices":[{"finish_reason":"length","message":{"role":"assistant","content":"cut"}}]}"#)] {
            let result = try await service(status: status, body: body).postProcess("hello", intelligent: false,
                                                                                  instructions: "", remoteInstructions: "")
            XCTAssertEqual(result.text, "Hello.")
            XCTAssertNotNil(result.notice)
        }
    }

    func testCancellationDoesNotInsertFallback() async {
        let speech = SpeechService(openRouter: OpenRouterClient(readKey: { "test" }, send: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            throw URLError(.cancelled)
        }))
        let task = Task {
            try await speech.postProcess("hello", intelligent: false, instructions: "", remoteInstructions: "")
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled request must not produce replacement text")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
