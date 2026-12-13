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
        private static let height: CGFloat = 26
        private let indicator = NSView()
        private var buttons: [NSButton] = []
        private var selected: AIService?
        private var usesSolidFill: Bool?
        private var reduceMotion = false
        private let glint = CAGradientLayer()
        private let lens = NSView()
        private let reflection = CAGradientLayer()
        private let rim = CAGradientLayer()
        private let outline = CAShapeLayer()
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

            // A raised optical edge on the toolbar's own glass. The shadow and
            // highlights sit behind the labels and never intercept a drag.
            lens.wantsLayer = true
            lens.setAccessibilityElement(false)
            lens.alphaValue = 0
            lens.layer?.shadowColor = NSColor.black.cgColor
            lens.layer?.shadowOffset = CGSize(width: 0, height: -3)
            lens.layer?.shadowRadius = 5
            lens.layer?.shadowOpacity = 0.21
            reflection.locations = [0, 0.15, 0.48, 0.88, 1]
            reflection.startPoint = CGPoint(x: 0.5, y: 1)
            reflection.endPoint = CGPoint(x: 0.5, y: 0)
            lens.layer?.addSublayer(reflection)
            rim.startPoint = CGPoint(x: 0.15, y: 1)
            rim.endPoint = CGPoint(x: 0.85, y: 0)
            outline.fillColor = nil
            outline.strokeColor = NSColor.white.cgColor
            outline.lineWidth = 1.35
            rim.mask = outline
            lens.layer?.addSublayer(rim)
            addSubview(lens)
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
                let width = ceil((service.rawValue as NSString).size(withAttributes: [.font: font]).width) + 20
                button.frame = NSRect(x: x, y: 4, width: width, height: Self.height)
                addSubview(button)
                buttons.append(button)
                x += width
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
            return buttons.first { x < $0.frame.maxX } ?? buttons.last
        }

        @objc private func choose(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            cancelPress()
            let next = AIService.allCases[sender.tag]
            move(to: next, index: sender.tag)
            onSelect?(next)
        }

        fileprivate func begin(at index: Int, event: NSEvent) {
            cancelPress()
            press = (convert(event.locationInWindow, from: nil), index)
            showLens(over: buttons[index].frame)
            setLifted(true)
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
            let index = buttons.firstIndex { point.x < $0.frame.maxX } ?? buttons.count - 1
            if release {
                cancelPress()
                if inRange { choose(buttons[index]) }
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
            lens.alphaValue = inRange ? 1 : 0.28
            showLens(over: rect)
        }

        private func showLens(over rect: CGRect) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            lens.frame = rect.insetBy(dx: -5, dy: -4)
            let box = lens.bounds
            guard reflection.frame != box else { return }
            let radius = box.height / 2
            lens.layer?.cornerRadius = radius
            lens.layer?.shadowPath = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
            reflection.frame = box
            reflection.cornerRadius = radius
            rim.frame = box
            outline.frame = box
            outline.path = CGPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75),
                                   cornerWidth: radius - 0.75, cornerHeight: radius - 0.75, transform: nil)
        }

        private func setLifted(_ lifted: Bool) {
            guard let layer = lens.layer else { return }
            let start = layer.presentation()?.opacity ?? layer.opacity
            layer.removeAllAnimations()
            lens.alphaValue = lifted ? 1 : 0
            guard !reduceMotion else { return }
            let pop = CAKeyframeAnimation(keyPath: "transform.scale")
            pop.values = lifted ? [0.79, 1.045, 1] : [1, 0.94, 0.83]
            pop.duration = lifted ? 0.18 : 0.13
            pop.calculationMode = .cubic
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = start
            fade.toValue = lifted ? 1 : 0
            fade.duration = lifted ? 0.055 : 0.13
            layer.add(pop, forKey: "lift")
            layer.add(fade, forKey: "fade")
        }

        @objc private func cancelPress() {
            guard press != nil else { return }
            press = nil
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            setLifted(false)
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
            guard let solid = usesSolidFill, let layer = indicator.layer else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let accent = NSColor.controlAccentColor
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let base = dark ? NSColor(white: 0.22, alpha: 1) : NSColor.white
                layer.backgroundColor = (solid ? base.blended(withFraction: 0.28, of: accent) ?? base
                                                : accent.withAlphaComponent(0.22)).cgColor
                let tint = base.blended(withFraction: dark ? 0.27 : 0.17, of: accent) ?? base
                reflection.colors = [0.95, 0.64, 0.40, 0.63, 0.96].map {
                    tint.withAlphaComponent(solid ? 1 : $0).cgColor
                }
                lens.layer?.borderWidth = 0.6
                lens.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.33).cgColor
                rim.colors = [NSColor.white, .white.withAlphaComponent(0.18),
                    accent.withAlphaComponent(0.36), .white.withAlphaComponent(0.9),
                    .systemTeal.withAlphaComponent(0.42), .white].map { $0.cgColor }
                rim.isHidden = solid
                layer.borderWidth = 0.75
                layer.borderColor = accent.withAlphaComponent(0.28).cgColor
                CATransaction.commit()
            }
        }

        func update(selected service: AIService, enabled: Bool, reduceMotion: Bool, reduceTransparency: Bool) {
            guard let index = AIService.allCases.firstIndex(of: service) else { return }
            if reduceMotion && !self.reduceMotion {
                lens.layer?.removeAllAnimations()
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
            move(to: service, index: index)
        }

        private func move(to service: AIService, index: Int) {
            guard selected != service, let layer = indicator.layer else { return }
            let animate = selected != nil && window != nil && !reduceMotion
            selected = service
            for button in buttons { button.setAccessibilitySelected(button.tag == index) }
            let rect = buttons[index].frame
            let from = layer.presentation()?.frame ?? indicator.frame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            indicator.frame = rect
            layer.removeAllAnimations()
            glint.removeAllAnimations()
            guard animate, from.width > 0 else { return }

            // Interpolate both edges from the actual in-flight capsule. The
            // leading edge stretches, the trailing edge catches up and settles.
            let distance = rect.midX - from.midX
            // A fast reversal may hit the capsule as it crosses the requested
            // tab. Keep a small expansion even when the remaining travel is zero.
            let stretch = max(6, min(15, abs(distance) * 0.16))
            let times: [NSNumber] = [0, 0.24, 0.63, 0.84, 1]
            let widths = [from.width, (from.width + rect.width) / 2 + stretch,
                          rect.width + 2, rect.width - 1, rect.width]
            let centers = [from.midX, from.midX + distance * 0.40, rect.midX - distance * 0.025,
                           rect.midX + (distance > 0 ? 1 : -1), rect.midX]
            let positions = zip(centers, widths).map { $0 + (layer.anchorPoint.x - 0.5) * $1 }
            func animateValues(_ target: CALayer, _ key: String, _ values: [CGFloat]) {
                let track = CAKeyframeAnimation(keyPath: key)
                track.duration = 0.32
                track.keyTimes = times
                track.values = values
                track.calculationMode = .cubic
                target.add(track, forKey: key)
            }
            animateValues(layer, "position.x", positions)
            animateValues(layer, "bounds.size.width", widths)
            guard usesSolidFill == false else { return }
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
