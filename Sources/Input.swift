import Carbon
import Cocoa

private let tag: Int64 = 0x4d_4252_4944_4745
private let wheelFields: [CGEventField] = [
    .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
    .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
    .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
    .scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase, .scrollWheelEventMomentumPhase,
]
private let modifierMasks: [UInt16: UInt64] = [
    54: 0x10, 55: 8, 56: 2, 60: 4, 58: 0x20, 61: 0x40, 59: 1, 62: 0x2000,
    63: CGEventFlags.maskSecondaryFn.rawValue,
]

final class Input {
    let link: Link
    #if TESTING
        var recorded: [CGEvent] = []
        func simulate(_ event: CGEvent) -> Bool { filter(event.type, event) }
        func prepare(mini: Bool) { route = Routing(mini: mini) }
        func simulateTapTimeout() { _ = filter(.tapDisabledByTimeout, CGEvent(source: nil)!) }
        func simulateReturn() { returnPending = true }
    #endif
    var updated: () -> Void = {}
    var emergency: () -> Void = {}
    var right = true
    var edges = true
    var shortcuts = Shortcuts()
    var gesturesEnabled = true { didSet { configureGestures() } }
    var stepZoom = false
    var reversed = false
    var gestureStatus: (String) -> Void = { _ in }
    private var readers = [UInt: Contacts]()
    private let touchReader = TouchReader()
    private var magnifying = false
    private var hasReader = false
    private var touchUntil = 0.0
    private func configureGestures() {
        touchReader.stop()
        readers.removeAll()
        hasReader = false
        touchUntil = 0
        guard gesturesEnabled, route.pointerAway, tap != nil else {
            gestureStatus(gesturesEnabled ? "指针切到对端后启用" : "已关闭")
            return
        }
        var sawFrame = false
        hasReader = touchReader.start { [weak self] id, points, time in
            guard let self, self.route.pointerAway, self.link.online, !IsSecureEventInputEnabled() else { return }
            if !sawFrame && !points.isEmpty {
                sawFrame = true
                self.gestureStatus("已检测到触控板输入")
            }
            if points.count >= 3 { self.touchUntil = ProcessInfo.processInfo.systemUptime + 0.12 }
            if let packet = self.readers[id, default: Contacts()].process(
                points, time: time, stepZoom: self.stepZoom)
            {
                if case .swipe(let dir) = packet {
                    self.link.send(
                        .swipe(
                            self.reversed && (dir == .left || dir == .right) ? (dir == .left ? .right : .left) : dir
                        ))
                    self.gestureStatus("已发送三指滑动")
                } else {
                    self.link.send(packet)
                    self.gestureStatus("已发送分级缩放")
                }
            }
        }
        gestureStatus(hasReader ? "等待触控板输入" : "未检测到触控板，仍可用原生捏合")
    }
    private var tap: CFMachPort?
    private var loopSource: CFRunLoopSource?
    private(set) var route = Routing(mini: true)
    private var source = CGEventSource(stateID: .privateState)
    private var ignored = Set<UInt16>()
    private var inboundKeys = [UInt16: Bool]()
    private var inboundButtons = Set<Int>()
    private var outboundButtons = Set<Int>()
    private var returnPending = false
    private var missingKeys = Set<UInt16>()
    private var missingButtons = Set<Int>()
    private var incomingSide = 0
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
    func refreshScreens() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        CGGetActiveDisplayList(32, &ids, &count)
        screens = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }
    func start(mini: Bool) -> Bool {
        stop()
        route = Routing(mini: mini)
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .scrollWheel, Gestures.touch, Gestures.dock,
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
        outboundButtons.removeAll()
    }
    // Only check inputs already tracked as down. Two successive misses avoid racing
    // with the normal release event while the session event tap is draining.
    func reconcile(keyDown: (UInt16) -> Bool, buttonDown: (Int) -> Bool, flags: UInt64) {
        guard link.online else { return }
        let keys = route.held.filter { !keyDown($0) }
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
    func checkHealth() {
        guard let tap, link.online, !IsSecureEventInputEnabled() else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            link.recover("输入监听异常，正在重连")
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
    private func switchPointer(crossing: Bool, y: Double = 0.5) {
        // Keep the event tap fast. Loading a trackpad driver can involve IPC.
        DispatchQueue.main.async { [weak self] in self?.configureGestures() }
        outboundButtons.removeAll()
        missingButtons.removeAll()
        if route.pointerAway {
            // Ignore the previous controller's in-flight motion until its stop arrives.
            if incomingSide != 0 { returnPending = true }
            outgoingSide = crossing ? (right ? 1 : -1) : 0
            link.send(.enter(outgoingSide, y))
        } else {
            outgoingSide = 0
            departureScreen = nil
            link.send(.stopPointer)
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
            link.recover("输入监听超时，正在重连")
            return false
        }
        if type == .tapDisabledByUserInput {
            emergency()
            return false
        }
        let field = event.getIntegerValueField
        guard link.online, field(.eventSourceUserData) != tag, !IsSecureEventInputEnabled() else { return false }
        let flags = event.flags.rawValue
        if type == Gestures.touch || type == Gestures.dock {
            guard route.pointerAway, gesturesEnabled else { return false }
            if type == Gestures.dock { return hasReader && ProcessInfo.processInfo.systemUptime < touchUntil }
            if field(Gestures.subtype) == 8 {
                if stepZoom && hasReader { return true }
                let amount = event.getDoubleValueField(Gestures.amount)
                let phase = field(Gestures.phase)
                guard amount.isFinite, abs(amount) <= 4, [1, 2, 4, 8].contains(phase) else { return false }
                if phase == 1 { gestureStatus("正在发送原生捏合") }
                return link.send(.magnify(amount, phase))
            }
            return hasReader && field(Gestures.subtype) == 23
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
            let dx = Int(field(.mouseEventDeltaX))
            let dy = Int(field(.mouseEventDeltaY))
            if route.pointerAway { return link.send(.move(dx, dy, flags)) }
            let pos = event.location
            cursor = pos
            if edges, route.canCross, type == .mouseMoved, inboundButtons.isEmpty,
                let rect = Crossing.exitScreen(at: pos, dx: dx, right: right, screens: screens)
            {
                route.point(true)
                departureScreen = rect
                switchPointer(crossing: true, y: Crossing.fraction(pos.y, in: rect))
                updated()
                return true
            }
            return false
        }
    }

    private func post(_ e: CGEvent?, _ flags: UInt64) {
        guard let e else { return }
        e.flags = CGEventFlags(rawValue: flags)
        e.setIntegerValueField(.eventSourceUserData, value: tag)
        #if TESTING
            recorded.append(e)
        #else
            e.post(tap: .cgSessionEventTap)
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
    private func releasePointer() {
        if magnifying {
            post(Gestures.magnify(0, 8, at: position), 0)
            magnifying = false
        }
        for b in inboundButtons { button(b, false, 1, 0) }
        inboundButtons.removeAll()
        returnPending = false
        incomingSide = 0
        cursor = nil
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
    private func warp(left: Bool, fraction: Double, returning: CGRect? = nil) {
        let frame =
            returning.flatMap { screens.contains($0) ? $0 : nil }
            ?? screens.sorted { left ? $0.minX < $1.minX : $0.maxX > $1.maxX }.first ?? main
        let p = Crossing.landing(left: left, fraction: fraction, in: frame)
        cursor = p
        #if !TESTING
            CGWarpMouseCursorPosition(p)
        #endif
    }
    private func move(_ dx: Int, _ dy: Int, _ flags: UInt64) {
        let old = position
        let rect = screens.first { $0.contains(old) } ?? main
        var p = CGPoint(x: old.x + Double(dx), y: old.y + Double(dy))
        if !screens.contains(where: { $0.contains(p) }) {
            p.x = min(rect.maxX - 1, max(rect.minX, p.x))
            p.y = min(rect.maxY - 1, max(rect.minY, p.y))
        }
        if incomingSide != 0, inboundButtons.isEmpty,
            let exit = Crossing.exitScreen(at: p, dx: dx, right: incomingSide < 0, screens: screens)
        {
            returnPending = true
            link.send(.leave(Crossing.fraction(p.y, in: exit)))
            incomingSide = 0
            return
        }
        cursor = p
        let b = inboundButtons.min()
        let type: CGEventType =
            b == nil ? .mouseMoved : b == 0 ? .leftMouseDragged : b == 1 ? .rightMouseDragged : .otherMouseDragged
        let e = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: p,
            mouseButton: CGMouseButton(rawValue: UInt32(b ?? 0)) ?? .left)
        e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        post(e, flags)
    }
    private func action(_ code: UInt16, command: Bool = false) {
        let modifier: UInt16 = command ? 55 : 59
        let flags: UInt64 = command ? 0x100008 : 0x40001
        key(modifier, true, true, false, flags)
        key(code, true, false, false, flags)
        key(code, false, false, false, flags)
        key(modifier, false, true, false, 0)
    }
    func receive(_ p: Packet) {
        #if !TESTING
            guard tap != nil, !IsSecureEventInputEnabled() else { return }
        #endif
        // Events sent before the peer processed .leave still belong to the old screen.
        // The ordered stopPointer/enter message closes this transition.
        if returnPending {
            switch p {
            case .move, .button, .scroll, .magnify, .swipe, .zoomStep: return
            default: break
            }
        }
        switch p {
        case .swipe(let direction):
            switch direction {
            case .left: action(124)
            case .right: action(123)
            case .up: action(126)
            case .down: action(125)
            }
        case .zoomStep(let larger): action(larger ? 24 : 27, command: true)
        case .magnify(let delta, let phase):
            guard let event = Gestures.magnify(delta, phase, at: position) else { return }
            if phase == 2 && !magnifying { post(Gestures.magnify(0, 1, at: position), 0) }
            magnifying = phase == 1 || phase == 2
            post(event, 0)
        case .focus(let dest, let seq):
            route.focus(dest, seq)
            updated()
        case .key(let code, let down, let mod, let repeated, let flags) where code < 256:
            if down { inboundKeys[code] = mod } else { inboundKeys[code] = nil }
            key(code, down, mod, repeated, flags)
        case .button(let b, let down, let count, let flags) where (0...31).contains(b):
            if down { inboundButtons.insert(b) } else { inboundButtons.remove(b) }
            button(b, down, count, flags)
        case .move(let dx, let dy, let flags) where (-32768...32768).contains(dx) && (-32768...32768).contains(dy):
            move(dx, dy, flags)
        case .scroll(let values, let flags) where values.count == wheelFields.count:
            let e = CGEvent(
                scrollWheelEvent2Source: source, units: values[6] == 0 ? .line : .pixel, wheelCount: 2,
                wheel1: Int32(clamping: values[0]), wheel2: Int32(clamping: values[1]), wheel3: 0)
            for (field, value) in zip(wheelFields, values) { e?.setIntegerValueField(field, value: value) }
            post(e, flags)
        case .enter(let side, let y) where (-1...1).contains(side):
            releasePointer()
            // A new transfer from the other Mac supersedes our outbound session.
            // Otherwise the two physical pointing devices can end up swapped.
            if route.pointerAway {
                route.point(false)
                switchPointer(crossing: false)
                updated()
            }
            if side != 0 {
                incomingSide = side
                warp(left: side > 0, fraction: y)
            } else if edges {
                // A manual transfer keeps the current position but can still return at the seam.
                incomingSide = right ? -1 : 1
            }
        case .leave(let y) where route.pointerAway:
            route.point(false)
            warp(left: outgoingSide == 0 ? !right : outgoingSide < 0, fraction: y, returning: departureScreen)
            switchPointer(crossing: false)
            updated()
        case .stopPointer:
            releasePointer()
        case .releaseKeys: releaseKeys()
        default: break
        }
    }
}
