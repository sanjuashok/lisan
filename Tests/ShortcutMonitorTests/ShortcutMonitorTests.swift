import AppKit
import CoreGraphics
import XCTest
import VoiceBarCore
@testable import VoiceBar

@MainActor
final class ShortcutMonitorTests: XCTestCase {
    // Feed the same Core Graphics events delivered to the production callback.
    // Nothing is posted to the user's keyboard session.
    private func sendFn(_ down: Bool, to monitor: ShortcutMonitor) throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: down))
        event.type = .flagsChanged
        event.flags = down ? .maskSecondaryFn : []
        monitor.receiveSessionEvent(.flagsChanged, event: event)
    }

    private func drainKeyboardQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testTwoFnHoldsDeliveredBySessionListenerAlone() async throws {
        let monitor = ShortcutMonitor()
        var transitions: [Bool] = []
        monitor.onHold = { held, scope in
            XCTAssertEqual(scope, .system)
            transitions.append(held)
        }
        for down in [true, false, true, false] {
            try sendFn(down, to: monitor)
        }
        await drainKeyboardQueue()
        XCTAssertEqual(transitions, [true, false, true, false])
    }

    func testInterruptionDropsUndeliveredFnPress() async throws {
        let monitor = ShortcutMonitor()
        var transitions: [Bool] = []
        monitor.onHold = { held, _ in transitions.append(held) }
        try sendFn(true, to: monitor)
        monitor.receiveSessionEvent(.tapDisabledByTimeout, event: try XCTUnwrap(CGEvent(source: nil)))
        await drainKeyboardQueue()
        XCTAssertEqual(transitions, [])
    }

    func testFirstFnHoldAfterTapInterruption() async throws {
        for reason in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
            let monitor = ShortcutMonitor()
            var actions: [String] = []
            monitor.onHold = { held, _ in actions.append(held ? "start" : "finish") }
            monitor.onCancel = { actions.append("cancel") }
            try sendFn(true, to: monitor)
            await drainKeyboardQueue()

            let notification = try XCTUnwrap(CGEvent(source: nil))
            monitor.receiveSessionEvent(reason, event: notification)
            // Both new edges can arrive before the deferred cancellation runs.
            try sendFn(true, to: monitor)
            try sendFn(false, to: monitor)
            await drainKeyboardQueue()
            XCTAssertEqual(actions, ["start", "cancel", "start", "finish"], "Reason: \(reason)")
        }
    }
    private func sendKey(_ key: UInt16, down: Bool, flags: CGEventFlags = [], repeat repeating: Bool = false,
                         to monitor: ShortcutMonitor, canConsume: Bool = true) throws -> Bool {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
        return monitor.receiveSessionEvent(down ? .keyDown : .keyUp, event: event, canConsume: canConsume)
    }

    func testCustomShortcutConsumesKeyAndRepeatsAndRetainsOrigin() async throws {
        let monitor = ShortcutMonitor()
        let chord = WakeShortcut(modifiers: [.command, .shift], keyCode: 0, keyLabel: "A")
        monitor.shortcuts = [.function, chord]
        var origins: [WakeShortcut] = []
        monitor.onHold = { _, _ in
            if let shortcut = monitor.deliveredShortcut { origins.append(shortcut) }
        }
        let flags: CGEventFlags = [.maskCommand, .maskShift]
        XCTAssertFalse(try sendKey(0, down: true, flags: .maskCommand, to: monitor))
        XCTAssertTrue(try sendKey(0, down: true, flags: flags, to: monitor))
        XCTAssertTrue(try sendKey(0, down: true, flags: flags, repeat: true, to: monitor))
        XCTAssertTrue(try sendKey(0, down: false, flags: flags, to: monitor))
        try sendFn(true, to: monitor)
        try sendFn(false, to: monitor)
        await drainKeyboardQueue()
        XCTAssertEqual(origins, [chord, chord, .function, .function])
    }

    func testSlackActionRecognizedWhileMainThreadIsBusy() async throws {
        // Emulate a Fn + S press while the main thread is busy targeting an editor.
        // The letter event can lack secondaryFn even though physical Fn is still held.
        var sequence: [String] = []
        let input = ShortcutInput(shortcuts: [.function], actionKeys: [1], recording: false) { output in
            switch output {
            case .hold(let down, _, _, _): sequence.append(down ? "start" : "finish")
            case .action(let code): sequence.append("action \(code)")
            default: break
            }
        }
        let matched = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = input.receive(.flagsChanged, key: 63, modifiers: .function, isRepeat: false, scope: .system, canConsume: true)
            let swallowed = input.receive(.keyDown, key: 1, modifiers: [], isRepeat: false, scope: .system, canConsume: true)
            _ = input.receive(.keyUp, key: 1, modifiers: [], isRepeat: false, scope: .system, canConsume: true)
            _ = input.receive(.flagsChanged, key: 63, modifiers: [], isRepeat: false, scope: .system, canConsume: true)
            if swallowed { matched.signal() }
        }
        XCTAssertEqual(matched.wait(timeout: .now() + 2), .success)
        await drainKeyboardQueue()
        XCTAssertEqual(sequence, ["start", "action 1"])
    }

    func testControlCommandSAfterReconnectAndSubsequentDictation() async {
        let chord = WakeShortcut(modifiers: [.control, .command])
        var sequence: [String] = []
        let input = ShortcutInput(shortcuts: [.function, chord], actionKeys: [1], recording: false) { output in
            switch output {
            case .hold(let down, _, _, _): sequence.append(down ? "start" : "finish")
            case .action(let code): sequence.append("action \(code)")
            default: break
            }
        }
        func send(_ event: WakeKeyEvent, _ key: UInt16, _ flags: ShortcutModifiers) -> Bool {
            input.receive(event, key: key, modifiers: flags, isRepeat: false, scope: .system, canConsume: true)
        }
        XCTAssertFalse(send(.keyDown, 1, .command))
        XCTAssertFalse(send(.keyDown, 1, [.control, .command, .shift]))
        XCTAssertTrue(send(.keyDown, 1, [.control, .command]))
        XCTAssertTrue(send(.keyUp, 1, [.control, .command]))
        _ = send(.flagsChanged, 55, .control)
        _ = send(.flagsChanged, 55, [.control, .command])
        _ = send(.flagsChanged, 59, .command)
        await drainKeyboardQueue()
        XCTAssertEqual(sequence, ["action 1", "start", "finish"])
    }

    func testRetiredListenerCannotDeliverOldEventsOrConsumeNewOnes() async {
        let input = ShortcutInput(shortcuts: [.function], actionKeys: [1], recording: false) { _ in
            XCTFail("A replaced listener delivered a stale event.")
        }
        _ = input.receive(.flagsChanged, key: 63, modifiers: .function, isRepeat: false, scope: .system, canConsume: true)
        input.retire()
        XCTAssertFalse(input.receive(.keyDown, key: 1, modifiers: .function, isRepeat: false, scope: .system, canConsume: true))
        await drainKeyboardQueue()
    }

    func testActionFiresOnceAndConsumesReleaseAfterWakeKeyIsReleased() async throws {
        let monitor = ShortcutMonitor()
        monitor.actionKeys = [1]
        var sequence: [String] = []
        monitor.onHold = { down, _ in sequence.append(down ? "hold" : "release") }
        monitor.onAction = { key in sequence.append("action \(key)") }
        try sendFn(true, to: monitor)
        XCTAssertFalse(try sendKey(2, down: true, flags: .maskSecondaryFn, to: monitor))
        XCTAssertFalse(try sendKey(1, down: true, flags: [.maskSecondaryFn, .maskCommand], to: monitor))
        XCTAssertFalse(try sendKey(1, down: false, flags: [.maskSecondaryFn, .maskCommand], to: monitor))
        XCTAssertTrue(try sendKey(1, down: true, flags: .maskSecondaryFn, to: monitor))
        XCTAssertTrue(try sendKey(1, down: true, flags: .maskSecondaryFn, repeat: true, to: monitor))
        try sendFn(false, to: monitor)
        XCTAssertTrue(try sendKey(1, down: false, to: monitor))
        XCTAssertFalse(try sendKey(1, down: true, to: monitor))
        await drainKeyboardQueue()
        XCTAssertEqual(sequence, ["hold", "action 1"])
    }

    func testModifierPrefixAmbiguityIsRejectedInEitherOrder() {
        let fnS = WakeShortcut(modifiers: .function, keyCode: 1, keyLabel: "S")
        XCTAssertTrue(fnS.conflicts(with: .function))
        XCTAssertTrue(WakeShortcut.function.conflicts(with: fnS))
        XCTAssertFalse(WakeShortcut.controlOptionSpace.conflicts(with: fnS))
    }

    func testActionDuringCustomHoldSwallowsActionAndBothKeyUps() async throws {
        let monitor = ShortcutMonitor()
        monitor.shortcuts = [.controlOptionSpace]
        monitor.actionKeys = [1]
        var sequence: [String] = []
        monitor.onHold = { down, _ in sequence.append(down ? "hold" : "release") }
        monitor.onAction = { _ in sequence.append("action") }
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate]
        XCTAssertTrue(try sendKey(49, down: true, flags: modifiers, to: monitor))
        XCTAssertTrue(try sendKey(1, down: true, flags: modifiers, to: monitor))
        XCTAssertTrue(try sendKey(1, down: false, flags: modifiers, to: monitor))
        XCTAssertTrue(try sendKey(49, down: false, flags: modifiers, to: monitor))
        await drainKeyboardQueue()
        XCTAssertEqual(sequence, ["hold", "action"])
    }

    func testPassiveTapAndShortcutRecorderDoNotTriggerLetterBindings() async throws {
        let monitor = ShortcutMonitor()
        monitor.shortcuts = [.function, .controlOptionSpace]
        monitor.actionKeys = [1]
        var edges: [Bool] = []
        monitor.onHold = { down, _ in edges.append(down) }
        monitor.onAction = { _ in XCTFail("A passive or suspended listener cannot launch an action") }
        XCTAssertFalse(try sendKey(49, down: true, flags: [.maskControl, .maskAlternate],
                                   to: monitor, canConsume: false))
        try sendFn(true, to: monitor)
        XCTAssertFalse(try sendKey(1, down: true, flags: .maskSecondaryFn, to: monitor, canConsume: false))
        try sendFn(false, to: monitor)
        await drainKeyboardQueue()
        monitor.isRecordingShortcut = true
        try sendFn(true, to: monitor)
        try sendFn(false, to: monitor)
        monitor.isRecordingShortcut = false
        await drainKeyboardQueue()
        XCTAssertEqual(edges, [true, false])
    }

    func testLisanPasteBypassesAnIdenticalWakeBinding() async throws {
        let monitor = ShortcutMonitor()
        monitor.shortcuts = [WakeShortcut(modifiers: .command, keyCode: 9, keyLabel: "V")]
        monitor.onHold = { _, _ in XCTFail("Lisan's paste cannot start another recording") }
        for down in [true, false] {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down))
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: ShortcutMonitor.pasteEventMarker)
            XCTAssertFalse(monitor.receiveSessionEvent(down ? .keyDown : .keyUp, event: event, canConsume: true))
        }
        await drainKeyboardQueue()
    }

    func testShortcutRecorderWaitsForReleaseAndAcceptsModifierOnly() throws {
        let view = KeyCaptureView.CaptureView()
        var recorded: [WakeShortcut] = []
        var cancelled = false
        view.callbacks = KeyCaptureView(preview: { _ in }, cancel: { cancelled = true }, finish: { recorded.append($0) })
        func send(_ type: NSEvent.EventType, _ key: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                       timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                                       charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
            view.record(event)
        }
        try send(.flagsChanged, 59, .control)
        try send(.flagsChanged, 58, [.control, .option])
        try send(.keyDown, 49, [.control, .option])
        try send(.keyUp, 49, [.control, .option])
        XCTAssertTrue(recorded.isEmpty)
        try send(.flagsChanged, 58, .control)
        try send(.flagsChanged, 59)
        try send(.flagsChanged, 63, .function)
        try send(.flagsChanged, 63)
        XCTAssertEqual(recorded, [.controlOptionSpace, .function])
        try send(.keyDown, 53)
        XCTAssertTrue(cancelled)
    }

    func testShortcutPreferencesMigrateLegacyAndRoundTripTwoPhysicalChords() throws {
        let suite = "lisan-shortcut-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(WakeShortcut.load(from: defaults), [.function])
        defaults.set("controlOptionSpace", forKey: "shortcut")
        XCTAssertEqual(WakeShortcut.load(from: defaults), [.controlOptionSpace])
        let chord = WakeShortcut(modifiers: [.control, .shift], keyCode: 2, keyLabel: "D")
        let duplicate = WakeShortcut(modifiers: [.control, .shift], keyCode: 2, keyLabel: "Different layout")
        WakeShortcut.save([chord, duplicate, .function, .controlOptionSpace], to: defaults)
        XCTAssertEqual(WakeShortcut.load(from: defaults), [chord, .function])
    }

}
