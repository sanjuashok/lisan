import Foundation

/// One optional cloud edit per hold. A result can only be consumed for the
/// identical transcript and instructions. Cancellation also cancels the URL task.
struct EarlyCleanup {
    let transcript: String
    let instructions: String
    let timing = OpenRouterNetworkTiming()
    let task: Task<String, Error>

    init(transcript: String, instructions: String, client: OpenRouterClient = OpenRouterClient()) {
        self.transcript = transcript
        self.instructions = instructions
        let timing = self.timing
        task = Task {
            try await client.edit(transcript, instructions: instructions, timing: timing)
        }
    }

    func matches(_ final: String, _ currentInstructions: String?) -> Bool {
        transcript.utf8.elementsEqual(final.utf8) &&
            currentInstructions.map { instructions.utf8.elementsEqual($0.utf8) } == true
    }
}
