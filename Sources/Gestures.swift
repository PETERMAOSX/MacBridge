import Cocoa

enum Swipe: String, Codable { case left, right, up, down }

// System trackpad gestures, resolved on the Mac that owns the trackpad so the
// user's own System Settings decide what each gesture means.
enum GestureAction: String, Codable, CaseIterable {
    case spaceLeft, spaceRight, missionControl, appExpose, launchpad, showDesktop
    case lookUp, notificationCenter, pageBack, pageForward
    var label: String {
        switch self {
        case .spaceLeft: return "切到左侧桌面"
        case .spaceRight: return "切到右侧桌面"
        case .missionControl: return "调度中心"
        case .appExpose: return "应用窗口"
        case .launchpad: return "应用程序"
        case .showDesktop: return "显示桌面"
        case .lookUp: return "查询"
        case .notificationCenter: return "通知中心"
        case .pageBack: return "返回上一页"
        case .pageForward: return "前往下一页"
        }
    }
    var mirrored: GestureAction {
        switch self {
        case .spaceLeft: return .spaceRight
        case .spaceRight: return .spaceLeft
        case .pageBack: return .pageForward
        case .pageForward: return .pageBack
        default: return self
        }
    }
}

struct GestureMap: Equatable {
    // Values follow com.apple.AppleMultitouchTrackpad: 0 off, 1 pages, 2 system.
    var threeHoriz = 2, fourHoriz = 2, threeVert = 2, fourVert = 2
    var fourPinch = 2, fivePinch = 2, threeTap = 0, rightEdge = 3
    var threeDrag = false
    var missionControl = true, appExpose = true, launchpad = true, desktop = true

    static func current() -> GestureMap {
        var map = GestureMap()
        let pads = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
        for pad in pads { CFPreferencesAppSynchronize(pad as CFString) }
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        func pad(_ key: String) -> Int? {
            for domain in pads {
                if let value = CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Int { return value }
            }
            return nil
        }
        func dock(_ key: String) -> Bool {
            CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString) as? Bool ?? true
        }
        map.threeHoriz = pad("TrackpadThreeFingerHorizSwipeGesture") ?? map.threeHoriz
        map.fourHoriz = pad("TrackpadFourFingerHorizSwipeGesture") ?? map.fourHoriz
        map.threeVert = pad("TrackpadThreeFingerVertSwipeGesture") ?? map.threeVert
        map.fourVert = pad("TrackpadFourFingerVertSwipeGesture") ?? map.fourVert
        map.fourPinch = pad("TrackpadFourFingerPinchGesture") ?? map.fourPinch
        map.fivePinch = pad("TrackpadFiveFingerPinchGesture") ?? map.fivePinch
        map.threeTap = pad("TrackpadThreeFingerTapGesture") ?? map.threeTap
        map.rightEdge = pad("TrackpadTwoFingerFromRightEdgeSwipeGesture") ?? map.rightEdge
        map.threeDrag = (pad("TrackpadThreeFingerDrag") ?? 0) != 0
        map.missionControl = dock("showMissionControlGestureEnabled")
        map.appExpose = dock("showAppExposeGestureEnabled")
        map.launchpad = dock("showLaunchpadGestureEnabled")
        map.desktop = dock("showDesktopGestureEnabled")
        return map
    }
    // Fingers moving left reveal the Space on the right, like the system gesture.
    func swipe(fingers: Int, _ direction: Swipe) -> GestureAction? {
        if fingers == 3 && threeDrag { return nil }
        switch direction {
        case .left, .right:
            let value = fingers == 3 ? threeHoriz : fourHoriz
            if value == 2 { return direction == .left ? .spaceRight : .spaceLeft }
            if value == 1 && fingers == 3 { return direction == .left ? .pageForward : .pageBack }
            return nil
        case .up, .down:
            guard (fingers == 3 ? threeVert : fourVert) == 2 else { return nil }
            if direction == .up { return missionControl ? .missionControl : nil }
            return appExpose ? .appExpose : nil
        }
    }
    func pinch(inward: Bool) -> GestureAction? {
        guard fourPinch == 2 || fivePinch == 2 else { return nil }
        if inward { return launchpad ? .launchpad : nil }
        return desktop ? .showDesktop : nil
    }
    var tap: GestureAction? { threeTap == 2 ? .lookUp : nil }
    var edge: GestureAction? { rightEdge == 3 ? .notificationCenter : nil }

    var summary: [(String, String)] {
        func name(_ fingers: Int, _ direction: Swipe) -> String {
            switch swipe(fingers: fingers, direction) {
            case .spaceLeft?, .spaceRight?: return "切换桌面"
            case .pageBack?, .pageForward?: return "前后翻页"
            case let action?: return action.label
            case nil: return fingers == 3 && threeDrag ? "三指拖移" : "未启用"
            }
        }
        var rows = [(String, String)]()
        rows.append(("三指左右轻扫", name(3, .left)))
        rows.append(("三指上推 / 下推", name(3, .up) + " / " + name(3, .down)))
        rows.append(("四指左右轻扫", name(4, .left)))
        rows.append(("四指上推 / 下推", name(4, .up) + " / " + name(4, .down)))
        rows.append(("拇指与三指捏合 / 张开", (pinch(inward: true)?.label ?? "未启用") + " / " + (pinch(inward: false)?.label ?? "未启用")))
        rows.append(("三指轻点", tap?.label ?? "未启用"))
        rows.append(("双指从右边缘向左轻扫", edge?.label ?? "未启用"))
        return rows
    }
}

enum Touch: Equatable {
    case action(GestureAction)
    case zoomStep(Bool)
}

// Recognises one gesture per touch sequence from normalized contact positions.
// Fingers land and lift one at a time, so every change in count re-anchors.
struct Contacts {
    private var fingers = 0
    private var peak = 0
    private var origin = CGPoint.zero
    private var spread: CGFloat = 0
    private var span: CGFloat?
    private var edgeStart = false
    private var fired = false
    private var began = 0.0
    private var multiBegan: Double?

    // Both callbacks use different clocks. Compare elapsed times, allowing
    // a small scheduling skew between the contact and Dock event callbacks.
    func fallbackCutoff(time: Double, uptime: Double) -> Double {
        uptime - max(0, time - (multiBegan ?? began)) - 0.03
    }
    private var last = 0.0
    private var travel: CGFloat = 0

    private static func center(_ p: [CGPoint]) -> CGPoint {
        CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
    }
    // The trackpad is wider than tall; scale y so spread is closer to physical distance.
    private static func spread(_ p: [CGPoint], _ c: CGPoint) -> CGFloat {
        p.map { hypot($0.x - c.x, ($0.y - c.y) * 0.65) }.reduce(0, +) / CGFloat(p.count)
    }

    private static func distance(_ p: [CGPoint]) -> CGFloat { hypot(p[0].x - p[1].x, (p[0].y - p[1].y) * 0.65) }

    mutating func process(_ points: [CGPoint], time: Double, map: GestureMap = GestureMap(), stepZoom: Bool)
        -> Touch?
    {
        if time - last > 0.18 { self = Contacts() }
        last = time
        if points.isEmpty {
            let tapped = peak == 3 && !fired && travel < 0.03 && time - began < 0.3
            self = Contacts()
            last = time
            return tapped ? map.tap.map(Touch.action) : nil
        }
        if began == 0 { began = time }
        if points.count >= 3 && multiBegan == nil { multiBegan = time }
        peak = max(peak, points.count)
        let c = Self.center(points)
        if points.count != fingers {
            fingers = points.count
            origin = c
            spread = Self.spread(points, c)
            span = fingers == 2 ? Self.distance(points) : nil
            if fingers == 2 { edgeStart = points.allSatisfy { $0.x > 0.9 } }
            return nil
        }
        guard !fired else { return nil }
        let dx = c.x - origin.x
        let dy = c.y - origin.y
        travel = max(travel, hypot(dx, dy))
        if fingers == 2 {
            if edgeStart, dx < -0.08, abs(dx) > abs(dy) * 1.5, let action = map.edge {
                fired = true
                return .action(action)
            }
            guard stepZoom, peak == 2 else { return nil }
            let distance = Self.distance(points)
            guard let span else {
                self.span = distance
                return nil
            }
            if abs(distance - span) > 0.055 {
                self.span = distance
                return .zoomStep(distance > span)
            }
            return nil
        }
        guard fingers >= 3 else { return nil }
        if fingers >= 4, spread > 0.02, max(abs(dx), abs(dy)) < 0.15 {
            let ratio = Self.spread(points, c) / spread
            if ratio < 0.7 || ratio > 1.4 {
                fired = true
                return map.pinch(inward: ratio < 1).map(Touch.action)
            }
        }
        guard max(abs(dx), abs(dy)) >= 0.095 else { return nil }
        let direction: Swipe
        if abs(dx) > abs(dy) * 1.25 {
            direction = dx > 0 ? .right : .left
        } else if abs(dy) > abs(dx) * 1.25 {
            direction = dy > 0 ? .up : .down
        } else {
            return nil
        }
        // Three fingers may move before the fourth lands. An unmapped
        // three-finger drag must not consume the entire contact sequence.
        guard let action = map.swipe(fingers: fingers, direction) else { return nil }
        fired = true
        return .action(action)
    }
}

// Dock and Control Center entry points. They work without keyboard shortcuts,
// so a peer with customised Mission Control keys still gets the same result.
enum SystemGesture {
    private typealias Notify = @convention(c) (CFString, Int32) -> Void
    private static let notify: Notify? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        guard let library = dlopen(path, RTLD_NOW), let symbol = dlsym(library, "CoreDockSendNotification")
        else { return nil }
        return unsafeBitCast(symbol, to: Notify.self)
    }()
    static func nativeAppExposeEnabled() -> Bool {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("showAppExposeGestureEnabled" as CFString, domain) as? Bool == true
    }
    // WindowManager creates layer-19 surfaces during both Mission Control
    // and App Exposé. Read only owner and layer, never window contents.
    static func overviewVisible() -> Bool? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]] else { return nil }
        return windows.contains {
            ($0[kCGWindowLayer as String] as? Int) == 19 &&
                ($0[kCGWindowOwnerName as String] as? String) == "WindowManager"
        }
    }
    static func dock(_ name: String) -> Bool {
        guard let notify else { return false }
        notify(name as CFString, 0)
        return true
    }
    static func notificationCenter() {
        DispatchQueue.global(qos: .userInteractive).async {
            guard
                let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter")
                    .first
            else { return }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            var bar: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, "AXExtrasMenuBar" as CFString, &bar) == .success,
                let bar
            else { return }
            var children: CFTypeRef?
            guard AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &children)
                == .success, let items = children as? [AXUIElement]
            else { return }
            for item in items {
                var id: CFTypeRef?
                AXUIElementCopyAttributeValue(item, "AXIdentifier" as CFString, &id)
                if (id as? String) == "com.apple.menuextra.clock" {
                    AXUIElementPerformAction(item, kAXPressAction as CFString)
                    return
                }
            }
        }
    }
    static func openApps() {
        for path in ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"]
        where FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
            return
        }
    }
}

enum Gestures {
    static let touch = CGEventType(rawValue: 29)!
    static let dock = CGEventType(rawValue: 30)!
    static let subtype = CGEventField(rawValue: 110)!
    static let amount = CGEventField(rawValue: 113)!
    static let phase = CGEventField(rawValue: 132)!
    static func magnify(_ amount: Double, _ phase: Int64, at point: CGPoint) -> CGEvent? {
        guard amount.isFinite, abs(amount) <= 4, [1, 2, 4, 8].contains(phase), let event = CGEvent(source: nil)
        else { return nil }
        event.type = touch
        event.location = point
        event.setIntegerValueField(subtype, value: 8)
        event.setDoubleValueField(Self.amount, value: amount)
        event.setIntegerValueField(Self.phase, value: phase)
        return event
    }
    // Dock swipes (type 30: Mission Control, App Exposé, Spaces, Launchpad) carry
    // private state beyond the public fields, so they travel as the window server's
    // own serialization. The receiver accepts nothing but this event type, and
    // restamps it with its own clocks: the Dock ignores swipes without timestamps.
    static let swipeMotion = CGEventField(rawValue: 123)!
    static let swipeProgress = CGEventField(rawValue: 124)!
    static let swipeFloatProgress = CGEventField(rawValue: 135)!
    private static let swipeMirrored: [UInt32] = [124, 125, 129, 130]
    // The sender's serialization. A mirrored horizontal swipe moves through Spaces the other way.
    static func dockData(_ source: CGEvent, mirrored: Bool) -> Data? {
        guard mirrored, source.getIntegerValueField(swipeMotion) == 1 else { return source.data as Data? }
        guard let event = source.copy() else { return nil }
        for raw in swipeMirrored {
            let field = CGEventField(rawValue: raw)!
            event.setDoubleValueField(field, value: -event.getDoubleValueField(field))
        }
        let progress = Float(event.getDoubleValueField(swipeProgress))
        event.setIntegerValueField(swipeFloatProgress, value: Int64(progress.bitPattern))
        return event.data as Data?
    }
    static func dockSwipe(_ data: Data, at point: CGPoint, phase override: Int64? = nil) -> CGEvent? {
        guard data.count <= 2048, let event = CGEvent(withDataAllocator: nil, data: data as CFData),
            event.type == dock, [1, 2, 4, 8].contains(event.getIntegerValueField(phase))
        else { return nil }
        if let override {
            event.setIntegerValueField(phase, value: override)
            event.setIntegerValueField(CGEventField(rawValue: 134)!, value: override)
        }
        event.location = point
        event.setIntegerValueField(CGEventField(rawValue: 58)!, value: Int64(clamping: DispatchTime.now().uptimeNanoseconds))
        event.setIntegerValueField(CGEventField(rawValue: 169)!, value: Int64(clamping: mach_absolute_time()))
        return event
    }
    static let rotation = CGEventField(rawValue: 114)!
    static func rotate(_ degrees: Double, _ phase: Int64, at point: CGPoint) -> CGEvent? {
        guard degrees.isFinite, abs(degrees) <= 90, [1, 2, 4, 8].contains(phase), let event = CGEvent(source: nil)
        else { return nil }
        event.type = touch
        event.location = point
        event.setIntegerValueField(subtype, value: 5)
        event.setDoubleValueField(rotation, value: degrees)
        event.setIntegerValueField(Self.phase, value: phase)
        return event
    }
}

// MultitouchSupport is optional. Only normalized contact positions are needed;
// the callback never passes framework-owned pointers to another thread.
private typealias Frame = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Void
private typealias Register = @convention(c) (UnsafeRawPointer, Frame) -> Void
private typealias Start = @convention(c) (UnsafeRawPointer, Int32) -> Int32
private typealias Stop = @convention(c) (UnsafeRawPointer) -> Int32
private typealias DeviceList = @convention(c) () -> Unmanaged<CFArray>?
private let contactFrame: Frame = { device, buffer, count, timestamp, _ in
    guard let device, (0...16).contains(count) else { return }
    var points = [CGPoint]()
    if let buffer {
        for i in 0..<Int(count) {
            // MTTouch on Apple Silicon: timestamp aligned at 8, state at 20, normalized vector at 32.
            let record = buffer.advanced(by: i * 96)
            let state = record.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard state == 3 || state == 4 else { continue }
            let x = record.loadUnaligned(fromByteOffset: 32, as: Float.self)
            let y = record.loadUnaligned(fromByteOffset: 36, as: Float.self)
            guard (0...1).contains(x), (0...1).contains(y) else { return }
            points.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
        }
    }
    let id = UInt(bitPattern: device)
    let snapshot = points
    DispatchQueue.main.async { TouchReader.active?.deliver(id, snapshot, timestamp) }
}

final class TouchReader {
    fileprivate static weak var active: TouchReader?
    private static let library = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private var devices: CFArray?
    private var ids = Set<UInt>()
    private var stopDevice: Stop?
    private var unregister: Register?
    private var callback: ((UInt, [CGPoint], Double) -> Void)?
    fileprivate func deliver(_ id: UInt, _ points: [CGPoint], _ time: Double) {
        if ids.contains(id) { callback?(id, points, time) }
    }
    func start(_ action: @escaping (UInt, [CGPoint], Double) -> Void) -> Bool {
        stop()
        guard let library = Self.library, let make = dlsym(library, "MTDeviceCreateList"),
            let add = dlsym(library, "MTRegisterContactFrameCallback"),
            let remove = dlsym(library, "MTUnregisterContactFrameCallback"),
            let begin = dlsym(library, "MTDeviceStart"), let end = dlsym(library, "MTDeviceStop"),
            let devices = unsafeBitCast(make, to: DeviceList.self)()?.takeRetainedValue()
        else { return false }
        self.devices = devices
        stopDevice = unsafeBitCast(end, to: Stop.self)
        unregister = unsafeBitCast(remove, to: Register.self)
        callback = action
        Self.active = self
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index) else { continue }
            unsafeBitCast(add, to: Register.self)(device, contactFrame)
            _ = unsafeBitCast(begin, to: Start.self)(device, 0)
            ids.insert(UInt(bitPattern: device))
        }
        return !ids.isEmpty
    }
    func stop() {
        if Self.active === self { Self.active = nil }
        for id in ids {
            guard let device = UnsafeRawPointer(bitPattern: id) else { continue }
            unregister?(device, contactFrame)
            _ = stopDevice?(device)
        }
        ids.removeAll()
        devices = nil
        callback = nil
    }
}
