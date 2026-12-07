import Foundation

/// Lightweight 10 ms energy detector. Reports an estimated endpoint only
/// for sustained activity with a usable input-clock timestamp.
struct AcousticEndpoint {
    private var energy: Float = 0
    private var count = 0
    private var consecutiveActive = 0
    private var noiseFloor: Float = 0.001
    private(set) var voicedWindows = 0
    private(set) var sustainedActivity = false
    private(set) var lastVoiceTime: Double?
    private(set) var clearSignal = false

    mutating func add(_ sample: Float, frame: Int, rate: Double, startTime: Double?) {
        energy += sample * sample
        count += 1
        guard count >= Int(rate * 0.010) else { return }
        let rms = sqrt(energy / Float(count))
        energy = 0
        count = 0
        if rms > max(0.003, noiseFloor * 3) {
            consecutiveActive += 1
            if consecutiveActive >= 2 {
                voicedWindows += 1
                if consecutiveActive >= 8 { sustainedActivity = true }
                clearSignal = consecutiveActive >= 4 && rms >= max(0.006, noiseFloor * 6)
                lastVoiceTime = startTime.flatMap { $0.isFinite && $0 > 0 ? $0 + Double(frame + 1) / rate : nil }
            }
        } else {
            noiseFloor += (rms - noiseFloor) * 0.05
            consecutiveActive = 0
        }
    }
}
