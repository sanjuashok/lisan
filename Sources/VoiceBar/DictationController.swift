import AppKit
import AVFoundation
import Combine
import OSLog
import VoiceBarCore

@MainActor
final class DictationController {
    let state: AppState
    let bar: FloatingBar
    private let recorder = AudioCapture()
    private let speech = SpeechService()
    private let insertion = TextInsertion()
    private let keyboard = ShortcutMonitor()
    private var subscriptions = Set<AnyCancellable>()
    private var target: TextInsertion.Target?
    private var processingTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var limitTask: Task<Void, Never>?
    private var setupTask: Task<Void, Never>?
    private var sessionID = UUID()
    private var capturedAt = Date()
    private var captureTimeZone = TimeZone.current
    private var insertionTestActive = false
    private var microphoneError: VoiceBarError?
    private let shortcutLog = Logger(subsystem: "app.lisan.mac", category: "Shortcuts")
    private var listenerHealthTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    init(state: AppState) {
        self.state = state
        bar = FloatingBar(state: state)
        bar.onSaveAsNote = { [weak self] in self?.chooseNote() }
        recorder.onConnecting = { [weak self] in
            guard let self, self.state.phase == .listening else { return }
            self.state.amplitude = 0
            self.state.phase = .connecting
        }
        recorder.onReady = { [weak self] in
            guard let self, self.state.phase == .connecting else { return }
            self.state.phase = .listening
        }
        recorder.onAmplitude = { [weak self] amplitude in
            guard let self, self.state.phase == .listening else { return }
            self.state.amplitude = amplitude
        }
        recorder.onUnavailable = { [weak self] error in
            guard let self, self.state.phase == .connecting else { return }
            self.microphoneError = error
            self.state.status = error.localizedDescription
            self.state.phase = .microphoneInterrupted
        }
        keyboard.onHold = { [weak self] held, scope in
            guard let self else { return }
            let origin = scope == .system ? "System shortcut" : scope == .global ? "Global shortcut" : "Shortcut inside lisan"
            let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown app"
            let time = Date().formatted(date: .omitted, time: .standard)
            self.state.lastShortcutEvent = "\(origin) detected: \(held ? "holding" : "released") in \(app) at \(time)."
            if held {
                self.state.activeShortcut = self.keyboard.deliveredShortcut
                self.begin()
            } else {
                self.finish()
            }
        }
        keyboard.onCancel = { [weak self] in self?.cancel() }
        keyboard.onAction = { [weak self] key in self?.runShortcutAction(key) }
        keyboard.onModifierEvent = { [weak self] key, function, scope in
            guard let self else { return }
            // Keep only modifier metadata in memory, never typed characters.
            let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown app"
            let time = Date().formatted(date: .omitted, time: .standard)
            let origin = scope == .system ? "System" : scope == .global ? "Global" : "Local"
            self.state.recentModifierEvents.insert("\(time) · \(app) · \(origin) · key \(key) · Fn \(function ? "down" : "up")", at: 0)
            self.state.recentModifierEvents = Array(self.state.recentModifierEvents.prefix(16))
        }
        state.$enabled.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] enabled in
            guard let self else { return }
            if !enabled { self.cancel(); self.keyboard.stop(); self.state.shortcutAvailable = false }
            else { self.refreshPermissions() }
            self.bar.setVisible(enabled)
        }.store(in: &subscriptions)
        state.$shortcuts.sink { [weak self] shortcuts in
            guard let self else { return }
            self.keyboard.shortcuts = shortcuts
            self.state.canSuppressGlobalKeys = self.keyboard.canSuppressGlobalKeys
        }.store(in: &subscriptions)
        state.shortcutActions.$actions.sink { [weak self] actions in
            guard let self else { return }
            self.keyboard.actionKeys = Set(actions.map(\.keyCode))
            self.state.canSuppressGlobalKeys = self.keyboard.canSuppressGlobalKeys
        }.store(in: &subscriptions)
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bar.position(on: NSScreen.main) }
        })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboard.reset() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state.enabled, !self.state.phase.isCapturing else { return }
                    self.refreshPermissions(reconnect: true)
                }
            })
        }
        let healthTimer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state.enabled, self.keyboard.needsRepair else { return }
                self.refreshPermissions()
            }
        }
        healthTimer.tolerance = 3
        RunLoop.main.add(healthTimer, forMode: .common)
        listenerHealthTimer = healthTimer
        bar.setVisible(state.enabled)
        refreshPermissions()
        prepareModels(allowDownload: false)
    }

    func setShortcutRecording(_ recording: Bool) {
        keyboard.isRecordingShortcut = recording
    }

    private func runShortcutAction(_ key: UInt16) {
        guard state.enabled else { return }
        guard let action = state.shortcutActions.actions.first(where: { $0.keyCode == key }) else { return }
        let label = action.destination.title
        cancel()
        let id = sessionID
        state.lastActionEvent = "Received action · " + label
        shortcutLog.notice("Configured shortcut action received")
        Task {
            do {
                try await state.shortcutActions.run(keyCode: key)
                guard sessionID == id else { return }
                state.lastActionEvent = "Launch request accepted · " + label
            } catch {
                guard sessionID == id else { return }
                state.lastActionEvent = "Action failed · " + error.localizedDescription
                shortcutLog.error("Shortcut action launch failed")
                showError(error)
            }
        }
    }

    func refreshPermissions(showFeedback: Bool = false, reconnect: Bool = false) {
        state.microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        state.accessibilityGranted = AXIsProcessTrusted()
        state.inputMonitoringGranted = CGPreflightListenEventAccess()
        if state.enabled {
            state.shortcutAvailable = keyboard.start(reinstall: showFeedback || reconnect)
        } else {
            state.shortcutAvailable = false
        }
        state.canSuppressGlobalKeys = keyboard.canSuppressGlobalKeys
        if showFeedback {
            let time = Date().formatted(date: .omitted, time: .standard)
            var missing: [String] = []
            if !state.microphoneGranted { missing.append("Microphone") }
            if !state.accessibilityGranted { missing.append("Accessibility") }
            if state.needsInputMonitoring { missing.append("Input Monitoring") }
            if state.enabled && state.accessibilityGranted && !state.needsInputMonitoring {
                if !state.shortcutAvailable {
                    missing.append("global shortcut listener")
                } else if state.usesRegularShortcutKeys && !state.canSuppressGlobalKeys {
                    missing.append("active keyboard listener")
                }
            }
            if missing.isEmpty {
                state.permissionFeedback = "Checked at \(time). Permissions are ready.\(state.enabled ? "" : " Enable lisan from its menu to use dictation.")"
            } else {
                state.permissionFeedback = "Checked at \(time). Still missing: \(missing.joined(separator: ", ")). After changing access, restart lisan and check again."
            }
        }
    }
    func requestMicrophone() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
            openPrivacySettings("Privacy_Microphone", name: "Microphone")
            return
        }
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            state.microphoneGranted = granted
            if !granted { openPrivacySettings("Privacy_Microphone", name: "Microphone") }
            else { refreshPermissions(showFeedback: true) }
        }
    }
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacySettings("Privacy_Accessibility", name: "Accessibility (Device Control and Data Access on newer macOS versions)")
    }
    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        // macOS may decline to show a second request. Always provide a route
        // to the actual controls instead of silently ignoring a false result.
        openPrivacySettings("Privacy_ListenEvent", name: "Input Monitoring")
    }

    private func openPrivacySettings(_ pane: String, name: String) {
        refreshPermissions()
        state.permissionFeedback = "Enable lisan under \(name), then return here and restart lisan. If you see VoiceBar or access is still missing, remove the old VoiceBar or lisan entry and add this installed copy again using Show App in Finder."
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        if !NSWorkspace.shared.open(url) {
            state.permissionFeedback = "Could not open System Settings. Open it manually, choose Privacy & Security → \(name), and enable lisan."
        }
    }

    func revealInstalledApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func restartForPermissions() {
        guard !state.restarting else { return }
        state.restarting = true
        cancel()
        keyboard.stop()
        state.shortcutAvailable = false
        // Wait for this process to exit before asking Launch Services to reopen
        // the bundle. Overlapping instances can lose the accessory app's windows.
        // Pass the PID/path as positional arguments, never shell-interpolated text.
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", """
            while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.1; done
            exec /usr/bin/open -n "$2" --args --settings
            """, "lisan-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try relaunch.run()
            NSApp.terminate(nil)
        } catch {
            state.restarting = false
            refreshPermissions()
            state.permissionFeedback = "Restart failed: \(error.localizedDescription). Quit lisan from its menu and reopen it from Applications."
        }
    }

    func prepareModels(allowDownload: Bool) {
        #if VOICEBAR_PREVIEW
        state.status = "UI preview: hold the shortcut in Settings to test the bar. Global use requires Input Monitoring. Install the production build for dictation."
        return
        #else
        guard !state.preparing, !state.modelsReady else { return }
        state.preparing = true
        state.status = allowDownload ? "Downloading and preparing Parakeet. Keep lisan open…" : "Checking local speech model…"
        setupTask = Task {
            defer { state.preparing = false }
            do {
                try await speech.prepare(allowDownload: allowDownload) { [weak self] progress in
                    Task { @MainActor [weak self] in self?.state.modelProgress = progress }
                }
                state.modelsReady = true
                state.status = "Ready. Hold \(state.shortcut.title) in a text field to dictate."
            } catch {
                state.status = allowDownload ? "Model setup failed: \(error.localizedDescription)" : "Download the local speech model in Settings to get started."
            }
        }
        #endif
    }

    /// The test deliberately does not open the microphone or insert text.
    func startShortcutTest() {
        cancel()
        state.shortcutTestActive = true
        state.lastShortcutEvent = "Hold \(state.shortcut.title) now. Release to collapse. Escape ends the test."
        state.status = "Shortcut test active. No audio is recorded."
    }

    func startInsertionTest() {
        cancel()
        insertionTestActive = true
        state.status = "Click a text field in another app, then press and release \(state.shortcut.title). lisan will insert ‘lisan insertion test.’ without recording audio. Escape cancels."
    }

    private func begin() {
        guard state.enabled, !state.phase.isCapturing, state.phase != .processing else { return }
        feedbackTask?.cancel()
        state.savingAsNote = false
        state.canChooseNote = false
        #if VOICEBAR_PREVIEW
        state.shortcutTestActive = true
        #endif
        if state.shortcutTestActive {
            bar.position(on: NSScreen.main)
            state.phase = .listening
            state.amplitude = 0
            state.status = "Shortcut detected. Bar test only; no audio is recorded."
            return
        }
        guard state.modelsReady else {
            if state.preparing {
                showError("The speech model is loading. Hold the shortcut again when it’s ready.",
                          barLabel: "Speech model is loading")
            } else {
                showError("Speech model is not ready. Open Settings from the lisan menu.",
                          barLabel: "Set up the speech model in Settings")
            }
            return
        }
        do {
            target = try insertion.capture(shortcut: state.activeShortcut ?? state.shortcut)
            if insertionTestActive && target == nil {
                throw VoiceBarError("Click a text field to run the insertion test.")
            }
            state.savingAsNote = target == nil
            state.canChooseNote = !insertionTestActive
            capturedAt = Date()
            captureTimeZone = .current
            bar.position(on: target?.screen)
            state.amplitude = 0
            state.phase = insertionTestActive ? .listening : .connecting
            if insertionTestActive { return }
            sessionID = UUID()
            try recorder.start()
            limitTask = Task {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                if !Task.isCancelled { finish() }
            }
        } catch {
            target = nil
            state.canChooseNote = false
            recorder.cancel()
            showError(error)
        }
    }

    private func chooseNote() {
        guard state.phase.isCapturing, state.canChooseNote else { return }
        state.savingAsNote = true
        target?.activity.stop()
        target = nil
    }

    private func finish() {
        guard state.phase.isCapturing else { return }
        state.canChooseNote = false
        if state.shortcutTestActive {
            state.shortcutTestActive = false
            state.phase = .idle
            state.status = "Shortcut press and release received. Confirm the bar was visible while holding. No audio was recorded."
            return
        }
        if insertionTestActive, let target {
            insertionTestActive = false
            self.target = nil
            state.phase = .processing
            let id = sessionID
            processingTask = Task {
                do {
                    let result = try await insertion.insert("lisan insertion test.", into: target)
                    guard sessionID == id, !Task.isCancelled else { return }
                    showInsertionResult(result)
                } catch {
                    guard sessionID == id, !Task.isCancelled else { return }
                    showError(error)
                }
            }
            return
        }
        limitTask?.cancel()
        guard let audio = recorder.stop() else { cancel(); return }
        let microphoneError = self.microphoneError
        self.microphoneError = nil
        let target = self.target
        let saveAsNote = state.savingAsNote
        let noteDate = capturedAt
        let noteTimeZone = captureTimeZone
        guard saveAsNote || target != nil else { cancel(); return }
        self.target = nil
        guard audio.duration >= 0.25, audio.peak > 0.003 else {
            if let microphoneError { showError(microphoneError) }
            else {
                state.status = "No speech detected. Hold the shortcut and try again."
                state.phase = .idle
            }
            return
        }
        state.phase = .processing
        state.amplitude = 0
        let id = sessionID
        let intelligent = state.smartCleanup
        let cleanupInstructions = state.cleanupInstructions
        processingTask = Task {
            let start = Date()
            do {
                let raw = try await speech.transcribe(audio)
                try Task.checkCancellation()
                let result = try await speech.postProcess(raw, intelligent: intelligent, instructions: cleanupInstructions)
                try Task.checkCancellation()
                guard sessionID == id else { return }
                state.lastCleanupNotice = result.notice
                let cleaned = result.text
                guard !cleaned.isEmpty else { throw VoiceBarError("No speech recognized. Try speaking closer to the microphone.") }
                state.lastTranscript = cleaned
                let note = VoiceNote(text: cleaned, capturedAt: noteDate, timeZone: noteTimeZone)
                let delivery = try await state.notes.deliver(note, insert: {
                    guard !saveAsNote, let target else { return nil }
                    return try await insertion.insert(cleaned, into: target)
                }, willSave: { self.state.savingAsNote = true })
                guard sessionID == id, !Task.isCancelled else { return }
                state.lastLatency = Date().timeIntervalSince(start)
                switch delivery {
                case .inserted(let result):
                    showInsertionResult(result, microphoneError: microphoneError)
                case .saved(let result):
                    if result.exportError != nil { state.completionLabel = "Saved · check file settings" }
                    else { state.completionLabel = microphoneError == nil ? "Note saved" : "Partial note saved" }
                    state.status = result.exportError == nil ? "Note saved in Lisan and appended to your Markdown file." : "Note saved in Lisan. The Markdown file couldn’t be updated; open Settings to retry."
                    if let microphoneError { state.status += " " + microphoneError.localizedDescription }
                    state.phase = .complete
                    collapse(after: result.exportError == nil ? 1_400_000_000 : 4_000_000_000)
                }
            } catch is CancellationError { /* A cancelled session must never insert text. */ }
            catch {
                guard sessionID == id, !Task.isCancelled else { return }
                showError(error)
            }
        }
    }

    func cancel() {
        state.activeShortcut = nil
        state.shortcutTestActive = false
        insertionTestActive = false
        microphoneError = nil
        sessionID = UUID()
        recorder.cancel()
        processingTask?.cancel(); feedbackTask?.cancel(); limitTask?.cancel()
        target = nil
        state.savingAsNote = false
        state.canChooseNote = false
        state.phase = .idle
        state.amplitude = 0
    }
    func shutdown() { listenerHealthTimer?.invalidate(); cancel(); keyboard.stop(); setupTask?.cancel() }
    private func showInsertionResult(_ result: TextInsertion.Result, microphoneError: VoiceBarError? = nil) {
        switch result {
        case .inserted:
            state.completionLabel = microphoneError == nil ? "Inserted" : "Partial dictation inserted"
            state.status = "Text insertion verified. Ready for the next dictation."
        case .pasteSent:
            state.completionLabel = "Paste sent"
            state.status = "Paste sent, but this editor did not expose a matching result. If nothing appeared, try another text field."
        }
        if let microphoneError { state.status += " " + microphoneError.localizedDescription }
        state.phase = .complete
        collapse(after: 700_000_000)
    }
    private func showError(_ error: Error) {
        showError(error.localizedDescription, barLabel: (error as? VoiceBarError)?.barLabel)
    }
    private func showError(_ message: String, barLabel: String? = nil) {
        state.status = message
        state.failureLabel = barLabel ?? message
        state.phase = .failure
        collapse(after: 4_000_000_000)
    }
    private func collapse(after delay: UInt64) {
        feedbackTask?.cancel()
        feedbackTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            if !Task.isCancelled { state.phase = .idle }
        }
    }
}
