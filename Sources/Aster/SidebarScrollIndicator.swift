import SwiftUI

struct SidebarScrollIndicator: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.needsLayout = true }

    final class Anchor: NSView {
        private weak var scrollView: NSScrollView?
        private var updateScheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            guard !updateScheduled, window != nil, !bounds.isEmpty else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                self.installIndicator()
            }
        }

        private func installIndicator() {
            guard let window else { return }
            if scrollView?.window !== window {
                let frame = convert(bounds, to: nil)
                if let root = window.contentView {
                    scrollView = matchingList(in: root, frame: frame)
                }
            }
            guard let scrollView, let previous = scrollView.verticalScroller,
                  !(previous is Indicator) else { return }
            let indicator = Indicator(frame: previous.frame)
            indicator.controlSize = previous.controlSize
            scrollView.verticalScroller = indicator
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        // Match the table-backed list at this anchor without touching the web view's scrollers.
        private func matchingList(in view: NSView, frame: NSRect) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView {
                let rect = scroll.convert(scroll.bounds, to: nil)
                if abs(rect.minX - frame.minX) < 2, abs(rect.minY - frame.minY) < 2,
                   abs(rect.width - frame.width) < 2, abs(rect.height - frame.height) < 2 {
                    return scroll
                }
            }
            for child in view.subviews {
                if let match = matchingList(in: child, frame: frame) { return match }
            }
            return nil
        }
    }

    private final class Indicator: NSScroller {
        override class var isCompatibleWithOverlayScrollers: Bool { true }

        override func drawKnob() {
            drawIndicator(in: rect(for: .knob), color: .secondaryLabelColor)
        }

        override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
            drawIndicator(in: slotRect, color: NSColor.labelColor.withAlphaComponent(flag ? 0.15 : 0.08))
        }

        private func drawIndicator(in rect: NSRect, color: NSColor) {
            guard !rect.isEmpty else { return }
            let width = min(4, rect.width)
            let pill = NSRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
            color.setFill()
            NSBezierPath(roundedRect: pill, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }
}
