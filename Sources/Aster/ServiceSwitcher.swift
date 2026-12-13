import SwiftUI

struct ServiceSwitcher: NSViewRepresentable {
    let model: WorkspaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeNSView(context: Context) -> Strip { Strip() }

    func updateNSView(_ strip: Strip, context: Context) {
        strip.onSelect = { [weak model] service in model?.select(service) }
        strip.update(selected: model.selected, enabled: !model.clearing,
                     reduceMotion: reduceMotion, reduceTransparency: reduceTransparency)
    }

    // Use AppKit's mouse capture. Only the final release changes the workspace.
    // Keyboard and accessibility activation still use the button's action.
    private final class TabButton: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            if event.modifierFlags.contains(.control) { super.mouseDown(with: event); return }
            (superview as? Strip)?.begin(at: tag, event: event)
        }
        override func mouseDragged(with event: NSEvent) {
            (superview as? Strip)?.track(event, release: false)
        }
        override func mouseUp(with event: NSEvent) {
            (superview as? Strip)?.track(event, release: true)
        }
    }

    // The glass moves behind a fixed row of controls. No text or hit target
    // belongs to the glass layer, including during an interrupted transition.
    final class Strip: NSView {
        private final class Capsule: NSView {
            override func makeBackingLayer() -> CALayer { CAGradientLayer() }
        }

        private static let height: CGFloat = 26
        private static let gap: CGFloat = 4
        private let indicator = Capsule()
        private var buttons: [NSButton] = []
        private var selected: AIService?
        private var usesSolidFill: Bool?
        private var reduceMotion = false
        private let glint = CAGradientLayer()
        private var press: (origin: CGPoint, index: Int)?
        private var escapeMonitor: Any?
        var onSelect: ((AIService) -> Void)?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            indicator.wantsLayer = true
            indicator.setAccessibilityElement(false)
            // The picker already has its own glass. Keep the labels above
            // the animated tint and its raised rim.
            indicator.layer?.cornerRadius = Self.height / 2
            indicator.layer?.masksToBounds = true
            glint.startPoint = CGPoint(x: 0, y: 0.25)
            glint.endPoint = CGPoint(x: 1, y: 0.75)
            glint.colors = [0, 0.42, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            glint.bounds = NSRect(x: 0, y: 0, width: 36, height: Self.height)
            glint.opacity = 0
            indicator.layer?.addSublayer(glint)
            addSubview(indicator)

            // The raised and resting states share the same layer, including
            // when a drag interrupts a click that is still animating.
            indicator.layer?.shadowColor = NSColor.black.cgColor
            indicator.layer?.shadowOffset = CGSize(width: 0, height: -2)
            indicator.layer?.shadowRadius = 3.5
            NotificationCenter.default.addObserver(self, selector: #selector(cancelPress),
                name: NSApplication.didResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(applyTint),
                name: NSColor.systemColorsDidChangeNotification, object: nil)
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            var x: CGFloat = 6
            for service in AIService.allCases {
                let button = TabButton(title: service.rawValue, target: self, action: #selector(choose(_:)))
                button.isBordered = false
                button.font = font
                button.contentTintColor = .labelColor
                button.setButtonType(.momentaryChange)
                button.wantsLayer = true
                button.tag = buttons.count
                let width = ceil((service.rawValue as NSString).size(withAttributes: [.font: font]).width) + 24
                button.frame = NSRect(x: x, y: 4, width: width, height: Self.height)
                addSubview(button)
                buttons.append(button)
                x += width + Self.gap
            }
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: NSSize {
            NSSize(width: (buttons.last?.frame.maxX ?? 0) + 6, height: Self.height + 8)
        }

        // Include the clear padding around the capsule in each hit target.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard super.hitTest(point) != nil else { return nil }
            let x = convert(point, from: superview).x
            return buttons[index(at: x)]
        }

        private func index(at x: CGFloat) -> Int {
            buttons.firstIndex { x < $0.frame.maxX + Self.gap / 2 } ?? buttons.count - 1
        }

        @objc private func choose(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            let next = AIService.allCases[sender.tag]
            let wasTracking = endTracking()
            if selected != next || wasTracking { move(to: next, index: sender.tag) }
            onSelect?(next)
        }

        fileprivate func begin(at index: Int, event: NSEvent) {
            cancelPress()
            press = (convert(event.locationInWindow, from: nil), index)
            applyTint()
            place(over: buttons[index].frame, animate: true)
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] key in
                guard key.keyCode == 53, let self, self.press != nil else { return key }
                self.cancelPress()
                return nil
            }
        }

        fileprivate func track(_ event: NSEvent, release: Bool) {
            guard let press else { return }
            let point = convert(event.locationInWindow, from: nil)
            let inRange = bounds.insetBy(dx: -4, dy: -14).contains(point)
            let index = index(at: point.x)
            if release {
                if inRange { choose(buttons[index]) } else { cancelPress() }
                return
            }
            var rect = buttons[index].frame
            if !reduceMotion {
                // Phase out the grab offset without snapping at segment edges.
                let first = buttons[0].frame, last = buttons[buttons.count - 1].frame
                let grab = buttons[press.index].frame.midX - press.origin.x
                let weight = max(0, 1 - abs(point.x - press.origin.x) / 36)
                let x = min(last.midX, max(first.midX, point.x + grab * weight))
                let right = buttons.firstIndex { $0.frame.midX >= x } ?? buttons.count - 1
                let a = buttons[max(0, right - 1)].frame, b = buttons[right].frame
                let fraction = (x - a.midX) / max(1, b.midX - a.midX)
                rect.size.width = a.width + fraction * (b.width - a.width)
                rect.origin.x = x - rect.width / 2
            }
            indicator.alphaValue = inRange ? 1 : 0.4
            place(over: rect, animate: false)
        }

        private func endTracking() -> Bool {
            guard press != nil else { return false }
            press = nil
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            indicator.alphaValue = 1
            applyTint()
            return true
        }

        @objc private func cancelPress() {
            guard endTracking(), let selected, let index = AIService.allCases.firstIndex(of: selected) else { return }
            place(over: buttons[index].frame, animate: true)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { cancelPress() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyTint()
        }

        @objc private func applyTint() {
            guard let solid = usesSolidFill, let layer = indicator.layer as? CAGradientLayer else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let accent = NSColor.controlAccentColor
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let base = dark ? NSColor(white: 0.22, alpha: 1) : NSColor.white
                let lifted = press != nil
                let tint = base.blended(withFraction: dark ? 0.34 : 0.24, of: accent) ?? base
                layer.backgroundColor = (solid ? tint : accent.withAlphaComponent(lifted ? 0.13 : 0.22)).cgColor
                layer.masksToBounds = !lifted
                layer.shadowOpacity = lifted ? 0.18 : 0
                layer.borderWidth = lifted ? 0.65 : 0.75
                layer.borderColor = lifted ? NSColor.labelColor.withAlphaComponent(0.24).cgColor
                                           : accent.withAlphaComponent(0.28).cgColor
                if lifted && !solid {
                    // A single curved reflection with a bright top edge and
                    // a cool lower rim. The gradient resizes with the capsule.
                    layer.startPoint = CGPoint(x: 0.5, y: 1)
                    layer.endPoint = CGPoint(x: 0.5, y: 0)
                    layer.locations = [0, 0.05, 0.21, 0.55, 0.86, 0.97, 1]
                    layer.colors = [NSColor.white, base.withAlphaComponent(0.86),
                        tint.withAlphaComponent(0.6), tint.withAlphaComponent(0.30),
                        base.withAlphaComponent(0.44), NSColor.white.withAlphaComponent(0.62),
                        NSColor.systemTeal.withAlphaComponent(0.4)].map { $0.cgColor }
                } else {
                    layer.colors = nil
                }
                CATransaction.commit()
            }
        }

        func update(selected service: AIService, enabled: Bool, reduceMotion: Bool, reduceTransparency: Bool) {
            guard let index = AIService.allCases.firstIndex(of: service) else { return }
            if reduceMotion && !self.reduceMotion {
                indicator.layer?.removeAllAnimations()
                glint.removeAllAnimations()
            }
            if !enabled || (press != nil && selected != service) { cancelPress() }
            self.reduceMotion = reduceMotion
            if usesSolidFill != reduceTransparency {
                usesSolidFill = reduceTransparency
                applyTint()
                if reduceTransparency { glint.removeAllAnimations() }
            }
            for button in buttons where button.isEnabled != enabled { button.isEnabled = enabled }
            if selected != service { move(to: service, index: index) }
        }

        private func move(to service: AIService, index: Int) {
            let animate = selected != nil
            selected = service
            for button in buttons { button.setAccessibilitySelected(button.tag == index) }
            place(over: buttons[index].frame, animate: animate)
        }

        private func place(over target: CGRect, animate: Bool) {
            guard let layer = indicator.layer else { return }
            let lifted = press != nil
            let rect = lifted ? target.insetBy(dx: -1.5, dy: -3) : target
            let from = layer.animation(forKey: "position.x") != nil
                ? (layer.presentation()?.frame ?? indicator.frame) : indicator.frame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            layer.removeAllAnimations()
            glint.removeAllAnimations()
            indicator.frame = rect
            layer.cornerRadius = rect.height / 2
            guard animate, window != nil, !reduceMotion, from.width > 0, from != rect else { return }

            // Interpolate both edges from the actual in-flight capsule. The
            // leading edge stretches, the trailing edge catches up and settles.
            let distance = rect.midX - from.midX
            let stretch = min(10, abs(distance) * 0.14)
            let bounce = min(1, max(-1, distance))
            let times: [NSNumber] = [0, 0.24, 0.63, 0.84, 1]
            let widths = [from.width, (from.width + rect.width) / 2 + stretch,
                          rect.width + 2, rect.width - 1, rect.width]
            let centers = [from.midX, from.midX + distance * 0.40, rect.midX - distance * 0.025,
                           rect.midX + bounce, rect.midX]
            let positions = zip(centers, widths).map { $0 + (layer.anchorPoint.x - 0.5) * $1 }
            func animateValues(_ target: CALayer, _ key: String, _ values: [CGFloat]) {
                let track = CAKeyframeAnimation(keyPath: key)
                track.duration = lifted ? 0.16 : abs(distance) < 30 ? 0.20 : 0.28
                track.keyTimes = times
                track.values = values
                track.calculationMode = .cubic
                target.add(track, forKey: key)
            }
            animateValues(layer, "position.x", positions)
            animateValues(layer, "bounds.size.width", widths)
            if from.height != rect.height {
                let delta = rect.height - from.height
                let heights = [from.height, from.height + delta * 0.65, rect.height + delta * 0.08,
                               rect.height - delta * 0.03, rect.height]
                animateValues(layer, "bounds.size.height", heights)
                animateValues(layer, "position.y", heights.map { rect.midY + (layer.anchorPoint.y - 0.5) * $0 })
                animateValues(layer, "cornerRadius", heights.map { $0 / 2 })
            }
            guard !lifted, usesSolidFill == false else { return }
            let sweep: [CGFloat] = [-0.35, 0.2, 0.74, 1, 1.35]
            let light = zip(sweep, widths).map { fraction, width in
                (distance >= 0 ? fraction : 1 - fraction) * width
            }
            glint.position = CGPoint(x: 0, y: rect.height / 2)
            animateValues(glint, "position.x", light)
            animateValues(glint, "opacity", [0, 0.85, 0.65, 0.25, 0])
        }
    }
}
