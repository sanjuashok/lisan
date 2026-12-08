import AppKit
import ServiceManagement
import SwiftUI
import VoiceBarCore

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    func show(state: AppState, controller: DictationController, tab: AppTab = .settings) {
        if !state.phase.preservesNoteOnWindowOpen(savingAsNote: state.savingAsNote) {
            controller.cancel()
            controller.refreshPermissions()
        }
        state.selectedTab = tab
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "lisan"
            window.minSize = NSSize(width: 760, height: 610)
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LisanWindowView(state: state, controller: controller))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    let controller: DictationController
    private var colors = MaterialPalette()
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    init(state: AppState, controller: DictationController) {
        self.state = state
        self.controller = controller
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Settings").font(.system(size: 34, weight: .medium)).tracking(-0.6)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 4)

                if !state.microphoneGranted || !state.accessibilityGranted || state.needsInputMonitoring {
                    section("Permissions") {
                        if !state.microphoneGranted {
                            permissionRow("Microphone", subtitle: "Listen only while you hold the shortcut.", buttonTitle: "Allow / Settings") {
                                controller.requestMicrophone()
                            }
                            if !state.accessibilityGranted || state.needsInputMonitoring { Divider() }
                        }
                        if !state.accessibilityGranted {
                            permissionRow("Accessibility", subtitle: "Insert text at your original cursor.") {
                                controller.requestAccessibility()
                            }
                            if state.needsInputMonitoring { Divider() }
                        }
                        if state.needsInputMonitoring {
                            permissionRow("Input Monitoring", subtitle: "Receive shortcut keys while other apps are focused.") {
                                controller.requestInputMonitoring()
                            }
                        }
                        if !state.accessibilityGranted || state.needsInputMonitoring {
                            Text("Listed as VoiceBar, or already enabled? Remove the old VoiceBar or lisan entry and add this installed copy of lisan, then restart. The renamed app needs its own permissions.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            HStack {
                                Button("Show App in Finder") { controller.revealInstalledApp() }
                                Button("Restart lisan") { controller.restartForPermissions() }
                                    .disabled(state.restarting)
                            }
                        }
                        if !state.permissionFeedback.isEmpty {
                            Text(state.permissionFeedback).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                section("Hold to dictate") {
                    WakeShortcutsView(shortcuts: $state.shortcuts, onRecordingChanged: controller.setShortcutRecording)
                    if state.enabled && !state.canSuppressGlobalKeys && state.shortcuts.contains(where: { $0.keyCode != nil }) {
                        Text("For shortcuts with a regular key, allow Accessibility and Input Monitoring in System Settings, then restart lisan.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if state.shortcuts.contains(.function) {
                        Text("For Fn / Globe, set “Press 🌐 key to” to “Do Nothing” in System Settings → Keyboard. Escape cancels a recording.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }

                section("Shortcut actions") {
                    ShortcutActionSettings(store: state.shortcutActions, shortcuts: state.shortcuts)
                    if state.enabled && !state.shortcutActions.actions.isEmpty && (state.needsInputMonitoring || !state.canSuppressGlobalKeys) {
                        Text("For app shortcuts, enable the required keyboard permissions and restart lisan.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                section("Speech recognition") {
                    HStack(alignment: .top) {
                        Image(systemName: state.modelsReady ? "checkmark.seal.fill" : "arrow.down.circle")
                            .foregroundStyle(colors.primary).font(.system(size: 20))
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Parakeet").fontWeight(.semibold)
                            Text(state.modelsReady ? "Ready for offline dictation." : "One-time model download. Allow several minutes and up to 3 GB of free space.")
                                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if !state.modelsReady {
                            #if VOICEBAR_PREVIEW
                            Text("Preview build").font(.system(size: 11)).foregroundStyle(.secondary)
                            #else
                            Button(state.preparing ? "Preparing…" : "Download") { controller.prepareModels(allowDownload: true) }
                                .buttonStyle(MaterialButtonStyle(filled: true))
                                .disabled(state.preparing)
                            #endif
                        }
                    }
                    if state.preparing { ProgressView(value: state.modelProgress).tint(colors.primary) }
                    if let error = state.modelSetupError {
                        Text(error).font(.caption).foregroundStyle(colors.error)
                    }
                }

                section("Post-processing") {
                    OpenRouterSettingsView(smartCleanup: $state.smartCleanup,
                                           earlyCloudCleanup: $state.earlyCloudCleanup)
                    if let notice = state.lastCleanupNotice {
                        Text(notice).font(.caption).foregroundStyle(.secondary)
                    }
                }

                section {
                    Toggle("Launch at login", isOn: $loginEnabled)
                        .onChange(of: loginEnabled) { _, enabled in
                            guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
                            do {
                                if enabled { try SMAppService.mainApp.register() }
                                else { try SMAppService.mainApp.unregister() }
                                loginError = SMAppService.mainApp.status == .requiresApproval ? "Approve lisan in System Settings → General → Login Items." : nil
                            } catch {
                                loginError = error.localizedDescription
                                loginEnabled = SMAppService.mainApp.status == .enabled
                            }
                        }
                    if let loginError { Text(loginError).font(.system(size: 11)).foregroundStyle(.secondary) }
                }

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.shield").foregroundStyle(colors.primary)
                    Text("Audio stays on this Mac. Enabling OpenRouter sends the transcript and editing instructions for post-processing.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                section("Your notes") {
                    NoteSettings(store: state.notes)
                }
                #if VOICEBAR_PREVIEW
                Text("UI PREVIEW · Speech recognition is not included in this build.")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(colors.primary)
                #endif
            }.frame(maxWidth: 740).frame(maxWidth: .infinity).padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.surface)
        .foregroundStyle(colors.text)
        .buttonStyle(MaterialButtonStyle())
        .toggleStyle(MaterialSwitchStyle())
        .tint(colors.primary)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshPermissions()
            loginEnabled = SMAppService.mainApp.status == .enabled
        }
    }

    private func section<Content: View>(_ title: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        MaterialSettingsCard(title: title, content: content)
    }
    private func permissionRow(_ title: String, subtitle: String, buttonTitle: String = "Open Settings", action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button(buttonTitle, action: action)
        }
    }
}
