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

    // Selecting a tab does not require tracking a drag or holding the main
    // event loop until mouse-up. Keep normal NSButton keyboard and AX actions.
    private final class TabButton: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled, let action else { return }
            if event.modifierFlags.contains(.control) { super.mouseDown(with: event); return }
            sendAction(action, to: target)
        }
    }

    // The glass moves behind a fixed row of controls. No text or hit target
    // belongs to the glass layer, including during an interrupted transition.
    final class Strip: NSView {
        private static let height: CGFloat = 28
        private let indicator = NSView()
        private var buttons: [NSButton] = []
        private var selected: AIService?
        private var usesSolidFill: Bool?
        private var reduceMotion = false
        private let glint = CAGradientLayer()
        var onSelect: ((AIService) -> Void)?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            indicator.wantsLayer = true
            indicator.setAccessibilityElement(false)
            // The toolbar supplies the system glass. A second NSGlassEffectView
            // here would merge its edges with the toolbar and blur the labels.
            indicator.layer?.cornerRadius = Self.height / 2
            indicator.layer?.masksToBounds = true
            glint.startPoint = CGPoint(x: 0, y: 0.25)
            glint.endPoint = CGPoint(x: 1, y: 0.75)
            glint.colors = [0, 0.42, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            glint.bounds = NSRect(x: 0, y: 0, width: 36, height: Self.height)
            glint.opacity = 0
            indicator.layer?.addSublayer(glint)
            addSubview(indicator)
            NotificationCenter.default.addObserver(self, selector: #selector(applyTint),
                name: NSColor.systemColorsDidChangeNotification, object: nil)
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            var x: CGFloat = 4
            for service in AIService.allCases {
                let button = TabButton(title: service.rawValue, target: self, action: #selector(choose(_:)))
                button.isBordered = false
                button.font = font
                button.contentTintColor = .labelColor
                button.setButtonType(.momentaryChange)
                button.wantsLayer = true
                button.tag = buttons.count
                let width = ceil((service.rawValue as NSString).size(withAttributes: [.font: font]).width) + 20
                button.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
                addSubview(button, positioned: .above, relativeTo: indicator)
                buttons.append(button)
                x += width
            }
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: NSSize {
            NSSize(width: (buttons.last?.frame.maxX ?? 0) + 4, height: Self.height)
        }

        @objc private func choose(_ sender: NSButton) {
            let service = AIService.allCases[sender.tag]
            // Start feedback in the click handler, before a cold WebKit launch
            // or a SwiftUI toolbar update can consume the next frame.
            move(to: service, index: sender.tag)
            onSelect?(service)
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
                layer.backgroundColor = accent.withAlphaComponent(solid ? 0.26 : 0.18).cgColor
                layer.borderWidth = 0.75
                layer.borderColor = accent.withAlphaComponent(0.28).cgColor
                CATransaction.commit()
            }
        }

        func update(selected service: AIService, enabled: Bool, reduceMotion: Bool, reduceTransparency: Bool) {
            guard let index = AIService.allCases.firstIndex(of: service) else { return }
            if reduceMotion && !self.reduceMotion {
                indicator.layer?.removeAllAnimations()
                glint.removeAllAnimations()
            }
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
            glint.position = CGPoint(x: 0, y: rect.midY)
            animateValues(glint, "position.x", light)
            animateValues(glint, "opacity", [0, 0.85, 0.65, 0.25, 0])
        }
    }
}
