import AppKit
import ApplicationServices

/// Accessed exclusively on the main run loop, including the AX callback.
@MainActor
final class PasteObservation {
    private var observer: AXObserver?
    private let element: AXUIElement
    private let expected: String
    private let onMatch: () -> Void
    private(set) var observed: Double?
    private var armed = false

    init(pid: pid_t, element: AXUIElement, expected: String, onMatch: @escaping () -> Void) {
        self.onMatch = onMatch
        self.element = element
        self.expected = expected
        var candidate: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<PasteObservation>.fromOpaque(context).takeUnretainedValue().check()
            }
        }, &candidate)
        guard status == .success, let candidate,
              AXObserverAddNotification(candidate, element, kAXValueChangedNotification as CFString,
                                        Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        observer = candidate
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), .commonModes)
    }

    func arm() { armed = true }

    func check() {
        guard armed, observed == nil else { return }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
           value as? String == expected {
            observed = HostClock.now
            onMatch()
        }
    }

    func stop() {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        AXObserverRemoveNotification(observer, element, kAXValueChangedNotification as CFString)
        self.observer = nil
    }
}
