import SwiftUI
import AppKit

/// Only installed on screens with a back destination. Horizontal scroll views retain their gestures.
struct BackSwipeHandler: NSViewRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> BackSwipeMonitor {
        let view = BackSwipeMonitor()
        view.enabled = enabled
        view.action = action
        return view
    }

    func updateNSView(_ view: BackSwipeMonitor, context: Context) {
        view.enabled = enabled
        view.action = action
    }

    static func qualifies(horizontal: CGFloat, vertical: CGFloat, horizontalScrollView: Bool) -> Bool {
        !horizontalScrollView && horizontal >= 65 && horizontal > abs(vertical) * 2
    }
}

final class BackSwipeMonitor: NSView {
    var enabled = true
    var action: (() -> Void)?
    private var monitor: Any?
    private var horizontal: CGFloat = 0
    private var vertical: CGFloat = 0
    private var tracking = false
    private var blocked = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
            guard let self, self.enabled, event.window === self.window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            if event.type == .swipe {
                guard event.deltaX > 0, !self.overHorizontalScroll(event) else { return event }
                self.action?()
                return nil
            }
            guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return event }
            if event.phase.contains(.began) {
                self.horizontal = 0; self.vertical = 0
                self.blocked = self.overHorizontalScroll(event)
                self.tracking = true
            }
            guard self.tracking else { return event }
            if event.phase.contains(.cancelled) { self.tracking = false; return event }
            self.horizontal += event.scrollingDeltaX
            self.vertical += abs(event.scrollingDeltaY)
            if event.phase.contains(.ended) {
                self.tracking = false
                if BackSwipeHandler.qualifies(horizontal: self.horizontal, vertical: self.vertical, horizontalScrollView: self.blocked) {
                    self.action?()
                    return nil
                }
            }
            return event
        }
    }

    private func overHorizontalScroll(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView else { return false }
        var view = content.hitTest(content.convert(event.locationInWindow, from: nil))
        while let current = view {
            if let scroll = current as? NSScrollView,
               let document = scroll.documentView,
               document.frame.width > scroll.contentSize.width + 2 {
                return true
            }
            view = current.superview
        }
        return false
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
