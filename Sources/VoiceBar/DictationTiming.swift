import AVFoundation
import Combine
import Foundation

/// Seconds on the same host clock used by Core Audio, Core Media, and keyboard events.
enum HostClock {
    static var now: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}

// Only fixed categories and elapsed times enter the on-device history.
struct DictationTiming: Codable {
    enum Outcome: String, Codable { case verified, dispatched, note, noteFallback, failed, cancelled, silence }
    enum Cleanup: String, Codable { case basic, apple, openRouter }
    enum Recognition: String, Codable { case batch, streaming, shortBatch, batchFallback }
    var outcome: Outcome = .failed
    var build = Bundle.main.object(forInfoDictionaryKey: "LisanBuildID") as? String ?? "development"
    var editor = "Other"
    var audioSeconds = 0.0
    var automaticStop = false
    var reconnected = false
    var missingFrames = false
    var noteRequested = false
    var remoteTimedOut = false
    var earlyRequested = false
    var earlyMatched = false
    var firstDecode: Bool?
    var recognition: Recognition = .batch
    var streamingRequested: Bool?
    var requestedCleanup: Cleanup?
    var actualCleanup: Cleanup?
    var speechToRelease: Double?
    var clearEndpoint: Bool?
    var eventDelivery: Double?
    var captureSeal: Double?
    var recognitionStartDelay: Double?
    var recognitionTail: Double?
    var conversion: Double?
    var decoderSetup: Double?
    var inference: Double?
    var unprocessedAudio: Double?
    var remoteCleanup: Double?
    var remoteFirstByte: Double?
    var reportedCloudCost: Double?
    var localCleanup: Double?
    var pastePreparation: Double?
    var clipboardPreparation: Double?
    var pasteToEditor: Double?
    var clipboardLifetime: Double?
    var releaseToEditor: Double?
    var releaseToDispatch: Double?
    var releaseToNote: Double?
    var noteWrite: Double?
    var cleanupFallback = false
    var noteExportFailed = false
    var speechToEditor: Double? {
        guard outcome == .verified, let speechToRelease, let releaseToEditor else { return nil }
        return speechToRelease + releaseToEditor
    }

    // Only disjoint stages are candidates. Clipboard restoration occurs after the observed editor update.
    var slowestStage: (String, Double)? {
        let stages: [(String, Double?)] = [
            ("Release after speech", speechToRelease), ("Shortcut delivery", eventDelivery),
            ("Capture sealing", captureSeal), ("Recognition queue", recognitionStartDelay),
            ("Recognition", recognitionTail), ("OpenRouter cleanup", remoteCleanup),
            ("Local cleanup", localCleanup), ("Paste preparation", pastePreparation),
            ("Editor response", pasteToEditor), ("Saving the note", noteWrite)
        ]
        return stages.compactMap { label, value in value.map { (label, $0) } }.max { $0.1 < $1.1 }
    }

    static func interval(_ start: Double?, _ end: Double?) -> Double? {
        guard let start, let end, start.isFinite, end.isFinite, end >= start else { return nil }
        return end - start
    }
}

@MainActor
final class TimingHistory: ObservableObject {
    static let capacity = 500
    private static let key = "dictationTiming.v1"
    private let defaults: UserDefaults
    @Published private(set) var records: [DictationTiming]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let data = defaults.data(forKey: Self.key) ?? Data()
        let saved = (try? JSONDecoder().decode([DictationTiming].self, from: data)) ?? []
        records = Array(saved.suffix(Self.capacity))
    }

    func append(_ record: DictationTiming) {
        records = Array(records.suffix(Self.capacity - 1)) + [record]
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        if p == 0.5, sorted.count.isMultiple(of: 2) {
            let middle = sorted.count / 2
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[max(0, min(sorted.count - 1, Int(ceil(Double(sorted.count) * p)) - 1))]
    }
}
