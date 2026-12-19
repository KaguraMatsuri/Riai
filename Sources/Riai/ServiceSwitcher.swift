import SwiftUI

struct ServiceSwitcher: NSViewRepresentable {
    let model: WorkspaceModel
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeNSView(context: Context) -> Strip { Strip(services: model.availableServices) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Strip, context: Context) -> CGSize? {
        Strip.size(compact: compact, services: model.availableServices)
    }

    func updateNSView(_ strip: Strip, context: Context) {
        strip.onSelect = { [weak model] service in
            if let model { BrowserSurface.select(service, in: model) }
        }
        strip.update(selected: model.selected, enabled: !model.clearing,
                     reduceMotion: reduceMotion, reduceTransparency: reduceTransparency,
                     compact: compact, services: model.availableServices)
    }

    // Use AppKit's mouse capture. Only the final release changes the workspace.
    // Keyboard and accessibility activation still use the button's action.
    private final class TabButton: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            if event.modifierFlags.contains(.control) { super.mouseDown(with: event); return }
            (superview as? Strip)?.begin(event)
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
        private static func width(for service: AIService, compact: Bool) -> CGFloat {
            compact ? 44 : ceil((service.rawValue as NSString).size(withAttributes: [.font: font]).width) + 46
        }

        // Load the four bundled vector templates once. No site has to load
        // before the picker can draw. SwiftPM and the packaged app differ.
        private static let marks: [AIService: NSImage] = {
            let bundle = Bundle.main.url(forResource: "grok", withExtension: "svg") == nil
                ? Bundle.module : Bundle.main
            return Dictionary(uniqueKeysWithValues: AIService.allCases.compactMap { service in
                let name = service == .chatGPT ? "openai" : service.rawValue.lowercased()
                guard let url = bundle.url(forResource: name, withExtension: "svg"),
                      let image = NSImage(contentsOf: url) else { return nil }
                image.size = NSSize(width: 16, height: 16)
                image.isTemplate = true
                return (service, image)
            })
        }()

        private static let inlineMarks: [AIService: NSImage] = Dictionary(uniqueKeysWithValues: marks.compactMap { service, source in
            // Keep the icon optically separate from the label without adding
            // spaces to its spoken title or changing its compact centering.
            let image = NSImage(size: NSSize(width: 19, height: 16), flipped: false) { _ in
                source.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
                return true
            }
            image.isTemplate = true
            return (service, image)
        })

        private var services: [AIService]
        private var compact = false
        private var preview: Int?
        private let indicator = NSGlassEffectContainerView()
        private let glass = NSGlassEffectView()
        private var buttons: [NSButton] = []
        private var selected: AIService?
        private var usesSolidFill: Bool?
        private var reduceMotion = false
        private var press: (origin: CGPoint, index: Int)?
        private var escapeMonitor: Any?
        var onSelect: ((AIService) -> Void)?

        init(services: [AIService] = AIService.defaultCases) {
            self.services = services.isEmpty ? AIService.defaultCases : services
            super.init(frame: .zero)
            wantsLayer = true
            indicator.wantsLayer = true
            indicator.setAccessibilityElement(false)
            // Isolate backdrop sampling from the toolbar material. Animate the
            // container so WindowServer moves the glass and its mask together.
            glass.cornerRadius = Self.height / 2
            glass.setAccessibilityElement(false)
            indicator.contentView = glass
            addSubview(indicator)

            NotificationCenter.default.addObserver(self, selector: #selector(cancelPress),
                name: NSApplication.didResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(refreshColors),
                name: NSColor.systemColorsDidChangeNotification, object: nil)

            rebuildButtons()
            arrangeButtons()
        }

        required init?(coder: NSCoder) { nil }

        static func size(compact: Bool, services: [AIService] = AIService.defaultCases) -> NSSize {
            let list = services.isEmpty ? AIService.defaultCases : services
            let width = list.reduce(CGFloat(0)) { $0 + Self.width(for: $1, compact: compact) + gap }
            return NSSize(width: width - gap + 8, height: height + 6)
        }

        override var intrinsicContentSize: NSSize { Self.size(compact: compact, services: services) }

        private func makeButton(for service: AIService, index: Int) -> NSButton {
            let button = TabButton(title: service.rawValue, target: self, action: #selector(choose(_:)))
            button.isBordered = false
            button.font = Self.font
            button.imageScaling = .scaleNone
            button.imageHugsTitle = true
            button.setAccessibilityLabel(service.rawValue)
            button.toolTip = service.rawValue + "  ⌘" + String(index + 1)
            // Never swap to an empty alternate title/image while highlighted.
            button.setButtonType(.momentaryLight)
            button.wantsLayer = true
            button.tag = index
            button.layer?.zPosition = 1
            return button
        }

        private func rebuildButtons() {
            for button in buttons { button.removeFromSuperview() }
            buttons = services.enumerated().map { index, service in
                let button = makeButton(for: service, index: index)
                addSubview(button)
                return button
            }
        }

        private func syncServices(_ next: [AIService]) {
            let normalized = next.isEmpty ? AIService.defaultCases : next
            guard normalized != services else { return }
            let oldSelected = selected
            services = normalized
            rebuildButtons()
            arrangeButtons()
            selected = oldSelected.flatMap { services.contains($0) ? $0 : nil }
            if let selected, let index = services.firstIndex(of: selected) {
                showSelection(index, force: true)
                place(over: buttons[index].frame, animate: false)
            } else {
                preview = nil
                stopMovement()
            }
        }

        private func arrangeButtons() {
            var x: CGFloat = 4
            for button in buttons {
                let service = services[button.tag]
                let width = Self.width(for: service, compact: compact)
                button.image = compact ? Self.marks[service] : Self.inlineMarks[service]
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
                    let service = services[button.tag]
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
            guard sender.tag < services.count else { return }
            let next = services[sender.tag]
            let wasTracking = endTracking()
            if selected != next || wasTracking { move(to: next, index: sender.tag) }
            onSelect?(next)
        }

        fileprivate func begin(_ event: NSEvent) {
            cancelPress()
            // AppKit can route a second click to the previous button. Resolve
            // its actual position just as we do for dragging and release.
            let point = convert(event.locationInWindow, from: nil)
            let index = index(at: point.x)
            press = (point, index)
            showSelection(index)
            place(over: buttons[index].frame, animate: true)
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] key in
                guard key.keyCode == 53, let self, self.press != nil else { return key }
                self.cancelPress()
                return nil
            }
        }

        private var previewTransform: CATransform3D?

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
            // A click can deliver drag events even with just vertical movement.
            // Keep the slide underneath the preview until another tab takes over.
            if index != preview { stopMovement() }
            showSelection(index)
            let opacity: CGFloat = inRange ? 1 : 0.4
            if indicator.alphaValue != opacity { indicator.alphaValue = opacity }
            guard let layer = indicator.layer, layer.bounds.width > 0 else { return }
            // Rebuilding glass at every fractional width is expensive. Move
            // just its backing layer until the drag commits or is cancelled.
            let target = rect.insetBy(dx: -2, dy: -3)
            let x = target.minX + layer.anchorPoint.x * target.width
            // AppKit restores the model transform on layout. Hold the preview
            // on the presentation layer, with no running animation clock.
            let transform = CATransform3DScale(CATransform3DMakeTranslation(x - layer.position.x, 0, 0),
                                               target.width / layer.bounds.width, 1, 1)
            if let previewTransform, CATransform3DEqualToTransform(previewTransform, transform),
               layer.animation(forKey: "dragPreview") != nil { return }
            previewTransform = transform
            let drag = CABasicAnimation(keyPath: "transform")
            drag.duration = Self.slideDuration
            drag.timingFunction = CAMediaTimingFunction(name: .easeOut)
            drag.speed = 0
            drag.fromValue = transform
            layer.add(drag, forKey: "dragPreview")
        }

        private func endTracking() -> Bool {
            guard press != nil else { return false }
            press = nil
            previewTransform = nil
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            indicator.alphaValue = 1
            return true
        }

        @objc private func cancelPress() {
            guard endTracking(), let selected, let index = services.firstIndex(of: selected) else { return }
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
        }

        func update(selected service: AIService, enabled: Bool, reduceMotion: Bool, reduceTransparency: Bool,
                    compact: Bool = false, services nextServices: [AIService] = AIService.defaultCases) {
            syncServices(nextServices)
            guard let index = services.firstIndex(of: service) else { return }
            if reduceMotion && !self.reduceMotion {
                stopMovement()
            }
            self.reduceMotion = reduceMotion
            let resized = self.compact != compact
            if !enabled || resized || (press != nil && selected != service) { cancelPress() }
            if resized {
                self.compact = compact
                arrangeButtons()
                place(over: buttons[index].frame, animate: false)
            }
            if usesSolidFill != reduceTransparency {
                usesSolidFill = reduceTransparency
                glass.tintColor = reduceTransparency ? .controlBackgroundColor : nil
            }
            for button in buttons where button.isEnabled != enabled { button.isEnabled = enabled }
            if selected != service { move(to: service, index: index) }
        }

        private func move(to service: AIService, index: Int) {
            let animate = selected != nil
            let previous = selected.flatMap { services.firstIndex(of: $0) }
            selected = service
            showSelection(index)
            for button in buttons where previous == nil || button.tag == previous || button.tag == index {
                button.setAccessibilitySelected(button.tag == index)
            }
            place(over: buttons[index].frame, animate: animate)
        }

        // SwiftUI can install a zero-duration transaction during toolbar updates.
        // Keep the explicit Core Animation timeline independent of that transaction.
        private static let slideDuration: CFTimeInterval = 0.25

        private func stopMovement(keepingSlide: Bool = false) {
            if !keepingSlide { indicator.layer?.removeAnimation(forKey: "position") }
            indicator.layer?.removeAnimation(forKey: "resizeOrigin")
            indicator.layer?.removeAnimation(forKey: "bounds")
        }

        private func animateOffset(_ offset: CGPoint, on layer: CALayer, key: String) {
            guard offset != .zero else { return }
            let slide = CABasicAnimation(keyPath: "position")
            slide.isAdditive = true
            slide.duration = Self.slideDuration
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            slide.fromValue = offset
            slide.toValue = CGPoint.zero
            layer.add(slide, forKey: key)
        }

        private func place(over target: CGRect, animate: Bool) {
            let rect = press == nil ? target : target.insetBy(dx: -2, dy: -3)
            guard let layer = indicator.layer else { return }
            if indicator.frame == rect && layer.animation(forKey: "dragPreview") == nil {
                if !animate { stopMovement() }
                return
            }

            // Resume from the visible edges when a drag or click is interrupted.
            let moving = animate && !reduceMotion && window != nil && !indicator.frame.isEmpty
            let shown = moving ? layer.presentation() ?? layer : layer
            let visible = shown.frame
            // Press and release have the same destination center. Keep the
            // original slide clock, independent of the lift and grab transform.
            let continuing = moving && indicator.frame.midX == rect.midX && layer.animation(forKey: "position") != nil
            let center = continuing ? shown.position.x + (0.5 - shown.anchorPoint.x) * shown.bounds.width : visible.midX
            let travel = center - rect.midX
            layer.removeAnimation(forKey: "dragPreview")
            stopMovement(keepingSlide: continuing)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            indicator.frame = rect
            if glass.cornerRadius != rect.height / 2 { glass.cornerRadius = rect.height / 2 }
            CATransaction.commit()
            guard moving else { return }

            if !continuing {
                animateOffset(CGPoint(x: travel, y: 0), on: layer, key: "position")
            }
            // AppKit anchors the layer at its corner. Compensate for resizing
            // around the center and settle any remaining pointer offset.
            let origin = CGPoint(x: visible.minX + layer.anchorPoint.x * visible.width - layer.position.x - travel,
                                 y: visible.minY + layer.anchorPoint.y * visible.height - layer.position.y)
            animateOffset(origin, on: layer, key: "resizeOrigin")
            if visible.size != layer.bounds.size {
                let resize = CABasicAnimation(keyPath: "bounds")
                resize.duration = Self.slideDuration
                resize.timingFunction = CAMediaTimingFunction(name: .easeOut)
                resize.toValue = layer.bounds
                resize.fromValue = CGRect(origin: layer.bounds.origin, size: visible.size)
                layer.add(resize, forKey: "bounds")
            }
        }
    }
}
