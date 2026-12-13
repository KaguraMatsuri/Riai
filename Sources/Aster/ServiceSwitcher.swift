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

    // The glass moves behind a fixed row of controls. No text or hit target
    // belongs to the glass layer, including during an interrupted transition.
    final class Strip: NSView {
        private static let height: CGFloat = 28
        private let indicator = NSView()
        private var buttons: [NSButton] = []
        private var selected: AIService?
        private var usesSolidFill: Bool?
        var onSelect: ((AIService) -> Void)?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            indicator.wantsLayer = true
            indicator.setAccessibilityElement(false)
            addSubview(indicator)
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            var x: CGFloat = 0
            for service in AIService.allCases {
                let button = NSButton(title: service.rawValue, target: self, action: #selector(choose(_:)))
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
            NSSize(width: buttons.last?.frame.maxX ?? 0, height: Self.height)
        }

        @objc private func choose(_ sender: NSButton) {
            onSelect?(AIService.allCases[sender.tag])
        }

        func update(selected service: AIService, enabled: Bool, reduceMotion: Bool, reduceTransparency: Bool) {
            guard let index = AIService.allCases.firstIndex(of: service) else { return }
            for button in buttons {
                button.isEnabled = enabled
                button.setAccessibilitySelected(button.tag == index)
            }
            let rect = buttons[index].frame
            if usesSolidFill != reduceTransparency {
                usesSolidFill = reduceTransparency
                indicator.subviews.forEach { $0.removeFromSuperview() }
                indicator.layer?.cornerRadius = Self.height / 2
                if #available(macOS 26, *), !reduceTransparency {
                    indicator.layer?.backgroundColor = nil
                    let glass = NSGlassEffectView(frame: indicator.bounds)
                    glass.cornerRadius = Self.height / 2
                    glass.tintColor = NSColor.controlAccentColor.withAlphaComponent(0.16)
                    glass.autoresizingMask = [.width, .height]
                    indicator.addSubview(glass)
                } else {
                    indicator.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
                }
            }
            guard selected != service else { return }
            let animate = selected != nil && window != nil && !reduceMotion
            selected = service
            if animate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.28
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.78, 0.22, 1)
                    indicator.animator().frame = rect
                }
            } else {
                indicator.frame = rect
            }
        }
    }
}
