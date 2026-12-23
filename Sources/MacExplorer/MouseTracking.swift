import AppKit

enum MouseTracking {
    /// NSTableView (including NSOutlineView) enters a private tracking loop while
    /// deciding whether a click starts a drag. A release lost during activation
    /// leaves that loop waiting for the *next* click's up, blocking even scrolls.
    /// Keep native drag/selection behavior and repair only an unpaired press.
    static func trackTablePress(_ down: NSEvent, perform: () -> Void) {
        guard down.type == .leftMouseDown, let window = down.window else {
            perform()
            return
        }
        var observedRelease = false
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else {
                observedRelease = false
                return
            }
            // The physical button state can change before AppKit queues the up.
            guard observedRelease else { observedRelease = true; return }
            let pending = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                          until: .distantPast, inMode: .eventTracking, dequeue: false)
            guard pending == nil || pending?.type == .leftMouseDown,
                  let up = NSEvent.mouseEvent(with: .leftMouseUp, location: down.locationInWindow,
                      modifierFlags: down.modifierFlags, timestamp: ProcessInfo.processInfo.systemUptime,
                      windowNumber: window.windowNumber, context: nil, eventNumber: down.eventNumber,
                      clickCount: down.clickCount, pressure: 0) else { return }
            timer.invalidate()
            InputDiagnostics.log("Recovered missing table mouse-up")
            NSApp.postEvent(up, atStart: true)
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate() }
        perform()
    }

    /// A mouse-up can be lost when another application or a system panel takes
    /// over a gesture. Never leave our custom tracking loops waiting forever.
    static func nextEvent(in window: NSWindow) -> NSEvent? {
        while window.isVisible {
            if let event = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: Date(timeIntervalSinceNow: 0.1),
                inMode: .eventTracking,
                dequeue: true
            ) {
                return event
            }
            if NSEvent.pressedMouseButtons & 1 == 0 { return nil }
        }
        return nil
    }
}
