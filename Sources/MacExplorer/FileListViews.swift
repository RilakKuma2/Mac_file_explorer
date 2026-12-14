import AppKit

struct ZoomScrollStepResolver {
    private var accumulator: CGFloat = 0
    private var lastStepTimestamp = -Double.infinity
    private var lastDirection = 0

    mutating func consume(
        delta: CGFloat,
        precise: Bool,
        timestamp: TimeInterval
    ) -> Int? {
        guard delta.isFinite, delta != 0 else { return nil }
        let incomingDirection = delta > 0 ? 1 : -1
        if !precise {
            // A traditional wheel event is a notch, regardless of the numeric
            // scale chosen by a mouse utility. LinearMouse can emit small
            // asymmetric values, so magnitude must not make only one direction
            // work. Cap bursty synthetic streams without delaying a reversal.
            accumulator = 0
            guard incomingDirection != lastDirection
                    || timestamp - lastStepTimestamp >= 0.05 else { return nil }
            lastStepTimestamp = timestamp
            lastDirection = incomingDirection
            return incomingDirection
        }
        if accumulator != 0,
           (accumulator > 0 ? 1 : -1) != incomingDirection {
            // A small tail from the previous direction must not cancel the
            // first notch after the user reverses the wheel.
            accumulator = 0
        }
        accumulator += delta
        let threshold: CGFloat = 0.08
        guard abs(accumulator) >= threshold else { return nil }

        if incomingDirection == lastDirection,
           timestamp - lastStepTimestamp < 0.09 {
            accumulator = incomingDirection > 0 ? threshold : -threshold
            return nil
        }

        accumulator = 0
        lastStepTimestamp = timestamp
        lastDirection = incomingDirection
        return incomingDirection
    }
}

final class FileListStateOverlayView: NSView {
    var drawsBackground = true { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        if drawsBackground {
            NSColor.controlBackgroundColor.setFill()
            dirtyRect.fill()
        }
        super.draw(dirtyRect)
    }

    // Keep empty/loading/error surfaces behaving like Explorer's folder
    // background: contextual menus and blank-area clicks still reach the view.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ZoomScrollView: NSScrollView {
    var onCommandScroll: ((CGFloat, Bool) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            onCommandScroll?(event.scrollingDeltaY, event.hasPreciseScrollingDeltas)
            return
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }
}

final class FileCollectionView: NSCollectionView {
    weak var keyDelegate: FileTableViewKeyDelegate?
    var onCommandScroll: ((CGFloat, Bool) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    var onDoubleClick: ((IndexPath) -> Void)?
    var onMarqueeSelectionChanged: (() -> Void)?
    var onBlankClick: (() -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onShiftClick: ((IndexPath, Bool) -> Bool)?
    var onSelectionAnchorChanged: ((IndexPath) -> Void)?

    private var pendingSingleClick: IndexPath?
    private var marqueeRect: NSRect? {
        didSet {
            if let oldValue { setNeedsDisplay(oldValue.insetBy(dx: -2, dy: -2)) }
            if let marqueeRect { setNeedsDisplay(marqueeRect.insetBy(dx: -2, dy: -2)) }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            onCommandScroll?(event.scrollingDeltaY, event.hasPreciseScrollingDeltas)
            return
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pendingSingleClick = nil
        let clickedPath = indexPathForItem(at: point)
        if let clickedPath {
            if event.modifierFlags.contains(.shift),
               onShiftClick?(clickedPath, event.modifierFlags.contains(.command)) == true {
                return
            }
            // Keep every selected item available to AppKit until the gesture is resolved.
            if event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .control]).isEmpty,
               selectionIndexPaths.count > 1, selectionIndexPaths.contains(clickedPath) {
                pendingSingleClick = clickedPath
            }
            super.mouseDown(with: event)
            if !event.modifierFlags.contains(.shift) {
                onSelectionAnchorChanged?(clickedPath)
            }
            if event.clickCount == 2 { onDoubleClick?(clickedPath) }
            return
        }

        performLiveMarqueeSelection(startingAt: point, event: event)
    }

    override func mouseDragged(with event: NSEvent) {
        pendingSingleClick = nil
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = pendingSingleClick
        pendingSingleClick = nil
        super.mouseUp(with: event)
        guard let clicked, selectionIndexPaths.count > 1, selectionIndexPaths.contains(clicked),
              indexPathForItem(at: convert(event.locationInWindow, from: nil)) == clicked else { return }
        selectionIndexPaths = [clicked]
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let marqueeRect, marqueeRect.intersects(dirtyRect) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        marqueeRect.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.72).setStroke()
        let border = NSBezierPath(rect: marqueeRect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func performLiveMarqueeSelection(startingAt startPoint: NSPoint, event: NSEvent) {
        window?.makeFirstResponder(self)
        let extendsSelection = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        let originalSelection = extendsSelection ? selectionIndexPaths : []
        if !extendsSelection { selectionIndexPaths = [] }

        var selectionChanged = !extendsSelection
        var dragged = false
        while let window, let nextEvent = MouseTracking.nextEvent(in: window) {
            if nextEvent.type == .leftMouseUp { break }

            autoscroll(with: nextEvent)
            let currentPoint = convert(nextEvent.locationInWindow, from: nil)
            if hypot(currentPoint.x - startPoint.x, currentPoint.y - startPoint.y) >= 3 {
                dragged = true
            }
            let rect = NSRect(
                x: min(startPoint.x, currentPoint.x),
                y: min(startPoint.y, currentPoint.y),
                width: abs(currentPoint.x - startPoint.x),
                height: abs(currentPoint.y - startPoint.y)
            )
            marqueeRect = rect

            let hits = Set(
                (collectionViewLayout?.layoutAttributesForElements(in: rect) ?? [])
                    .filter { $0.representedElementCategory == .item }
                    .compactMap(\.indexPath)
            )
            let updated = originalSelection.union(hits)
            if updated != selectionIndexPaths {
                selectionIndexPaths = updated
                selectionChanged = true
            }
            window.displayIfNeeded()
        }

        marqueeRect = nil
        if selectionChanged { onMarqueeSelectionChanged?() }
        if !dragged, !extendsSelection, event.clickCount == 1 {
            onBlankClick?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
        if [123, 124, 125, 126].contains(event.keyCode),
           !event.modifierFlags.contains(.shift),
           let selected = selectionIndexPaths.sorted(by: {
               $0.section == $1.section ? $0.item < $1.item : $0.section < $1.section
           }).first {
            onSelectionAnchorChanged?(selected)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let path = indexPathForItem(at: point), !selectionIndexPaths.contains(path) {
            selectionIndexPaths = [path]
            onSelectionAnchorChanged?(path)
        } else if indexPathForItem(at: point) == nil {
            selectionIndexPaths = []
        }
        return super.menu(for: event)
    }
}
