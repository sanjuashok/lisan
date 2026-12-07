import SwiftUI

struct TimingView: View {
    @ObservedObject var history: TimingHistory
    @State private var matching = false

    private func duration(_ seconds: Double) -> String {
        seconds < 1 ? String(format: "%.0f ms", seconds * 1_000) : String(format: "%.2f s", seconds)
    }

    var body: some View {
        if let last = history.records.last {
            let comparable = history.records.filter { record in
                record.requestedCleanup == last.requestedCleanup &&
                    record.editor == last.editor && record.build == last.build && record.firstDecode == last.firstDecode &&
                    record.automaticStop == last.automaticStop && lengthGroup(record.audioSeconds) == lengthGroup(last.audioSeconds)
            }
            let measured = matching ? comparable.filter { $0.streamingRequested == last.streamingRequested } : history.records
            let times = measured.compactMap(\.speechToEditor)
            let editorAttempts = measured.filter { !$0.noteRequested }
            Text("Last dictation · \(last.outcome.rawValue) · \(last.editor)")
                .font(.subheadline.weight(.semibold))
            if let total = last.speechToEditor {
                Text("Speech end to editor update · \(duration(total))")
            } else if let editor = last.releaseToEditor {
                Text("Release to editor update · \(duration(editor))")
            } else if let saved = last.releaseToNote {
                Text("Release to saved note · \(duration(saved))")
            } else if let dispatch = last.releaseToDispatch {
                Text("Release to paste dispatch · \(duration(dispatch))")
            }
            if let (stage, time) = last.slowestStage {
                Text("Longest measured stage · \(stage) · \(duration(time))").font(.caption)
            }
            DisclosureGroup("Timing details") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(duration(last.audioSeconds)) of audio · \(last.recognition.rawValue) · \(last.firstDecode == true ? "first decode" : "recent session")")
                    if let route = last.actualCleanup { Text("Cleanup · \(route.rawValue)") }
                    if last.reconnected || last.missingFrames { Text("Interrupted capture · speech endpoint unavailable") }
                    if let clear = last.clearEndpoint { Text(clear ? "Speech endpoint · clear signal" : "Speech endpoint · low confidence") }
                    if last.automaticStop { Text("Stopped at the recording limit") }
                    if last.remoteTimedOut { Text("OpenRouter timed out") }
                    if let cost = last.reportedCloudCost { Text(String(format: "Reported OpenRouter charges · $%.5f", cost)) }
                    if last.earlyRequested { Text(last.earlyMatched ? "Early edit matched the final transcript" : "Early edit discarded") }
                    if last.noteExportFailed { Text("Saved locally · Markdown export failed") }
                    ForEach(rows(last), id: \.0) { label, time in
                        HStack { Text(label); Spacer(); Text(duration(time)).monospacedDigit() }
                    }
                    Divider()
                    Toggle("Match last editor, length, cleanup and recognition mode", isOn: $matching)
                    if let median = TimingHistory.percentile(times, 0.5), let p95 = TimingHistory.percentile(times, 0.95) {
                        Text("Speech end to editor update · median \(duration(median)) · p95 \(duration(p95))")
                    }
                    Text("\(times.count) timed / \(editorAttempts.count) editor attempts · \(measured.count) total")
                    if !editorAttempts.isEmpty {
                        let verified = editorAttempts.filter { $0.outcome == .verified }.count
                        Text(String(format: "Editor value verified in %.0f%% of editor attempts", 100 * Double(verified) / Double(editorAttempts.count)))
                    }
                    comparison(comparable)
                    if let slow = measured.max(by: { ($0.speechToEditor ?? 0) < ($1.speechToEditor ?? 0) }),
                       let total = slow.speechToEditor, let stage = slow.slowestStage {
                        Text("Slowest timed dictation · \(duration(total)) · longest stage \(stage.0) (\(duration(stage.1)))")
                    }
                    Text("\(measured.filter { $0.outcome == .failed }.count) failed · \(measured.filter { $0.outcome == .cancelled }.count) cancelled · \(measured.filter(\.cleanupFallback).count) cleanup fallbacks · \(measured.filter { $0.outcome == .noteFallback }.count) routed to Notes")
                    Text("Speech end is estimated from microphone energy. The editor time is the first matching text value Lisan can read. History holds the last 500 attempts on this Mac.")
                        .foregroundStyle(.secondary)
                }.font(.caption).padding(.top, 6)
            }
        } else {
            Text("Timing starts with your next dictation.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func comparison(_ records: [DictationTiming]) -> some View {
        let batch = records.filter { $0.recognition == .batch }.compactMap(\.speechToEditor)
        // Include full-recording fallbacks in the streaming mode's timings.
        let live = records.filter { $0.recognition != .batch }.compactMap(\.speechToEditor)
        if let baseline = TimingHistory.percentile(batch, 0.5), let candidate = TimingHistory.percentile(live, 0.5),
           let baseline95 = TimingHistory.percentile(batch, 0.95), let candidate95 = TimingHistory.percentile(live, 0.95),
           candidate > 0, candidate95 > 0 {
            Text(String(format: "Matched speech-to-editor speedup · %.2f× median · %.2f× p95 (%d batch, %d streaming)",
                        baseline / candidate, baseline95 / candidate95, batch.count, live.count))
        }
    }

    private func lengthGroup(_ seconds: Double) -> Int { seconds < 5 ? 0 : seconds < 15 ? 1 : 2 }

    private func rows(_ record: DictationTiming) -> [(String, Double)] {
        let stages: [(String, Double?)] = [
            ("Estimated speech end to release", record.speechToRelease),
            ("Shortcut event delivery", record.eventDelivery), ("Seal capture", record.captureSeal),
            ("Recognition scheduling", record.recognitionStartDelay), ("Recognition after release", record.recognitionTail),
            ("Audio remaining at release", record.unprocessedAudio), ("Sample conversion", record.conversion),
            ("Decoder setup", record.decoderSetup), ("Batch inference", record.inference),
            ("OpenRouter cleanup", record.remoteCleanup), ("Network to first byte", record.remoteFirstByte),
            ("Local cleanup", record.localCleanup), ("Prepare paste", record.pastePreparation),
            ("Prepare clipboard", record.clipboardPreparation), ("Paste to editor update", record.pasteToEditor),
            ("Release to editor update", record.releaseToEditor), ("Clipboard held after dispatch", record.clipboardLifetime),
            ("Save note", record.noteWrite)
        ]
        return stages.compactMap { label, seconds in seconds.map { (label, $0) } }
    }
}
