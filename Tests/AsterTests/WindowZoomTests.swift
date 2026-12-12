import AppKit
import Testing
@testable import Aster

struct WindowZoomTests {
    @Test func reversingDuringAnimationKeepsTheOriginalFrame() {
        var zoom = WindowZoom()
        let visible = NSRect(x: 0, y: 40, width: 1728, height: 1030)
        let normal = NSRect(x: 54, y: 100, width: 1260, height: 830)
        let midway = visible.insetBy(dx: 70, dy: 30)
        #expect(zoom.nextFrame(current: normal, visible: visible, animated: true) == visible)
        let first = zoom.animationID
        #expect(zoom.nextFrame(current: midway, visible: visible, animated: true) == normal)
        zoom.finish(first)
        #expect(zoom.nextFrame(current: midway, visible: visible, animated: true) == visible)
        zoom.finish(zoom.animationID)
        #expect(zoom.nextFrame(current: visible, visible: visible) == normal)
    }

    @Test func restoresOnSameDisplayAndTracksManualMoves() {
        var zoom = WindowZoom()
        let visible = NSRect(x: -1920, y: 52, width: 1920, height: 1000)
        let normal = NSRect(x: -1734, y: 180, width: 1188, height: 754)
        #expect(zoom.nextFrame(current: normal, visible: visible) == visible)
        #expect(zoom.nextFrame(current: visible, visible: visible) == normal)
        #expect(zoom.nextFrame(current: normal, visible: visible) == visible)
        let moved = normal.offsetBy(dx: 80, dy: 12)
        #expect(zoom.nextFrame(current: moved, visible: visible) == visible)
        #expect(zoom.nextFrame(current: visible, visible: visible) == moved)
        let overlapping = normal.offsetBy(dx: 625, dy: 0)
        #expect(zoom.nextFrame(current: overlapping, visible: visible) == visible)
        #expect(zoom.nextFrame(current: visible, visible: visible) == overlapping)
        let otherScreen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(zoom.nextFrame(current: normal, visible: visible) == visible)
        #expect(zoom.nextFrame(current: otherScreen, visible: otherScreen) == NSRect(x: 0, y: 146, width: 1188, height: 754))
    }

    @Test @MainActor func doubleClickInWindowChrome() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let window = NSWindow(contentRect: screen.visibleFrame.insetBy(dx: 125, dy: 116),
                              styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let receiver = TitleBarDoubleClick.Receiver()
        window.contentView = receiver
        window.toolbar = NSToolbar(identifier: "Test")
        window.contentView?.layoutSubtreeIfNeeded()
        let normal = window.frame
        func clicked(_ point: NSPoint, count: Int = 2) throws -> Bool {
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1))
            return receiver.handle(event)
        }
        func titlePoint() -> NSPoint { NSPoint(x: window.frame.width * 0.4, y: window.frame.height - 12) }
        #expect(try !clicked(titlePoint(), count: 1))
        #expect(try !clicked(NSPoint(x: 345, y: 100)))
        let button = try #require(window.standardWindowButton(.closeButton))
        let box = button.convert(button.bounds, to: nil)
        #expect(try !clicked(NSPoint(x: box.midX, y: box.midY)))
        #expect(window.frame == normal)
        #expect(try clicked(titlePoint()))
        #expect(window.frame == screen.visibleFrame)
        #expect(try clicked(titlePoint()))
        #expect(window.frame == normal)
        receiver.stop()
    }
}
