import Carbon
import Cocoa

private let tag: Int64 = 0x4d_4252_4944_4745
private let wheelFields: [CGEventField] = [
    .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
    .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
    .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
    .scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase, .scrollWheelEventMomentumPhase,
]
// Media keys arrive as NX_SYSDEFINED events, subtype 8. Forward the ones that act
// on the computer being used; keyboard backlight, power and eject stay local.
enum MediaKey {
    static let type = CGEventType(rawValue: 14)!
    // 0/1 volume, 7 mute, 2/3 display brightness, 16-20 playback.
    static let forwarded: Set<Int> = [0, 1, 2, 3, 7, 16, 17, 18, 19, 20]
    static func decode(_ event: CGEvent) -> (code: Int, down: Bool, repeated: Bool)? {
        guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8 else { return nil }
        let data = ns.data1
        let state = (data & 0xFF00) >> 8
        guard state == 0xA || state == 0xB else { return nil }
        return ((data & 0xFFFF_0000) >> 16, state == 0xA, data & 1 != 0)
    }
    static func make(_ code: Int, down: Bool, repeated: Bool) -> CGEvent? {
        let state = down ? 0xA : 0xB
        return NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state) << 8),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 8,
            data1: (code << 16) | (state << 8) | (repeated ? 1 : 0), data2: -1)?.cgEvent
    }
}

private let modifierMasks: [UInt16: UInt64] = [
    54: 0x10, 55: 8, 56: 2, 60: 4, 58: 0x20, 61: 0x40, 59: 1, 62: 0x2000,
    63: CGEventFlags.maskSecondaryFn.rawValue,
]
private let modifierCodes = Set(modifierMasks.keys)
private func modifierFlags<S: Sequence>(_ codes: S) -> UInt64 where S.Element == UInt16 {
    codes.reduce(0) { flags, code in
        let shared: CGEventFlags
        switch code {
        case 54, 55: shared = .maskCommand
        case 56, 60: shared = .maskShift
        case 58, 61: shared = .maskAlternate
        case 59, 62: shared = .maskControl
        default: shared = []
        }
        return flags | shared.rawValue | (modifierMasks[code] ?? 0)
    }
}

// Where the pointer is going, for the cursor veil and the crossing hint.
// Signed PeerEdge value, or zero for a shortcut transfer.
enum Handoff: Equatable {
    case leaving(CGPoint, Int)
    case arriving(CGPoint, Int)
    case home
}

final class Input {
    let link: Link
    #if TESTING
        var recorded: [CGEvent] = []
        func simulate(_ event: CGEvent) -> Bool { filter(event.type, event) }
        func prepare(mini: Bool, nativeExpose: Bool = false) {
            route = Routing(mini: mini)
            nativeAppExpose = nativeExpose
        }
        func simulateTapTimeout() { _ = filter(.tapDisabledByTimeout, CGEvent(source: nil)!) }
        func simulateReturn() { returnPending = true }
        var performed: [GestureAction] = []
        var handoffs: [Handoff] = []
    #endif
    var handoff: (Handoff) -> Void = { _ in }
    private func announce(_ h: Handoff) {
        #if TESTING
            handoffs.append(h)
        #endif
        handoff(h)
    }
    var gestureMap = GestureMap.current()
    var updated: () -> Void = {}
    var emergency: () -> Void = {}
    var edge: PeerEdge = .right
    var edges = true
    var shortcuts = Shortcuts()
    var gesturesEnabled = true { didSet { configureGestures() } }
    var stepZoom = false
    var reversed = false
    var gestureStatus: (String) -> Void = { _ in }
    private var readers = [UInt: Contacts]()
    private let touchReader = TouchReader()
    private var magnifying = false
    private var rotating = false
    private var hasReader = false
    private var touchUntil = 0.0
    // Last dock swipe forwarded by this Mac, and the frame of a swipe still open here.
    private var dockForwarded = -10.0
    private var gestureSession = 0
    private var openSwipe: Data?
    // A receiver with App Exposé explicitly enabled can handle the whole
    // interaction in Dock. Never enumerate windows on its first swipe frame.
    private var nativeAppExpose = false
    private var overviewWasClosed = false
    private var overviewStart = 0.0
    private var overviewCheck: DispatchWorkItem?
    var overviewVisible: () -> Bool? = SystemGesture.overviewVisible
    private let shake = ShakeLocator()
    // The system's own dock swipes reach the other Mac frame by frame and follow the fingers.
    private static let dockDriven: Set<GestureAction> = [
        .spaceLeft, .spaceRight, .missionControl, .appExpose, .launchpad, .showDesktop,
    ]
    private func configureGestures() {
        gestureSession &+= 1
        touchReader.stop()
        readers.removeAll()
        hasReader = false
        touchUntil = 0
        guard gesturesEnabled, route.pointerAway, tap != nil else {
            gestureStatus(gesturesEnabled ? "指针切到对端后启用" : "已关闭")
            return
        }
        var sawFrame = false
        gestureMap = GestureMap.current()
        hasReader = touchReader.start { [weak self] id, points, time in
            guard let self, self.route.pointerAway, self.link.online else { return }
            if !sawFrame && !points.isEmpty {
                sawFrame = true
                self.gestureStatus("已检测到触控板输入")
            }
            if points.count >= 3 { self.touchUntil = ProcessInfo.processInfo.systemUptime + 0.12 }
            switch self.readers[id, default: Contacts()].process(
                points, time: time, map: self.gestureMap, stepZoom: self.stepZoom)
            {
            case .action(let action)?:
                let sent = self.reversed ? action.mirrored : action
                guard Self.dockDriven.contains(action) else {
                    self.link.send(.gesture(sent))
                    self.gestureStatus("已发送 · " + sent.label)
                    return
                }
                // Fallback only: the live swipe normally arrives first or right after.
                // Measure the age of this contact sequence in the device clock.
                // A previous swipe must not suppress a new, independent gesture.
                guard let cutoff = self.readers[id]?.fallbackCutoff(
                    time: time, uptime: ProcessInfo.processInfo.systemUptime) else { return }
                let session = self.gestureSession
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, self.route.pointerAway, self.gestureSession == session,
                        self.dockForwarded < cutoff else { return }
                    self.link.send(.gesture(sent))
                    self.gestureStatus("已发送 · " + sent.label)
                }
            case .zoomStep(let larger)?:
                self.link.send(.zoomStep(larger))
                self.gestureStatus("已发送分级缩放")
            case nil: break
            }
        }
        gestureStatus(hasReader ? "等待触控板输入" : "未检测到触控板，仍可用原生捏合")
    }
    private var tap: CFMachPort?
    private var loopSource: CFRunLoopSource?
    private(set) var route = Routing(mini: true)
    private var source = CGEventSource(stateID: .privateState)
    var onActivity: () -> Void = {}
    private var nextActivity = 0.0
    private func markActivity() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextActivity else { return }
        nextActivity = now + 0.1
        onActivity()
    }
    var requestFilePaste: () -> Bool = { false }
    private var consumingRemotePaste = false
    func finishFilePaste() {
        guard !screenLocked, !secureInput else { return }
        for down in [true, false] {
            post(CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down),
                CGEventFlags.maskCommand.rawValue, gesture: true)
        }
    }
    private var ignored = Set<UInt16>()
    private var inboundKeys = [UInt16: Bool]()
    private var inboundButtons = Set<Int>()
    private var outboundButtons = Set<Int>()
    private var outboundMedia = Set<Int>()
    private var returnPending = false
    private var missingKeys = Set<UInt16>()
    private var missingButtons = Set<Int>()
    private var incomingSide = 0
    // True while the other Mac's pointer is on this Mac's screens.
    private(set) var remoteIn = false {
        didSet { if remoteIn != oldValue { updated() } }
    }
    private var cursor: CGPoint?
    #if TESTING
        var testPosition: CGPoint? { cursor }
        func testScreens(_ frames: [CGRect]) { screens = frames }
    #endif
    private var screens: [CGRect] = []
    private var outgoingSide = 0
    private var departureScreen: CGRect?
    private var main: CGRect { CGDisplayBounds(CGMainDisplayID()) }
    init(_ link: Link) {
        self.link = link
        source?.localEventsSuppressionInterval = 0
        source?.setLocalEventsFilterDuringSuppressionState(
            CGEventFilterMask(rawValue: 7), state: .eventSuppressionStateRemoteMouseDrag)
        refreshScreens()
    }
    // Called on every health tick: a list read while the display slept can be
    // empty, and an empty list would silently disable every screen-edge crossing.
    func refreshScreens() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        CGGetActiveDisplayList(32, &ids, &count)
        if count == 0 { CGGetOnlineDisplayList(32, &ids, &count) }
        let frames = ids.prefix(Int(count)).map { CGDisplayBounds($0) }.filter { !$0.isEmpty }
        if !frames.isEmpty && frames != screens { screens = frames }
    }
    var layoutReceived: (Int, Double) -> Void = { _, _ in }
    var hardwareReceived: ([String]) -> Void = { _ in }
    // Synthetic gestures are posted at the session level except on the lock screen.
    var screenLocked = false
    // The local pointer is pressed against the seam toward the other Mac.
    func atSeam(_ point: CGPoint, dx: Double, dy: Double) -> Bool {
        edges && Crossing.exitScreen(at: point, dx: dx, dy: dy, edge: edge, screens: screens) != nil
    }
    func start(mini: Bool) -> Bool {
        stop()
        nativeAppExpose = SystemGesture.nativeAppExposeEnabled()
        route = Routing(mini: mini)
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .scrollWheel, Gestures.touch, Gestures.dock, MediaKey.type,
        ]
        let mask = types.reduce(UInt64(0)) { $0 | (1 << $1.rawValue) }
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    let input = Unmanaged<Input>.fromOpaque(context!).takeUnretainedValue()
                    return input.filter(type, event) ? nil : Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        tap = port
        loopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }
    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        if let loopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), loopSource, .commonModes) }
        tap = nil
        configureGestures()
        loopSource = nil
        releaseKeys()
        releasePointer()
        route = Routing(mini: route.mini)
        outgoingSide = 0
        departureScreen = nil
        missingKeys.removeAll()
        missingButtons.removeAll()
        ignored.removeAll()
        consumingRemotePaste = false
        outboundButtons.removeAll()
        outboundMedia.removeAll()
        announce(.home)
    }
    // Only check inputs already tracked as down. Two successive misses avoid racing
    // with the normal release event while the session event tap is draining.
    func reconcile(keyDown: (UInt16) -> Bool, buttonDown: (Int) -> Bool, flags: UInt64) {
        guard link.online else { return }
        // A modifier can still have its side-specific HID bit set even when
        // keyState misses it. Only repair a release if both sources agree.
        let keys = route.held.filter { code in
            !keyDown(code) && flags & (modifierMasks[code] ?? 0) == 0
        }
        let buttons = outboundButtons.filter { !buttonDown($0) }
        let before = route.keyboardAway
        for code in missingKeys.intersection(keys) {
            if route.key(code, down: false) {
                link.send(.key(code, false, modifierMasks[code] != nil, false, flags))
            }
        }
        for b in missingButtons.intersection(buttons) {
            outboundButtons.remove(b)
            link.send(.button(b, false, 1, flags))
        }
        missingKeys = keys.intersection(route.held)
        missingButtons = buttons.intersection(outboundButtons)
        if before != route.keyboardAway { updated() }
    }
    // Secure input belongs to the local keyboard, not the network session.
    // Drop only local key forwarding. Never query protected keyboard state.
    #if TESTING
        var secureInput = false
    #else
        private var secureInput: Bool { IsSecureEventInputEnabled() }
    #endif
    private func releaseOutboundKeys() {
        if !route.held.isEmpty {
            if route.keyboardAway { link.send(.releaseKeys) }
            for code in route.held { _ = route.key(code, down: false) }
            updated()
        }
        missingKeys.removeAll()
        ignored.removeAll()
        for code in outboundMedia { link.send(.media(code, false, false)) }
        outboundMedia.removeAll()
    }
    func checkHealth() {
        guard link.online else { return }
        if secureInput { releaseOutboundKeys(); return }
        guard let tap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if !CGEvent.tapIsEnabled(tap: tap) { link.recover("输入监听异常，正在重连") }
            return
        }
        if route.held.isEmpty && outboundButtons.isEmpty { return }
        reconcile(
            keyDown: { CGEventSource.keyState(.hidSystemState, key: $0) },
            buttonDown: { index in
                guard let button = CGMouseButton(rawValue: UInt32(clamping: index)) else { return false }
                return CGEventSource.buttonState(.hidSystemState, button: button)
            }, flags: CGEventSource.flagsState(.hidSystemState).rawValue)
    }
    func choose(_ mode: Mode) {
        guard link.online else { return }
        let wasAway = route.pointerAway
        route.set(mode)
        if wasAway != route.pointerAway { switchPointer(crossing: false) }
        updated()
    }
    func togglePointer() {
        guard link.online else { return }
        route.point(!route.pointerAway)
        switchPointer(crossing: false)
        updated()
    }
    private func switchPointer(crossing: Bool, y: Double = 0.5, at exit: CGPoint? = nil) {
        // Keep the event tap fast. Loading a trackpad driver can involve IPC.
        DispatchQueue.main.async { [weak self] in self?.configureGestures() }
        outboundButtons.removeAll()
        missingButtons.removeAll()
        if route.pointerAway {
            // Ignore the previous controller's in-flight motion until its stop arrives.
            if incomingSide != 0 { returnPending = true }
            remoteIn = false
            outgoingSide = crossing ? edge.rawValue : 0
            link.send(.enter(outgoingSide, y))
            announce(.leaving(exit ?? CGEvent(source: nil)?.location ?? .zero, outgoingSide))
        } else {
            outgoingSide = 0
            departureScreen = nil
            link.send(.stopPointer)
            announce(.home)
        }
    }
    private func shortcut(_ code: UInt16) -> Bool {
        if code == 53 {
            emergency()
            return true
        }
        switch shortcuts.codes.firstIndex(of: Int(code)) {
        case 0:
            let keys = !route.keyboardAway
            choose(route.pointerAway ? (keys ? .both : .pointer) : (keys ? .keyboard : .local))
        case 1: togglePointer()
        case 2: choose(route.pointerAway && route.keyboardAway ? .local : .both)
        case 3: choose(route.mode == .follow ? .local : .follow)
        default: return false
        }
        return true
    }
    private func filter(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout {
            if let tap, !secureInput { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if type == .tapDisabledByUserInput {
            if !secureInput { emergency() }
            return false
        }
        let field = event.getIntegerValueField
        guard link.online, field(.eventSourceUserData) != tag else { return false }
        markActivity()
        if type == .keyDown || type == .keyUp || type == .flagsChanged || type == MediaKey.type {
            if secureInput {
                releaseOutboundKeys()
                return false
            }
        }
        var flags = event.flags.rawValue
        if type == MediaKey.type {
            guard let media = MediaKey.decode(event), MediaKey.forwarded.contains(media.code) else { return false }
            // A release follows its press even if the keyboard target changed in between.
            if media.down {
                guard route.keyboardAway else { return false }
                outboundMedia.insert(media.code)
            } else if outboundMedia.remove(media.code) == nil {
                return false
            }
            return link.send(.media(media.code, media.down, media.repeated))
        }
        if type == Gestures.touch || type == Gestures.dock {
            guard route.pointerAway, gesturesEnabled else { return false }
            if type == Gestures.dock {
                guard let data = Gestures.dockData(event, mirrored: reversed) else { return false }
                if field(Gestures.phase) == 1 { gestureStatus("正在发送跟手手势") }
                dockForwarded = ProcessInfo.processInfo.systemUptime
                return link.send(.dock(data))
            }
            if field(Gestures.subtype) == 8 {
                if stepZoom && hasReader { return true }
                let amount = event.getDoubleValueField(Gestures.amount)
                let phase = field(Gestures.phase)
                guard amount.isFinite, abs(amount) <= 4, [1, 2, 4, 8].contains(phase) else { return false }
                if phase == 1 { gestureStatus("正在发送原生捏合") }
                return link.send(.magnify(amount, phase))
            }
            if field(Gestures.subtype) == 5 {
                let degrees = event.getDoubleValueField(Gestures.rotation)
                let phase = field(Gestures.phase)
                guard degrees.isFinite, abs(degrees) <= 90, [1, 2, 4, 8].contains(phase) else { return false }
                return link.send(.rotate(degrees, phase))
            }
            return hasReader && field(Gestures.subtype) == 23
        }
        // Forwarded modifiers never reach this Mac's session, so its own pointer
        // events may not mention them.
        if type != .keyDown && type != .keyUp && type != .flagsChanged {
            if route.pointerAway {
                flags |= modifierFlags(route.held)
            } else if !inboundKeys.isEmpty {
                // A local wheel, drag or click bypasses receive(). Preserve the
                // mouse's own flags and deltas while adding the other keyboard.
                let held = inboundModifierFlags
                if held & ~flags != 0 { event.flags = CGEventFlags(rawValue: flags | held) }
            }
        }
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            let code = UInt16(truncatingIfNeeded: field(.keyboardEventKeycode))
            missingKeys.remove(code)
            if ignored.contains(code) {
                if type == .keyUp {
                    ignored.remove(code)
                    return true
                }
                if field(.keyboardEventAutorepeat) != 0 { return true }
                // The shortcut release may have been lost during a secure-input transition.
                ignored.remove(code)
            }
            if type == .keyDown, code == 9, !route.keyboardAway, !screenLocked,
                withHeld(flags) & 0x1e0000 == CGEventFlags.maskCommand.rawValue, requestFilePaste() {
                ignored.insert(code)
                return true
            }
            if type == .keyDown, flags & 0x1e0000 == 0xc0000, field(.keyboardEventAutorepeat) == 0, shortcut(code) {
                ignored.insert(code)
                return true
            }
            let modifier = type == .flagsChanged
            let down: Bool
            if modifier {
                if let mask = modifierMasks[code] {
                    down = (flags & mask) != 0
                } else {
                    return route.keyboardAway && link.send(.key(code, false, true, false, flags))
                }
            } else {
                down = type == .keyDown
            }
            let before = route.keyboardAway
            let away = route.key(code, down: down)
            if before != route.keyboardAway { updated() }
            return away && link.send(.key(code, down, modifier, field(.keyboardEventAutorepeat) != 0, flags))
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let down = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            let button = Int(field(.mouseEventButtonNumber))
            missingButtons.remove(button)
            if down {
                link.send(route.click())
                carryModifiers(flags)
                updated()
            }
            if !route.pointerAway {
                cursor = event.location
                return false
            }
            if down {
                outboundButtons.insert(button)
            } else if outboundButtons.remove(button) == nil {
                return false
            }
            return link.send(.button(button, down, Int(field(.mouseEventClickState)), flags))
        case .scrollWheel:
            if route.pointerAway && ProcessInfo.processInfo.systemUptime < touchUntil { return true }
            return route.pointerAway && link.send(.scroll(wheelFields.map { field($0) }, flags))
        default:
            // The double fields keep the fractional trackpad displacement the integer fields round away.
            let dx = event.getDoubleValueField(.mouseEventDeltaX)
            let dy = event.getDoubleValueField(.mouseEventDeltaY)
            if route.pointerAway { return link.send(.move(dx, dy, flags)) }
            let pos = event.location
            cursor = pos
            // Buttons the other Mac pressed here only matter while its pointer is here.
            // A release lost on the way must not block every later crossing.
            if !remoteIn && !inboundButtons.isEmpty {
                for b in inboundButtons { button(b, false, 1, 0) }
                inboundButtons.removeAll()
            }
            if edges, route.canCross, type == .mouseMoved, inboundButtons.isEmpty,
                let rect = Crossing.exitScreen(at: pos, dx: dx, dy: dy, edge: edge, screens: screens)
            {
                route.point(true)
                departureScreen = rect
                switchPointer(crossing: true, y: edge.fraction(pos, in: rect), at: pos)
                updated()
                return true
            }
            return false
        }
    }

    private var inboundModifierFlags: UInt64 {
        modifierFlags(inboundKeys.lazy.filter { $0.value }.map { $0.key })
    }
    // Every pointer event overwrites the system's record of held modifiers with its
    // own flags. Leaving one out releases Command in the middle of a drag.
    private func withHeld(_ flags: UInt64) -> UInt64 {
        flags | inboundModifierFlags | (route.keyboardAway ? 0 : modifierFlags(route.held))
    }
    private func carryModifiers(_ flags: UInt64) {
        let codes = route.carry(modifierCodes)
        guard !codes.isEmpty else { return }
        let away = route.pointerAway
        for code in codes {
            if away {
                link.send(.key(code, true, true, false, modifierFlags(codes)))
            } else {
                link.send(.key(code, false, true, false, 0))
            }
            // The physical key is still down, so only the session is told, not the HID state.
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: !away)
            e?.type = .flagsChanged
            post(e, away ? 0 : modifierFlags(codes), gesture: true)
        }
    }

    // Keys, buttons, motion and scrolling enter at the HID level, exactly where a
    // local keyboard and mouse would. The window server then tracks held modifiers
    // (Command-drag of menu bar items), shake-to-locate sees the motion, and the
    // login window receives typing. Our own tap recognizes the tag and lets them pass.
    private func post(_ e: CGEvent?, _ flags: UInt64, gesture: Bool = false) {
        guard let e else { return }
        e.flags = CGEventFlags(rawValue: flags)
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        #if TESTING
            recorded.append(e)
        #else
            e.post(tap: gesture && !screenLocked ? .cgSessionEventTap : .cghidEventTap)
        #endif
    }
    private func key(_ code: UInt16, _ down: Bool, _ modifier: Bool, _ repeated: Bool, _ flags: UInt64) {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        if modifier { e?.type = .flagsChanged }
        if repeated { e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        post(e, flags)
    }
    private func releaseKeys() {
        for modifier in [false, true] {
            for (code, isModifier) in inboundKeys where isModifier == modifier {
                key(code, false, modifier, false, 0)
            }
        }
        inboundKeys.removeAll()
    }
    static func overviewDelay(_ elapsed: TimeInterval) -> TimeInterval {
        max(0.14, 0.28 - max(0, elapsed))
    }
    private func cancelOverviewCheck() {
        overviewCheck?.cancel()
        overviewCheck = nil
        overviewWasClosed = false
    }
    private func releasePointer() {
        cancelOverviewCheck()
        if magnifying {
            post(Gestures.magnify(0, 8, at: position), 0, gesture: true)
            magnifying = false
        }
        if rotating {
            post(Gestures.rotate(0, 8, at: position), 0, gesture: true)
            rotating = false
        }
        // Never leave Mission Control or a Space half dragged.
        if let openSwipe {
            post(Gestures.dockSwipe(openSwipe, at: position, phase: 8), 0, gesture: true)
            self.openSwipe = nil
        }
        shake.reset()
        for b in inboundButtons { button(b, false, 1, 0) }
        inboundButtons.removeAll()
        returnPending = false
        incomingSide = 0
        cursor = nil
        remoteIn = false
    }
    private var position: CGPoint { cursor ?? CGEvent(source: nil)?.location ?? .zero }
    private func button(_ b: Int, _ down: Bool, _ count: Int, _ flags: UInt64) {
        let type: CGEventType =
            b == 0
            ? (down ? .leftMouseDown : .leftMouseUp)
            : b == 1 ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .otherMouseDown : .otherMouseUp)
        guard let which = CGMouseButton(rawValue: UInt32(b)) else { return }
        let e = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: which)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        e?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(b))
        post(e, flags)
    }
    private func warp(edge: PeerEdge, fraction: Double, returning: CGRect? = nil) {
        let frame =
            returning.flatMap { screens.contains($0) ? $0 : nil }
            ?? edge.outermost(screens) ?? main
        let p = edge.landing(fraction, in: frame)
        cursor = p
        #if !TESTING
            CGWarpMouseCursorPosition(p)
        #endif
    }
    private func move(_ dx: Double, _ dy: Double, _ flags: UInt64) {
        let old = position
        let rect = screens.first { $0.contains(old) } ?? main
        var p = CGPoint(x: old.x + dx, y: old.y + dy)
        if !screens.contains(where: { $0.contains(p) }) {
            p.x = min(rect.maxX - 1, max(rect.minX, p.x))
            p.y = min(rect.maxY - 1, max(rect.minY, p.y))
        }
        if let seam = PeerEdge(rawValue: -incomingSide), inboundButtons.isEmpty,
            let exit = Crossing.exitScreen(at: p, dx: dx, dy: dy, edge: seam, screens: screens)
        {
            returnPending = true
            link.send(.leave(seam.fraction(p, in: exit)))
            incomingSide = 0
            remoteIn = false
            return
        }
        cursor = p
        let b = inboundButtons.min()
        let type: CGEventType =
            b == nil ? .mouseMoved : b == 0 ? .leftMouseDragged : b == 1 ? .rightMouseDragged : .otherMouseDragged
        let e = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: p,
            mouseButton: CGMouseButton(rawValue: UInt32(b ?? 0)) ?? .left)
        e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        post(e, flags)
        shake.feed(dx: dx, dy: dy)
    }
    private func chord(_ code: UInt16, control: Bool, command: Bool) {
        var flags: UInt64 = 0
        if control { flags |= CGEventFlags.maskControl.rawValue | 1 }
        if command { flags |= CGEventFlags.maskCommand.rawValue | 8 }
        if control { key(59, true, true, false, flags & ~(CGEventFlags.maskCommand.rawValue | 8)) }
        if command { key(55, true, true, false, flags) }
        key(code, true, false, false, flags)
        key(code, false, false, false, flags)
        if command { key(55, false, true, false, control ? CGEventFlags.maskControl.rawValue | 1 : 0) }
        if control { key(59, false, true, false, 0) }
    }
    private func perform(_ gesture: GestureAction) {
        #if TESTING
            performed.append(gesture)
            let dock: (String) -> Bool = { _ in false }
        #else
            let dock = SystemGesture.dock
        #endif
        switch gesture {
        case .spaceLeft: action(123)
        case .spaceRight: action(124)
        case .missionControl: if !dock("com.apple.expose.awake") { action(126) }
        case .appExpose: if !dock("com.apple.expose.front.awake") { action(125) }
        case .showDesktop: if !dock("com.apple.showdesktop.awake") { key(103, true, false, false, 0); key(103, false, false, false, 0) }
        case .launchpad:
            #if !TESTING
                if !dock("com.apple.launchpad.toggle") { SystemGesture.openApps() }
            #endif
        case .lookUp: chord(2, control: true, command: true)
        case .notificationCenter:
            #if !TESTING
                SystemGesture.notificationCenter()
            #endif
        case .pageBack: chord(33, control: false, command: true)
        case .pageForward: chord(30, control: false, command: true)
        }
    }
    private func action(_ code: UInt16, command: Bool = false) {
        let modifier: UInt16 = command ? 55 : 59
        let flags: UInt64 = command ? 0x100008 : 0x40001
        // Real arrow keys carry the fn and keypad flags. The system Space and
        // Mission Control shortcuts only match when those flags are present.
        let arrow: UInt64 = (123...126).contains(code) ? 0xA00000 : 0
        key(modifier, true, true, false, flags)
        key(code, true, false, false, flags | arrow)
        key(code, false, false, false, flags | arrow)
        key(modifier, false, true, false, 0)
    }
    func receive(_ p: Packet) {
        #if !TESTING
            guard tap != nil else { return }
        #endif
        markActivity()
        // Events sent before the peer processed .leave still belong to the old screen.
        // The ordered stopPointer/enter message closes this transition.
        if returnPending {
            switch p {
            case .move, .button, .scroll, .magnify, .rotate, .swipe, .gesture, .zoomStep: return
            default: break
            }
        }
        switch p {
        case .enter, .move, .button, .key, .scroll: Wake.displayActivity()
        default: break
        }
        switch p {
        case .swipe(let direction):
            switch direction {
            case .left: action(124)
            case .right: action(123)
            case .up: action(126)
            case .down: action(125)
            }
        case .gesture(let gesture): perform(gesture)
        case .layout(let edge, let stamp): layoutReceived(edge, stamp)
        case .hardware(let list): hardwareReceived(list)
        case .media(let code, let down, let repeated) where MediaKey.forwarded.contains(code):
            guard let event = MediaKey.make(code, down: down, repeated: repeated) else { return }
            event.setIntegerValueField(.eventSourceUserData, value: tag)
            #if TESTING
                recorded.append(event)
            #else
                // The system volume and brightness handlers listen at the HID level.
                event.post(tap: .cghidEventTap)
            #endif
        case .zoomStep(let larger): action(larger ? 24 : 27, command: true)
        case .dock(let data):
            guard !returnPending, let event = Gestures.dockSwipe(data, at: position) else { return }
            let phase = event.getIntegerValueField(Gestures.phase)
            if phase == 1 {
                cancelOverviewCheck()
                if !nativeAppExpose, event.getIntegerValueField(Gestures.swipeMotion) == 2, !screenLocked {
                    overviewStart = ProcessInfo.processInfo.systemUptime
                    overviewWasClosed = overviewVisible() == false
                }
            }
            openSwipe = phase == 1 || phase == 2 ? data : nil
            post(event, 0, gesture: true)
            guard phase == 4 || phase == 8 else { return }
            // Native vertical frames use positive progress for App Exposé,
            // negative for Mission Control. Ignore short or reversed gestures.
            let progress = event.getDoubleValueField(Gestures.swipeProgress)
            let verify = phase == 4 && event.getIntegerValueField(Gestures.swipeMotion) == 2
                && progress.isFinite && progress >= 0.18 && overviewWasClosed
            cancelOverviewCheck()
            guard verify else { return }
            // Never toggle a working overview off or re-open one just dismissed.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.remoteIn, self.link.online, !self.returnPending,
                    !self.screenLocked, !self.secureInput, self.overviewVisible() == false else { return }
                self.perform(.appExpose)
            }
            overviewCheck = work
            // Let the native animation take priority. Count the time already
            // spent swiping instead of adding a fixed wait after lift-off.
            let elapsed = ProcessInfo.processInfo.systemUptime - overviewStart
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.overviewDelay(elapsed), execute: work)
        case .rotate(let degrees, let phase):
            guard let event = Gestures.rotate(degrees, phase, at: position) else { return }
            if phase == 2 && !rotating { post(Gestures.rotate(0, 1, at: position), 0, gesture: true) }
            rotating = phase == 1 || phase == 2
            post(event, 0, gesture: true)
        case .magnify(let delta, let phase):
            guard let event = Gestures.magnify(delta, phase, at: position) else { return }
            if phase == 2 && !magnifying { post(Gestures.magnify(0, 1, at: position), 0, gesture: true) }
            magnifying = phase == 1 || phase == 2
            post(event, 0, gesture: true)
        case .focus(let dest, let seq):
            route.focus(dest, seq)
            updated()
        case .key(let code, let down, let mod, let repeated, let flags) where code < 256:
            if code == 9, !mod {
                if consumingRemotePaste && (!down || repeated) {
                    if !down { consumingRemotePaste = false }
                    return
                }
                consumingRemotePaste = false
                if down, !screenLocked, !secureInput,
                    withHeld(flags) & 0x1e0000 == CGEventFlags.maskCommand.rawValue, requestFilePaste() {
                    consumingRemotePaste = true
                    return
                }
            }
            if down { inboundKeys[code] = mod } else { inboundKeys[code] = nil }
            key(code, down, mod, repeated, flags)
        case .button(let b, let down, let count, let flags) where (0...31).contains(b):
            if down { cancelOverviewCheck() }
            if down { inboundButtons.insert(b) } else { inboundButtons.remove(b) }
            button(b, down, count, withHeld(flags))
        case .move(let dx, let dy, let flags) where dx.isFinite && dy.isFinite && abs(dx) <= 32768 && abs(dy) <= 32768:
            move(dx, dy, withHeld(flags))
        case .scroll(let values, let flags) where values.count == wheelFields.count:
            let e = CGEvent(
                scrollWheelEvent2Source: source, units: values[6] == 0 ? .line : .pixel, wheelCount: 2,
                wheel1: Int32(clamping: values[0]), wheel2: Int32(clamping: values[1]), wheel3: 0)
            for (field, value) in zip(wheelFields, values) { e?.setIntegerValueField(field, value: value) }
            post(e, withHeld(flags))
        case .enter(let side, let y) where (-2...2).contains(side):
            releasePointer()
            // A new transfer from the other Mac supersedes our outbound session.
            // Otherwise the two physical pointing devices can end up swapped.
            if route.pointerAway {
                route.point(false)
                switchPointer(crossing: false)
                updated()
            }
            remoteIn = true
            if let seam = PeerEdge(rawValue: -side) {
                incomingSide = side
                warp(edge: seam, fraction: y)
                announce(.arriving(position, -side))
            } else if edges {
                // A manual transfer keeps the current position but can still return at the seam.
                incomingSide = -edge.rawValue
            }
        case .leave(let y) where route.pointerAway:
            route.point(false)
            let seam = PeerEdge(rawValue: outgoingSide) ?? edge
            warp(edge: seam, fraction: y, returning: departureScreen)
            let landing = position
            switchPointer(crossing: false)
            announce(.arriving(landing, seam.rawValue))
            updated()
        case .stopPointer:
            releasePointer()
        case .releaseKeys: releaseKeys()
        default: break
        }
    }
}
