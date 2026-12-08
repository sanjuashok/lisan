import AppKit
import Combine
import SwiftUI
import VoiceBarCore

final class IndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @MainActor
    static func overlay() -> IndicatorPanel {
        let panel = IndicatorPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        return panel
    }
}

/// The overlay belongs to an inactive accessory app while another editor has
/// focus. Its note button must respond to the first click without activation.
final class BarHostingView: NSHostingView<VoiceBarView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class FloatingBar {
    private let panel = IndicatorPanel.overlay()
    private let transcriptPanel = IndicatorPanel.overlay()
    private let transcriptHost = NSHostingView(rootView: LiveTranscriptView(text: ""))
    private var screen: NSScreen?
    var onSaveAsNote: (() -> Void)?
    private var subscriptions = Set<AnyCancellable>()
    init(state: AppState) {
        transcriptHost.sizingOptions = []
        transcriptPanel.contentView = transcriptHost
        panel.contentView = BarHostingView(rootView: VoiceBarView(state: state, onSaveAsNote: { [weak self] in
            self?.onSaveAsNote?()
        }))
        state.$canChooseNote.sink { [weak self] enabled in
            self?.panel.ignoresMouseEvents = !enabled
        }.store(in: &subscriptions)
        state.$phase.map(\.expanded).removeDuplicates().dropFirst().sink { [weak self, weak state] expanded in
            guard expanded, state?.enabled == true else { return }
            // Another app/Space can obscure or hide the idle panel. Re-present
            // it without making the panel key or activating Lisan.
            self?.panel.orderFrontRegardless()
        }.store(in: &subscriptions)
        state.$liveTranscript.combineLatest(state.$phase, state.$enabled)
            .map { text, phase, enabled in
                guard enabled, phase == .listening else { return "" }
                return String(text.suffix(512)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .removeDuplicates()
            .sink { [weak self] text in
                guard let self else { return }
                self.transcriptHost.rootView = LiveTranscriptView(text: text)
                if text.isEmpty {
                    self.transcriptPanel.orderOut(nil)
                } else if !self.transcriptPanel.isVisible {
                    self.transcriptPanel.orderFrontRegardless()
                }
            }.store(in: &subscriptions)
        position(on: NSScreen.main)
    }

    func position(on target: NSScreen? = nil) {
        screen = target ?? screen ?? NSScreen.main
        guard let screen else { return }
        // Fixed transparent host keeps the pill's center stable throughout its animation.
        let frame = NSRect(x: screen.visibleFrame.midX - 154,
                           y: screen.visibleFrame.minY + BarGeometry.dockGap - 8,
                           width: 308, height: 50)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        let width = min(344, screen.visibleFrame.width)
        let transcriptFrame = NSRect(x: frame.midX - width / 2, y: frame.maxY, width: width, height: 88)
        if transcriptPanel.frame != transcriptFrame { transcriptPanel.setFrame(transcriptFrame, display: true) }
    }
    func setVisible(_ visible: Bool) {
        if visible {
            panel.orderFrontRegardless()
        } else {
            transcriptPanel.orderOut(nil)
            panel.orderOut(nil)
        }
    }
}

private struct LiveTranscriptView: View {
    let text: String
    private var colors = MaterialPalette()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(text: String) {
        self.text = text
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let label = Text(verbatim: text)
            .font(.system(size: 14, weight: .medium))
            .lineSpacing(2)
            .foregroundStyle(colors.text)
        // Size to at most three lines, then anchor the full text to the bottom so
        // the latest words remain visible even when an earlier hypothesis changes.
        label.lineLimit(3)
            .hidden()
            .overlay(alignment: .bottomLeading) {
                label.fixedSize(horizontal: false, vertical: true)
            }
            .clipped()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(colors.surface.opacity(reduceTransparency ? 1 : 0.60), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.strokeBorder(colors.outline.opacity(0.35), lineWidth: 0.75) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Live transcription")
            .accessibilityValue(text)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

struct VoiceBarView: View {
    @ObservedObject var state: AppState
    var onSaveAsNote: () -> Void
    private var colors = MaterialPalette()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: AppState, onSaveAsNote: @escaping () -> Void = {}) {
        self.state = state
        self.onSaveAsNote = onSaveAsNote
    }

    var body: some View {
        ZStack {
            Capsule().fill(colors.primary)
            if state.phase.expanded {
                HStack(spacing: 8) {
                    Image(systemName: icon).font(.system(size: 12, weight: .medium))
                    Text(label)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(state.phase == .failure ? 2 : 1)
                    Spacer(minLength: 0)
                    if state.phase == .listening {
                        Waveform(amplitude: state.amplitude).frame(width: 46, height: 16).clipped()
                    } else if state.phase == .processing {
                        ProcessingPulse(reduceMotion: reduceMotion).frame(width: 70, height: 16)
                    }
                    if state.phase.isCapturing && state.canChooseNote {
                        Button(action: onSaveAsNote) {
                            HStack(spacing: 4) {
                                Image(systemName: state.savingAsNote ? "checkmark" : "note.text")
                                Text("Note")
                            }
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).frame(height: 24)
                            .foregroundStyle(colors.onContainer)
                            .background(colors.container, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.savingAsNote)
                        .help(state.savingAsNote ? "This dictation will be saved as a note" : "Save as note instead of typing into the focused field")
                        .accessibilityLabel(state.savingAsNote ? "Saving as note" : "Save as note")
                    }
                    Text((state.activeShortcut ?? state.shortcut).badge)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(colors.onPrimary.opacity(0.55)) }
                }
                .padding(.horizontal, 14)
                .frame(width: BarGeometry.activeWidth)
                .foregroundStyle(colors.onPrimary)
                .transition(.opacity)
            }
        }
        .frame(width: state.phase.expanded ? BarGeometry.activeWidth : BarGeometry.idleWidth,
               height: state.phase.expanded ? BarGeometry.activeHeight : BarGeometry.idleHeight)
        .clipShape(Capsule())
        .shadow(color: .black.opacity(state.phase.expanded ? 0.13 : 0.05), radius: state.phase.expanded ? 5 : 2, y: 2)
        .animation(reduceMotion ? nil : .easeOut(duration: BarGeometry.animationDuration), value: state.phase.expanded)
        .frame(width: 308, height: 50, alignment: .bottom)
        .offset(y: -8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.phase == .idle ? "lisan ready" : label)
    }
    private var icon: String {
        if state.shortcutTestActive && state.phase == .listening { return "keyboard" }
        if state.savingAsNote && state.phase != .failure && state.phase != .microphoneInterrupted { return "note.text" }
        switch state.phase {
        case .idle, .connecting, .listening: return "mic.fill"
        case .processing: return state.editorConfirmed ? "checkmark" : "ellipsis"
        case .complete: return "checkmark"
        case .failure, .microphoneInterrupted: return "exclamationmark.circle"
        }
    }
    private var label: String {
        if state.shortcutTestActive && state.phase == .listening { return "Shortcut test" }
        switch state.phase {
        case .idle: return ""
        case .connecting: return "Connecting microphone…"
        case .listening: return "Listening…"
        case .microphoneInterrupted: return "Mic unavailable · release"
        case .processing:
            if state.editorConfirmed { return "Inserted" }
            return state.savingAsNote ? "Saving as note" : "Processing…"
        case .complete: return state.completionLabel
        case .failure: return state.failureLabel
        }
    }
}

private struct Waveform: View {
    let amplitude: Double
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<18, id: \.self) { index in
                let weight = 0.3 + 0.7 * abs(sin(Double(index) * 1.8 + 0.4))
                Capsule().frame(width: 2, height: max(2, 16 * amplitude * weight))
            }
        }
        .animation(.linear(duration: 0.06), value: amplitude)
    }
}

private struct ProcessingPulse: View {
    let reduceMotion: Bool
    @State private var dim = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { index in
                Circle().frame(width: 3, height: 3).opacity(dim ? 0.3 : 0.85)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.6).repeatForever().delay(Double(index) * 0.14), value: dim)
            }
        }.onAppear { dim = true }
    }
}
