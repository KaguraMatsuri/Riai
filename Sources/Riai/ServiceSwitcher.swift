import SwiftUI

struct ServiceSwitcher: NSViewRepresentable {
    let model: WorkspaceModel
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeNSView(context: Context) -> Strip { Strip() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Strip, context: Context) -> CGSize? {
        Strip.size(compact: compact)
    }

    func updateNSView(_ strip: Strip, context: Context) {
        strip.onSelect = { [weak model] service in model?.select(service) }
        strip.update(selected: model.selected, enabled: !model.clearing,
                     reduceMotion: reduceMotion, reduceTransparency: reduceTransparency,
                     compact: compact)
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
        private static let height: CGFloat = 28
        private static let gap: CGFloat = 2
        private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        private static let widths = AIService.allCases.map {
            ceil(($0.rawValue as NSString).size(withAttributes: [.font: font]).width) + 46
        }

        // Load the four bundled vector templates once. No site has to load
        // before the picker can draw. SwiftPM and the packaged app differ.
        private static let marks: [NSImage?] = {
            let bundle = Bundle.main.url(forResource: "grok", withExtension: "svg") == nil
                ? Bundle.module : Bundle.main
            return AIService.allCases.map { service in
                let name = service == .chatGPT ? "openai" : service.rawValue.lowercased()
                guard let url = bundle.url(forResource: name, withExtension: "svg"),
                      let image = NSImage(contentsOf: url) else { return nil }
                image.size = NSSize(width: 16, height: 16)
                image.isTemplate = true
                return image
            }
        }()

        private static let inlineMarks: [NSImage?] = marks.map { source in
            guard let source else { return nil }
            // Keep the icon optically separate from the label without adding
            // spaces to its spoken title or changing its compact centering.
            let image = NSImage(size: NSSize(width: 19, height: 16), flipped: false) { _ in
                source.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
                return true
            }
            image.isTemplate = true
            return image
        }

        private var compact = false
        private var preview: Int?
        private let indicator = NSView()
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
            indicator.layer?.masksToBounds = false
            glint.startPoint = CGPoint(x: 0, y: 0.25)
            glint.endPoint = CGPoint(x: 1, y: 0.75)
            glint.colors = [0, 0.28, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            glint.bounds = NSRect(x: 0, y: 0, width: 28, height: Self.height)
            glint.cornerRadius = Self.height / 2
            glint.opacity = 0
            indicator.layer?.addSublayer(glint)
            addSubview(indicator)

            // The raised and resting states share the same layer, including
            // when a drag interrupts a click that is still animating.
            indicator.layer?.shadowColor = NSColor.black.cgColor
            NotificationCenter.default.addObserver(self, selector: #selector(cancelPress),
                name: NSApplication.didResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(refreshColors),
                name: NSColor.systemColorsDidChangeNotification, object: nil)

            for service in AIService.allCases {
                let button = TabButton(title: service.rawValue, target: self, action: #selector(choose(_:)))
                button.isBordered = false
                button.font = Self.font
                button.imageScaling = .scaleNone
                button.imageHugsTitle = true
                button.setAccessibilityLabel(service.rawValue)
                button.toolTip = service.rawValue + "  ⌘" + String(buttons.count + 1)
                button.setButtonType(.momentaryChange)
                button.wantsLayer = true
                button.tag = buttons.count
                addSubview(button)
                buttons.append(button)
            }
            arrangeButtons()
        }

        required init?(coder: NSCoder) { nil }

        private static func width(at index: Int, compact: Bool) -> CGFloat {
            compact ? 44 : widths[index]
        }

        static func size(compact: Bool) -> NSSize {
            let width = widths.indices.reduce(CGFloat(0)) { $0 + Self.width(at: $1, compact: compact) + gap }
            return NSSize(width: width - gap + 8, height: height + 6)
        }

        override var intrinsicContentSize: NSSize { Self.size(compact: compact) }

        private func arrangeButtons() {
            var x: CGFloat = 4
            for button in buttons {
                let width = Self.width(at: button.tag, compact: compact)
                button.image = compact ? Self.marks[button.tag] : Self.inlineMarks[button.tag]
                button.frame = NSRect(x: x, y: 3, width: width, height: Self.height)
                x += width + Self.gap
            }
            if let preview { showSelection(preview, force: true) }
            invalidateIntrinsicContentSize()
        }

        private func showSelection(_ index: Int, force: Bool = false) {
            guard force || index != preview else { return }
            let previous = preview
            preview = index
            effectiveAppearance.performAsCurrentDrawingAppearance {
                for button in buttons {
                    if !force, let previous, button.tag != previous, button.tag != index { continue }
                    let active = button.tag == index
                    let service = AIService.allCases[button.tag]
                    let name = compact && button.image != nil ? "" : service.rawValue
                    let foreground = NSColor.labelColor.withAlphaComponent(active ? 1 : 0.75)
                    button.contentTintColor = active ? .controlAccentColor : foreground
                    button.attributedTitle = NSAttributedString(string: name, attributes: [
                        .font: active ? NSFont.systemFont(ofSize: 12.5, weight: .semibold) : Self.font,
                        .foregroundColor: foreground
                    ])
                    // Assigning an attributed title also resets AppKit's image position.
                    button.imagePosition = name.isEmpty ? .imageOnly : .imageLeading
                }
            }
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
            showSelection(index)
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
            showSelection(index)
            let opacity: CGFloat = inRange ? 1 : 0.4
            if indicator.alphaValue != opacity { indicator.alphaValue = opacity }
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
            showSelection(index)
            place(over: buttons[index].frame, animate: true)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { cancelPress() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshColors()
        }

        @objc private func refreshColors() {
            if let preview { showSelection(preview, force: true) }
            applyTint()
        }

        private func applyTint() {
            guard let solid = usesSolidFill, let layer = indicator.layer else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let lifted = press != nil
                let base = NSColor(white: dark ? (lifted ? 0.44 : 0.36) : 1, alpha: 1)
                layer.backgroundColor = base.withAlphaComponent(solid ? 1 : lifted ? 0.64 : 0.86).cgColor
                layer.borderWidth = solid ? 1 : 0.65
                layer.borderColor = solid ? NSColor.secondaryLabelColor.cgColor
                    : NSColor.white.withAlphaComponent(dark ? 0.24 : 0.95).cgColor
                layer.shadowOpacity = lifted ? 0.27 : dark ? 0.22 : 0.16
                layer.shadowRadius = lifted ? 5 : 2
                layer.shadowOffset = CGSize(width: 0, height: lifted ? -2.5 : -0.75)
                CATransaction.commit()
            }
        }

        func update(selected service: AIService, enabled: Bool, reduceMotion: Bool, reduceTransparency: Bool, compact: Bool = false) {
            guard let index = AIService.allCases.firstIndex(of: service) else { return }
            if reduceMotion && !self.reduceMotion {
                indicator.layer?.removeAllAnimations()
                glint.removeAllAnimations()
            }
            let resized = self.compact != compact
            if !enabled || resized || (press != nil && selected != service) { cancelPress() }
            if resized {
                self.compact = compact
                arrangeButtons()
                place(over: buttons[index].frame, animate: false)
            }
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
            let previous = selected.flatMap { AIService.allCases.firstIndex(of: $0) }
            selected = service
            showSelection(index)
            for button in buttons where previous == nil || button.tag == previous || button.tag == index {
                button.setAccessibilitySelected(button.tag == index)
            }
            place(over: buttons[index].frame, animate: animate)
        }

        private func place(over target: CGRect, animate: Bool) {
            guard let layer = indicator.layer else { return }
            let lifted = press != nil
            let rect = lifted ? target.insetBy(dx: -2, dy: -3) : target
            if indicator.frame == rect && layer.animationKeys() == nil && glint.animationKeys() == nil { return }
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
            let sweep: [CGFloat] = [0, 0.22, 0.72, 0.94, 1]
            let light = zip(sweep, widths).map { fraction, width in
                glint.bounds.midX + (distance >= 0 ? fraction : 1 - fraction) * (width - glint.bounds.width)
            }
            glint.position = CGPoint(x: 0, y: rect.height / 2)
            animateValues(glint, "position.x", light)
            animateValues(glint, "opacity", [0, 0.85, 0.65, 0.25, 0])
        }
    }
}
