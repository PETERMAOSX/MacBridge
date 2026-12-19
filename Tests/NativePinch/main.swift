import Cocoa

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
final class Receiver: NSView {
    override func magnify(with event: NSEvent) {
        print("native pinch", event.magnification, event.phase.rawValue)
        if event.phase == .ended { exit(0) }
    }
}
let w = NSWindow(
    contentRect: .init(x: 100, y: 100, width: 200, height: 140), styleMask: [.titled], backing: .buffered,
    defer: false)
w.contentView = Receiver(frame: w.contentRect(forFrameRect: w.frame))
w.title = "MacBridge · 捏合自测"
let h = CGDisplayBounds(CGMainDisplayID()).height
let pt = CGEvent(source: nil)!.location
w.setFrameOrigin(NSPoint(x: pt.x - 100, y: h - pt.y - 70))
DispatchQueue.main.async {
    w.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    _ = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .gesture, .beginGesture, .endGesture]) { e in
        print("monitor", e.type.rawValue, e.windowNumber, w.windowNumber, e.locationInWindow)
        return e
    }
    for (i, p) in [1, 2, 4].enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + 0.04 * Double(i)) {
            let e = Gestures.magnify(i == 1 ? 0.05 : 0, Int64(p), at: pt)!
            guard
                NSWindow.windowNumber(at: NSPoint(x: pt.x, y: h - pt.y), belowWindowWithWindowNumber: 0)
                    == w.windowNumber,
                NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == w.windowNumber
            else {
                print("Not focused")
                exit(2)
            }
            e.post(tap: .cgSessionEventTap)
        }
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { exit(1) }
app.run()
