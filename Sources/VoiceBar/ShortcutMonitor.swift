import AppKit
import OSLog
import VoiceBarCore

extension ShortcutModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.function) { insert(.function) }
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

@MainActor
final class ShortcutMonitor {
    enum Scope { case local, global, system }
    nonisolated static let pasteEventMarker: Int64 = 0x4C4953414E

    var shortcuts: [WakeShortcut] = [.function] {
        didSet { if shortcuts != oldValue { configurationChanged() } }
    }
    var actionKeys: Set<UInt16> = [] {
        didSet { if oldValue != actionKeys { configurationChanged() } }
    }
    var isRecordingShortcut = false {
        didSet { if oldValue != isRecordingShortcut { reset() } }
    }

    private(set) var deliveredShortcut: WakeShortcut?
    private(set) var deliveredEventTime: Double?
    private(set) var canSuppressGlobalKeys = false
    var onAction: ((UInt16) -> Void)?
    var onHold: ((Bool, Scope) -> Void)?
    var onCancel: (() -> Void)?
    var onModifierEvent: ((Int64, Bool, Scope) -> Void)?

    private lazy var input = makeInput()
    private let logger = Logger(subsystem: "app.lisan.mac", category: "Shortcuts")
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var sessionTap: CFMachPort?
    private var wasTrusted = false
    private let eventMask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
    private var needsActiveTap: Bool { !actionKeys.isEmpty || shortcuts.contains { $0.keyCode != nil } }

    var needsRepair: Bool {
        guard let sessionTap else { return AXIsProcessTrusted() || CGPreflightListenEventAccess() }
        if !CFMachPortIsValid(sessionTap) || !CGEvent.tapIsEnabled(tap: sessionTap) { return true }
        return needsActiveTap && AXIsProcessTrusted() != canSuppressGlobalKeys
    }

    func start(reinstall: Bool = false) -> Bool {
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.receiveAppEvent(event, scope: .local) ?? false }
                return handled ? nil : event
            }
        }
        let trusted = AXIsProcessTrusted()
        defer { wasTrusted = trusted }
        guard trusted || CGPreflightListenEventAccess() else {
            if reinstall || sessionTap != nil || globalMonitor != nil { reset() }
            removeSessionTap()
            removeGlobalMonitor()
            return false
        }
        if let tap = sessionTap, !CFMachPortIsValid(tap) || !CGEvent.tapIsEnabled(tap: tap) {
            logger.notice("Reconnecting a disabled shortcut listener")
            removeSessionTap()
            reset()
        }
        if reinstall || (wasTrusted && !trusted && canSuppressGlobalKeys) {
            removeSessionTap()
            reset()
        }
        if needsActiveTap && trusted && !canSuppressGlobalKeys {
            installSessionTap(active: true)
        }
        if sessionTap == nil { installSessionTap(active: false) }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask) { [weak self] event in
                _ = MainActor.assumeIsolated { self?.receiveAppEvent(event, scope: .global) }
            }
        }
        return sessionTap != nil || globalMonitor != nil
    }

    func stop() {
        removeSessionTap()
        removeGlobalMonitor()
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        reset()
    }

    private func configurationChanged() {
        if localMonitor != nil { _ = start(reinstall: true) }
        else { reset() }
    }

    func reset() {
        input.configure(shortcuts: shortcuts, actionKeys: actionKeys, recording: isRecordingShortcut)
        deliveredShortcut = nil
        onCancel?()
    }

    private func makeInput() -> ShortcutInput {
        ShortcutInput(shortcuts: shortcuts, actionKeys: actionKeys, recording: isRecordingShortcut) { [weak self] event in
            guard let self else { return }
            switch event {
            case let .modifier(key, fn, scope): self.onModifierEvent?(Int64(key), fn, scope)
            case let .hold(down, chord, scope, time):
                self.deliveredEventTime = time
                self.deliveredShortcut = chord
                self.onHold?(down, scope)
                if !down { self.deliveredShortcut = nil }
            case let .action(key):
                self.deliveredShortcut = nil
                self.onAction?(key)
            case .cancel:
                self.deliveredShortcut = nil
                self.onCancel?()
            }
        }
    }

    private func removeGlobalMonitor() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
    }

    private func installSessionTap(active: Bool) {
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let next = makeInput()
        next.canConsumeGlobal = active
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: active ? .defaultTap : .listenOnly, eventsOfInterest: CGEventMask(mask),
            callback: handleShortcutTap, userInfo: Unmanaged.passUnretained(next).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }

        if deliveredShortcut != nil { reset() }
        removeSessionTap()
        input.retire()
        input = next
        next.tap = tap
        sessionTap = tap
        canSuppressGlobalKeys = active
        logger.notice("Installed shortcut listener; active=\(active, privacy: .public)")
        // The input callback must still see an action key while the main thread
        // queries another app's AX tree.
        let thread = Thread { next.run(source: source) }
        thread.name = "Lisan keyboard listener"
        thread.qualityOfService = .userInteractive
        thread.start()
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeSessionTap() {
        if let sessionTap {
            input.retire()
            CFMachPortInvalidate(sessionTap)
            input = makeInput()
        }
        sessionTap = nil
        canSuppressGlobalKeys = false
    }

    @discardableResult
    func receiveSessionEvent(_ type: CGEventType, event: CGEvent, canConsume: Bool = false) -> Bool {
        input.receiveSessionEvent(type, event: event, canConsume: canConsume)
    }

    private func receiveAppEvent(_ event: NSEvent, scope: Scope) -> Bool {
        guard sessionTap == nil, event.cgEvent?.getIntegerValueField(.eventSourceUserData) != ShortcutMonitor.pasteEventMarker else { return false }
        let input: WakeKeyEvent
        switch event.type {
        case .flagsChanged: input = .flagsChanged
        case .keyDown: input = .keyDown
        case .keyUp: input = .keyUp
        default: return false
        }
        return self.input.receive(input, key: event.keyCode, modifiers: ShortcutModifiers(event.modifierFlags),
                       isRepeat: input == .keyDown && event.isARepeat, scope: scope, canConsume: scope == .local, time: event.timestamp)
    }

}

private func handleShortcutTap(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                               _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let input = Unmanaged<ShortcutInput>.fromOpaque(context).takeUnretainedValue()
    return input.receiveSessionEvent(type, event: event, canConsume: input.canConsumeGlobal)
        ? nil : Unmanaged.passUnretained(event)
}

// Accessed by the event tap thread and by main-thread AppKit fallbacks.
// Only key matching and queueing run under the lock. App code runs on main.
final class ShortcutInput: @unchecked Sendable {
    enum Output {
        case modifier(UInt16, Bool, ShortcutMonitor.Scope)
        case hold(Bool, WakeShortcut?, ShortcutMonitor.Scope, Double)
        case action(UInt16)
        case cancel
    }

    private let lock = NSLock()
    private var shortcuts: [WakeShortcut]
    private var actionKeys: Set<UInt16>
    private var isRecordingShortcut: Bool
    private var recognizer = ShortcutRecognizer()
    private var actionPerformed = false
    private var swallowedKeys = Set<UInt16>()
    private var generation: UInt64 = 0
    private var retired = false
    private var runLoop: CFRunLoop?
    private let deliver: @MainActor (Output) -> Void
    // Set before the tap thread starts.
    var tap: CFMachPort?
    var canConsumeGlobal = false

    init(shortcuts: [WakeShortcut], actionKeys: Set<UInt16>, recording: Bool,
         deliver: @escaping @MainActor (Output) -> Void) {
        self.shortcuts = shortcuts
        self.actionKeys = actionKeys
        self.isRecordingShortcut = recording
        self.deliver = deliver
    }

    func configure(shortcuts: [WakeShortcut], actionKeys: Set<UInt16>, recording: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.shortcuts = shortcuts
        self.actionKeys = actionKeys
        isRecordingShortcut = recording
        invalidatePendingEvents()
    }

    func retire() {
        lock.lock(); defer { lock.unlock() }
        retired = true
        invalidatePendingEvents()
        if let runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(runLoop)
        }
    }

    func run(source: CFRunLoopSource) {
        let loop = CFRunLoopGetCurrent()!
        let ready = lock.withLock {
            guard !retired else { return false }
            runLoop = loop
            CFRunLoopAddSource(loop, source, .defaultMode)
            return true
        }
        if ready {
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .defaultMode)
            lock.withLock { runLoop = nil }
        }
    }

    private func invalidatePendingEvents() {
        recognizer.reset()
        actionPerformed = false
        generation &+= 1
    }

    func receiveSessionEvent(_ type: CGEventType, event: CGEvent, canConsume: Bool) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock(); defer { lock.unlock() }
            guard !retired else { return false }
            invalidatePendingEvents()
            swallowedKeys.removeAll()
            enqueue(.cancel)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != ShortcutMonitor.pasteEventMarker else { return false }
        let input: WakeKeyEvent
        switch type {
        case .flagsChanged: input = .flagsChanged
        case .keyDown: input = .keyDown
        case .keyUp: input = .keyUp
        default: return false
        }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        return receive(input, key: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                       modifiers: ShortcutModifiers(flags), isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                       scope: .system, canConsume: canConsume, time: Double(event.timestamp) / 1e9)
    }

    func receive(_ event: WakeKeyEvent, key: UInt16, modifiers: ShortcutModifiers, isRepeat: Bool,
                         scope: ShortcutMonitor.Scope, canConsume: Bool, time: Double = HostClock.now) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !retired else { return false }
        let previouslySwallowed = swallowedKeys.contains(key)
        if event == .keyUp { swallowedKeys.remove(key) }
        if event == .keyDown && !isRepeat { swallowedKeys.remove(key) } // Recover from a lost key-up.
        guard !isRecordingShortcut else { return false }
        if event == .flagsChanged {
            enqueue(.modifier(key, modifiers.contains(.function), scope))
        }
        if event == .keyDown && key == 53 {
            invalidatePendingEvents()
            enqueue(.cancel)
            return false
        }

        let prior = recognizer.active
        // A passive listener can't keep a custom key out of the user's document.
        let eligible = canConsume ? shortcuts : shortcuts.filter { $0.keyCode == nil }
        let isActionKey = canConsume && actionKeys.contains(key)
        let transition = recognizer.receive(event, keyCode: key, modifiers: modifiers,
                                            isRepeat: isRepeat, shortcuts: eligible, isActionKey: isActionKey)
        if let transition {
            let chord = transition ? recognizer.active : prior
            let startsWithAction = transition && event == .keyDown && chord?.keyCode == nil
            if !startsWithAction && (transition || !actionPerformed) {
                enqueue(.hold(transition, chord, scope, time))
            }
            actionPerformed = false
        }
        if event == .keyUp || isRepeat { return canConsume && previouslySwallowed }
        guard canConsume, event == .keyDown, let active = recognizer.active else { return false }
        if key == active.keyCode {
            swallowedKeys.insert(key)
            return true
        }
        if isActionKey, recognizer.physicalModifiers(modifiers) == active.modifiers {
            swallowedKeys.insert(key)
            if !actionPerformed {
                actionPerformed = true
                enqueue(.action(key))
            }
            return true
        }
        return false
    }

    private func enqueue(_ event: Output) {
        let queuedGeneration = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lock.withLock({ self.generation == queuedGeneration }) else { return }
            self.deliver(event)
        }
    }
}
