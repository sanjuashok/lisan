// Compile alongside Sources/VoiceBar/OpenRouter.swift. Run explicitly with a pair count.
// Each pair sends the same synthetic transcript twice using the installed editing instructions.
import Foundation
import Security

@main
struct CleanupBenchmark {
    struct Usage: Decodable {
        let prompt_tokens: Int
        let completion_tokens: Int
        let cost: Double?
    }
    struct Receipt: Decodable { let usage: Usage? }
    struct Call {
        let seconds: Double
        let firstByte: Double?
        let usage: Usage?
        let keptDetails: Bool
    }
    static let fixtures = [
        ("please send me the revised notes before our meeting on monday i would like to review the timeline and share a short update with the team", ["monday", "timeline", "team"]),
        ("there are three things to check first review the project timeline second send the revised notes to the team finally confirm that sam can join us at ten", ["timeline", "notes", "sam"])
    ]

    static func main() async {
        do { try await run() }
        catch { fputs("Benchmark stopped: \(error.localizedDescription)\n", stderr); exit(1) }
    }

    private static func run() async throws {
        guard CommandLine.arguments.count == 2, let pairs = Int(CommandLine.arguments[1]), (1...200).contains(pairs) else {
            throw NSError(domain: "Use a pair count between 1 and 200", code: 1)
        }
        // Use the same Keychain service and account as the app. Never print the key or requests.
        let key = try await OpenRouterKeychain.shared.read()
        let defaults = UserDefaults(suiteName: "app.lisan.mac")
        let instructions = defaults?.string(forKey: OpenRouterPreferences.instructionsKey) ?? OpenRouterPreferences.defaultInstructions
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var failures = 0
        for pair in 0..<pairs {
            let fixture = fixtures[pair % fixtures.count]
            // Alternate order independently of fixture choice.
            for fast in ((pair / 2).isMultiple(of: 2) ? [false, true] : [true, false]) {
                do {
                    let call = try await request(session, key: key, instructions: instructions, fixture: fixture, fast: fast)
                    let cost = call.usage?.cost.map { String(format: "%.8f", $0) } ?? "unknown"
                    print("pair=\(pair) fast=\(fast) seconds=\(call.seconds) firstByte=\(call.firstByte.map { String($0) } ?? "unknown") input=\(call.usage?.prompt_tokens ?? 0) output=\(call.usage?.completion_tokens ?? 0) cost=\(cost) retained=\(call.keptDetails)")
                    fflush(stdout)
                } catch {
                    failures += 1
                    print("pair=\(pair) fast=\(fast) failed=true")
                    fflush(stdout)
                    // A rejected key, empty balance, or denied route cannot be fixed by retrying.
                    if case OpenRouterError.http(let status) = error, [401, 402, 403].contains(status) { throw error }
                    if pair == 0 || failures >= 4 { throw error }
                }
            }
        }
    }

    private static func request(_ session: URLSession, key: String, instructions: String,
                                fixture: (String, [String]), fast: Bool) async throws -> Call {
        let metrics = OpenRouterNetworkTiming()
        var usage: Usage?
        let client = OpenRouterClient(readKey: { key }, send: { original in
            var request = original
            if fast, let body = request.httpBody,
               var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
                payload["provider"] = ["sort": "latency"]
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            }
            let (data, response) = try await session.data(for: request, delegate: metrics)
            usage = (try? JSONDecoder().decode(Receipt.self, from: data))?.usage
            return (data, response)
        })
        let start = ProcessInfo.processInfo.systemUptime
        let text = try await client.edit(fixture.0, instructions: instructions)
        return Call(seconds: ProcessInfo.processInfo.systemUptime - start, firstByte: metrics.firstByte, usage: usage,
                    keptDetails: fixture.1.allSatisfy { text.localizedCaseInsensitiveContains($0) })
    }
}
