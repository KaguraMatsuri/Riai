import SwiftUI

struct WindowZoom {
    private var saved: (normal: NSRect, maximized: NSRect)?
    private var target: NSRect?
    private(set) var animationID = 0

    mutating func nextFrame(current: NSRect, visible: NSRect, animated: Bool = false) -> NSRect {
        // Reverse from the pending destination. The in-between frame must
        // never replace the original size, even if completions arrive late.
        let frame = destination(current: target ?? current, visible: visible)
        animationID += 1
        target = animated ? frame : nil
        return frame
    }

    mutating func finish(_ id: Int) {
        if id == animationID { target = nil }
    }

    private mutating func destination(current: NSRect, visible: NSRect) -> NSRect {
        let close: (NSRect, NSRect) -> Bool = { a, b in
            abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 &&
            abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
        }
        if let saved, close(current, saved.maximized) || close(current, visible) {
            self.saved = nil
            if close(visible, saved.maximized) { return saved.normal }
            // The display or its available area may have changed while maximized.
            let width = min(saved.normal.width, visible.width)
            let height = min(saved.normal.height, visible.height)
            return NSRect(x: min(max(saved.normal.minX, visible.minX), visible.maxX - width),
                          y: min(max(saved.normal.minY, visible.minY), visible.maxY - height),
                          width: width, height: height)
        }
        if close(current, visible) {
            // A maximized window restored by the OS has no in-process normal frame.
            return visible.insetBy(dx: visible.width * 0.09, dy: visible.height * 0.09).integral
        }
        saved = (current, visible)
        return visible
    }
}

struct TitleBarDoubleClick: NSViewRepresentable {
    static let titleItemID = "Riai.conversationTitle"
    func makeNSView(context: Context) -> Receiver { Receiver() }
    func updateNSView(_ nsView: Receiver, context: Context) {}
    static func dismantleNSView(_ nsView: Receiver, coordinator: ()) { nsView.stop() }

    final class Receiver: NSView {
        private var monitor: Any?
        private var zoom = WindowZoom()
        private var consumedDown = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                guard let self, self.handle(event) else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            consumedDown = false
            zoom.finish(zoom.animationID)
        }

        func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            if event.type == .leftMouseUp {
                defer { consumedDown = false }
                return consumedDown
            }
            consumedDown = false
            guard event.type == .leftMouseDown, event.clickCount > 0, event.clickCount.isMultiple(of: 2),
                  !window.styleMask.contains(.fullScreen), window.attachedSheet == nil,
                  let screen = window.screen, isTitleBar(event.locationInWindow, in: window) else { return false }
            consumedDown = true
            let animated = window.isVisible && window.occlusionState.contains(.visible)
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let frame = zoom.nextFrame(current: window.frame, visible: screen.visibleFrame, animated: animated)
            guard animated else {
                window.setFrame(frame, display: true)
                return true
            }
            let id = zoom.animationID
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.74, 0.24, 1)
                window.animator().setFrame(frame, display: true)
            } completionHandler: { [weak self] in
                Task { @MainActor in self?.zoom.finish(id) }
            }
            return true
        }

        private func isTitleBar(_ point: NSPoint, in window: NSWindow) -> Bool {
            guard point.y >= window.contentLayoutRect.maxY, point.y < window.frame.height - 1 else { return false }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(type),
                   button.convert(button.bounds, to: nil).insetBy(dx: -4, dy: -4).contains(point) { return false }
            }
            for item in window.toolbar?.visibleItems ?? [] {
                guard item.itemIdentifier.rawValue != TitleBarDoubleClick.titleItemID,
                      window.toolbar?.centeredItemIdentifiers.contains(item.itemIdentifier) != true,
                      let view = item.view, view.window === window else { continue }
                if view.convert(view.bounds, to: nil).contains(point) { return false }
            }
            if let root = window.contentView?.superview {
                var hit = root.hitTest(root.convert(point, from: nil))
                while let node = hit, node !== root {
                    if node is NSControl, (node as? NSTextField)?.isEditable != false { return false }
                    hit = node.superview
                }
            }
            return true
        }
    }
}
