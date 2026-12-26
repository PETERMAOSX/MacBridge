import AppKit
import CoreGraphics
import Foundation
import Network

var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ title: String) {
    guard condition() else {
        print("FAIL", title)
        exit(1)
    }
    checks += 1
}
func wait(_ seconds: Double = 4, until condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return condition()
}
let directName = PairKey().service + "-Direct"
expect(Link.matchesDirect(directName.lowercased(), expected: directName, interface: "awdl0"), "Bonjour case folding")
expect(Link.matchesDirect(directName, expected: directName, interface: "awdl0"), "original direct name")
expect(!Link.matchesDirect(directName, expected: directName, interface: "en0"), "exclude regular Wi-Fi")
expect(!Link.matchesDirect(directName + "-other", expected: directName, interface: "awdl0"), "exclude other service")
expect(Shortcuts.choices.count == 26 && Shortcuts.letters[45] == "N", "letter keys")
expect(Shortcuts.suggested.map { Shortcuts.letters[$0] } == Array("KTAS"), "suggested shortcuts")
expect(Shortcuts().codes.allSatisfy { $0 == Shortcuts.none }, "no shortcuts by default")
expect(Shortcuts([0, 0, 1, 2]).codes == Shortcuts.standard, "no duplicate shortcuts")
expect(Shortcuts([-1, 17, -1, -1]).codes == [-1, 17, -1, -1], "partly unset shortcuts")
let key = PairKey()
expect(PairKey(key.code.lowercased())?.bytes == key.bytes, "pair key")
expect(PairKey("not a code") == nil && PairKey(String(repeating: "0", count: 31)) == nil, "malformed code")
var mini = Routing(mini: true)
var air = Routing(mini: false)
func apply(_ p: Packet, _ dest: inout Routing) {
    if case .focus(let target, let seq) = p { dest.focus(target, seq) }
}
expect(!mini.keyboardAway && !air.keyboardAway, "local before first click")
let first = mini.click()
apply(first, &air)
expect(air.keyboardAway && !air.pointerAway && !mini.keyboardAway, "mini click redirects Air keyboard only")
expect(air.key(55, down: true), "remote command")
apply(air.click(), &mini)
expect(air.key(8, down: true) && air.key(8, down: false) && air.key(55, down: false), "chord pinned")
expect(!air.keyboardAway && mini.keyboardAway, "Air click redirects mini keyboard")
apply(first, &air)
expect(!air.keyboardAway, "stale click ignored")
mini.point(true)
apply(mini.click(), &air)
expect(!air.keyboardAway && mini.keyboardAway, "crossed mini mouse selects Air")
air.set(.keyboard)
apply(air.click(), &mini)
expect(air.keyboardAway && !air.pointerAway, "fixed keyboard")
air.set(.both)
expect(air.pointerAway && air.keyboardAway, "both")
air.set(.local)
expect(!air.canCross && !air.pointerAway && !air.keyboardAway, "local")
air.set(.follow)
mini.point(false)
let one = mini.click()
let two = air.click()
apply(one, &air)
apply(two, &mini)
expect(air.targetMini == mini.targetMini, "concurrent click convergence")
let a = Link()
let b = Link()
var receivedA = [Packet]()
var receivedB = [Packet]()
var failures = 0
var rtt = false
a.received = { receivedA.append($0) }
b.received = { receivedB.append($0) }
a.latency = { _ in rtt = true }
a.status = { print("server", $0) }
b.status = {
    print("client", $0)
    if $0.contains("失败") { failures += 1 }
}
a.start(key, server: true, host: "")
b.start(PairKey(), server: false, host: "127.0.0.1")
expect(wait { failures > 0 } && !a.online && !b.online, "wrong PSK rejected")
b.stop()
b.start(key, server: false, host: "127.0.0.1")
expect(wait { a.online && b.online }, "TLS over IPv4")
let packets: [Packet] = [
    .focus(true, 3), .key(55, true, true, false, 1_048_584), .key(8, true, false, false, 1_048_584),
    .key(8, false, false, false, 1_048_584), .key(55, false, true, false, 0), .enter(1, 0.5), .move(4, 3, 0),
    .button(0, true, 2, 0), .button(0, false, 2, 0), .scroll([1, 2, 3, 4, 5, 6, 1, 0, 0], 0), .leave(0.55),
    .stopPointer,
]
for p in packets {
    a.send(p)
    b.send(p)
}
expect(wait { receivedA == packets && receivedB == packets }, "ordered duplex transport")
expect(wait { rtt }, "heartbeat")
a.stop()
expect(wait { !b.online }, "disconnect")
expect(!b.send(.move(1, 2, 0)), "offline input dropped")
a.start(key, server: true, host: "")
expect(wait(9) { a.online && b.online }, "automatic reconnect")
expect(receivedA == packets && receivedB == packets, "no replay")
b.stop()
expect(wait { !a.online }, "reverse disconnect")
b.start(key, server: false, host: "")
expect(wait(10) { a.online && b.online }, "Bonjour service resolution")
do {
    let target = Input(a)
    target.prepare(mini: true)
    var requests = 0
    target.requestFilePaste = { requests += 1; return true }
    for down in [true, false] {
        let v = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down)!
        v.flags = .maskCommand
        expect(target.simulate(v), "defer local paste")
        target.receive(.key(9, down, false, false, CGEventFlags.maskCommand.rawValue))
    }
    expect(requests == 2 && target.recorded.isEmpty, "local and remote paste wait for file")
    target.finishFilePaste()
    expect(target.recorded.map { $0.type } == [.keyDown, .keyUp] && target.recorded.allSatisfy {
        $0.flags.contains(.maskCommand) && $0.getIntegerValueField(.keyboardEventKeycode) == 9
    }, "paste once after download")
}
let im = Input(a)
let ia = Input(b)
im.prepare(mini: true)
ia.prepare(mini: false)
a.received = { im.receive($0) }
b.received = { ia.receive($0) }
let click = CGEvent(
    mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 300, y: 200),
    mouseButton: .left)!
let press = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: true)!
let release = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: false)!
press.flags = []
release.flags = []
expect(!im.simulate(click), "mini local mouse passes through")
expect(wait { ia.route.keyboardAway }, "Air selects mini without moving trackpad")
expect(ia.simulate(press) && ia.simulate(release), "Air keys consumed locally")
expect(wait { im.recorded.count == 2 }, "mini receives both events")
expect(
    im.recorded[0].type == .keyDown && im.recorded[1].type == .keyUp
        && im.recorded[0].getIntegerValueField(.keyboardEventKeycode) == 12, "key code and order")
expect(!im.simulate(im.recorded[0]), "no synthetic echo")
expect(!ia.simulate(click) && wait { im.route.keyboardAway }, "Air local click selects mini keyboard")
expect(
    im.simulate(press) && im.simulate(release) && wait { ia.recorded.count == 2 }, "mini keyboard sends back to Air"
)
let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 12, wheel2: -5, wheel3: 0)!
expect(!im.simulate(scroll) && im.route.keyboardAway, "scroll stays local and does not change focus")
im.togglePointer()
expect(im.route.pointerAway, "manual transfer")
expect(im.simulate(scroll) && wait { ia.recorded.count == 3 }, "scroll forwards")
expect(ia.recorded.last?.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -5, "horizontal scroll")
expect(im.simulate(click) && wait { ia.recorded.count == 4 }, "mouse down")
let drag = CGEvent(
    mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: .zero, mouseButton: .left)!
drag.setIntegerValueField(.mouseEventDeltaX, value: 10)
expect(im.simulate(drag) && wait { ia.recorded.last?.type == .leftMouseDragged }, "drag")
expect(im.simulate(press) && wait { ia.recorded.last?.type == .keyDown }, "held key")
ia.stop()
expect(ia.recorded.suffix(2).map(\.type) == [.keyUp, .leftMouseUp], "disconnect releases keys and mouse")
let toggle = CGEvent(keyboardEventSource: nil, virtualKey: 17, keyDown: true)!
toggle.flags = [.maskControl, .maskAlternate]
expect(im.simulate(toggle) && im.route.pointerAway, "unset shortcut is ordinary typing")
im.shortcuts = Shortcuts(Shortcuts.suggested)
expect(im.simulate(toggle) && !im.route.pointerAway, "shortcut returns pointer")
let home = CGRect(x: 0, y: 0, width: 2048, height: 1152)
let remote = CGRect(x: -1710, y: -40, width: 1710, height: 1112)
for left in [false, true] {
    for y in [0.0, 0.01, 0.25, 0.5, 0.73, 0.99, 1] {
        let dest = Crossing.landing(left: left, fraction: y, in: remote)
        expect(
            remote.contains(dest) && abs(Crossing.fraction(dest.y, in: remote) - y) < 0.000001,
            "preserve exit height")
        let back = Crossing.landing(left: !left, fraction: Crossing.fraction(dest.y, in: remote), in: home)
        expect(abs(back.y - y * (home.height - 1)) < 0.001, "round-trip height without drift")
    }
}
func motion(_ x: CGFloat, _ dx: Int, _ dy: Int = 0) -> CGEvent {
    let e = CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: 321),
        mouseButton: .left)!
    e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
    e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
    return e
}
let sourceMac = Input(a)
let otherMac = Input(b)
sourceMac.prepare(mini: true)
otherMac.prepare(mini: false)
a.received = sourceMac.receive
b.received = otherMac.receive
for edge in [PeerEdge.top, .bottom, .right] {
    let sign = edge.positive ? 1 : -1
    let exit = edge.vertical ? CGPoint(x: 670, y: sign > 0 ? home.maxY : 0) : CGPoint(x: home.maxX, y: 321)
    let neighbor = home.offsetBy(dx: edge.vertical ? 0 : home.width, dy: edge.vertical ? CGFloat(sign) * home.height : 0)
    let event = motion(exit.x, edge.vertical ? 0 : sign, edge.vertical ? sign : 0)
    event.location = exit
    sourceMac.edge = edge
    sourceMac.testScreens([home, neighbor])
    otherMac.testScreens([remote])
    expect(!sourceMac.simulate(event), "internal seam stays local")
    sourceMac.testScreens([home])
    expect(sourceMac.simulate(event), "cross outer seam")
    let expected = edge.vertical
        ? CGPoint(x: remote.minX + 670 / (home.width - 1) * (remote.width - 1), y: sign > 0 ? remote.minY + 3 : remote.maxY - 4)
        : CGPoint(x: remote.minX + 3, y: remote.minY + 321 / (home.height - 1) * (remote.height - 1))
    expect(wait { otherMac.testPosition == expected }, "proportional landing")
    expect(otherMac.handoffs.last == .arriving(expected, -edge.rawValue), "arrival hint direction")
    expect(sourceMac.simulate(motion(0, edge.vertical ? 0 : -20, edge.vertical ? -20 * sign : 0)), "reverse motion")
    expect(wait { !sourceMac.route.pointerAway && otherMac.testPosition == nil }, "complete return")
    let back = edge.landing(edge.fraction(exit, in: home), in: home)
    let actual = sourceMac.testPosition ?? .zero
    expect(hypot(actual.x - back.x, actual.y - back.y) < 0.000001, "return to original display \(actual) vs \(back)")
}
sourceMac.edge = .left
otherMac.edge = .right
sourceMac.testScreens([home, remote])
otherMac.testScreens([remote])
expect(!sourceMac.simulate(motion(0, -20)), "internal display edge stays local")
sourceMac.testScreens([home])
sourceMac.choose(.local)
expect(!sourceMac.simulate(motion(0, -12)), "explicit local lock")
sourceMac.choose(.follow)
sourceMac.edges = false
expect(!sourceMac.simulate(motion(0, -12)), "disabled crossing")
sourceMac.edges = true
expect(!sourceMac.simulate(motion(0, 1)) && !sourceMac.simulate(motion(0, 0)), "inward and vertical motion")
expect(!sourceMac.simulate(motion(3, -50)), "inset does not bounce")
sourceMac.handoffs.removeAll()
otherMac.handoffs.removeAll()
expect(sourceMac.simulate(motion(0.25, -1)) && sourceMac.route.pointerAway, "one slow outward move")
let arrival = Crossing.landing(left: false, fraction: Crossing.fraction(321, in: home), in: remote)
expect(wait { otherMac.testPosition == arrival }, "first arrival at matching height")
expect(sourceMac.handoffs == [.leaving(CGPoint(x: 0.25, y: 321), -1)], "source veils at the exit point")
expect(otherMac.handoffs == [.arriving(arrival, 1)], "destination hints at its right edge")
expect(
    sourceMac.simulate(motion(0, -12, 40)) && wait { otherMac.testPosition?.x == arrival.x - 12 }, "remote movement"
)
expect(sourceMac.simulate(motion(0, 40)), "one coalesced reverse swipe")
expect(wait { !sourceMac.route.pointerAway && otherMac.testPosition == nil }, "return finishes on both sides")
let homeLanding = Crossing.landing(left: true, fraction: Crossing.fraction(arrival.y + 40, in: remote), in: home)
expect(sourceMac.testPosition == homeLanding, "return height")
expect(
    sourceMac.handoffs.suffix(2) == [.home, .arriving(homeLanding, -1)],
    "cursor reappears at the landing point, then the hint")
expect(sourceMac.simulate(motion(0, -42)) && wait { otherMac.testPosition == arrival }, "fast second crossing")
expect(otherMac.simulate(motion(0, 1)), "reverse using destination hardware at exclusive maxX")
expect(
    wait { !sourceMac.route.pointerAway && otherMac.route.pointerAway && otherMac.testPosition == nil },
    "one active controller after takeover")
expect(otherMac.simulate(motion(0, 15)) && wait { sourceMac.testPosition?.x == 18 }, "new controller moves pointer")
expect(
    otherMac.simulate(motion(0, -30)) && wait { !otherMac.route.pointerAway && sourceMac.testPosition == nil },
    "takeover returns")
sourceMac.togglePointer()
expect(wait { a.confirmed }, "manual transfer received before local motion")
expect(otherMac.simulate(motion(-5, -1)) == false, "local motion after manual transfer")
expect(
    sourceMac.simulate(motion(0, 4096)) && wait { !sourceMac.route.pointerAway }, "edge return after manual switch")
expect(wait { a.confirmed && b.confirmed }, "transfer messages drained")
sourceMac.stop()
otherMac.stop()
expect(!sourceMac.route.pointerAway && !otherMac.route.pointerAway, "disconnect reclaims devices")
expect(sourceMac.handoffs.last == .home && otherMac.handoffs.last == .home, "disconnect restores cursors")
var paused = false
im.emergency = { paused = true }
let esc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
esc.flags = [.maskControl, .maskAlternate]
expect(im.simulate(esc) && paused, "emergency key intercepted")
// Recovery calls use the same callback path as an expired live connection.
let sender = Input(b)
let receiver = Input(a)
sender.prepare(mini: false)
receiver.prepare(mini: true)
a.received = receiver.receive
b.received = sender.receive
sender.choose(.both)
expect(sender.simulate(press) && sender.simulate(click), "press and drag before lost release")
expect(wait { receiver.recorded.count == 2 }, "initial remote state")
sender.reconcile(keyDown: { _ in false }, buttonDown: { _ in false }, flags: 0)
expect(sender.route.held == [12], "single miss cannot release held chord")
sender.reconcile(keyDown: { _ in true }, buttonDown: { _ in true }, flags: 0)
sender.reconcile(keyDown: { _ in false }, buttonDown: { _ in false }, flags: 0)
expect(sender.route.held == [12], "physical press reset loss timer")
sender.reconcile(keyDown: { _ in false }, buttonDown: { _ in false }, flags: 0)
expect(
    wait { receiver.recorded.count == 4 } && receiver.recorded.suffix(2).map(\.type) == [.keyUp, .leftMouseUp],
    "lost key and mouse release repaired")
expect(sender.route.held.isEmpty, "focus no longer pinned")
receiver.simulateReturn()
receiver.receive(.move(40, 0, 0))
receiver.receive(.button(0, true, 1, 0))
receiver.receive(.scroll([1, 0, 1, 0, 1, 0, 1, 0, 0], 0))
receiver.receive(.magnify(0.1, 2))
receiver.receive(.swipe(.left))
expect(receiver.recorded.count == 4, "suppress stale pointer operations during edge return")
receiver.receive(.stopPointer)
receiver.receive(.enter(0, 0.5))
receiver.receive(.move(1, 0, 0))
expect(receiver.recorded.last?.type == .mouseMoved, "fresh pointer session works")
var shakeDetector = ShakeDetector()
expect(!(0..<20).map { shakeDetector.feed(dx: 2, dy: $0 % 2 == 0 ? 1 : -1, time: Double($0) * 0.01) }.contains(true), "slow wiggle is not a shake")
var casual = false
// Ordinary repositioning: 120-point strokes back and forth at 600 points per second.
for i in 0..<40 { casual = shakeDetector.feed(dx: (i / 10) % 2 == 0 ? 12 : -12, dy: 0, time: 1 + Double(i) * 0.02) || casual }
expect(!casual, "casual back and forth is not a shake")
var shaken = false
// A real shake: 100-point strokes at 2500 points per second.
for i in 0..<30 { shaken = shakeDetector.feed(dx: (i / 4) % 2 == 0 ? 25 : -25, dy: 0, time: 2 + Double(i) * 0.01) || shaken }
expect(shaken, "vigorous shake enlarges the pointer")
expect(!shakeDetector.feed(dx: 1, dy: 0, time: 3), "shake expires")
if let swipe = CGEvent(source: nil) {
    swipe.type = Gestures.dock
    swipe.setIntegerValueField(Gestures.subtype, value: 23)
    swipe.setIntegerValueField(Gestures.phase, value: 2)
    swipe.setIntegerValueField(Gestures.swipeMotion, value: 1)
    swipe.setDoubleValueField(Gestures.swipeProgress, value: 0.4)
    let before = receiver.recorded.count
    receiver.receive(.dock(Gestures.dockData(swipe, mirrored: true)!))
    let posted = receiver.recorded.last
    expect(receiver.recorded.count == before + 1 && posted?.type == Gestures.dock
        && abs((posted?.getDoubleValueField(Gestures.swipeProgress) ?? 0) + 0.4) < 1e-6, "dock swipe frame replayed and mirrored")
    receiver.receive(.stopPointer)
    expect(receiver.recorded.last?.type == Gestures.dock && receiver.recorded.last?.getIntegerValueField(Gestures.phase) == 8,
        "open swipe cancelled when the pointer leaves")
    let count = receiver.recorded.count
    receiver.receive(.dock(Data("not an event".utf8)))
    expect(receiver.recorded.count == count, "malformed dock frame ignored")
    receiver.receive(.enter(0, 0.5))
}
expect(Input.overviewDelay(0.3) == 0.14, "long swipe already gave the system time to respond")
expect(Input.overviewDelay(0.04) > 0.23, "fast flick leaves time for native overview")
// Positive vertical progress is App Exposé, negative is Mission Control.
do {
    let target = Input(a)
    target.prepare(mini: true)
    target.receive(.enter(0, 0.5))
    var visible = false
    target.overviewVisible = { visible }
    func frame(_ phase: Int64, _ progress: Double) {
        let event = CGEvent(source: nil)!
        event.type = Gestures.dock
        event.setIntegerValueField(Gestures.subtype, value: 23)
        event.setIntegerValueField(Gestures.phase, value: phase)
        event.setIntegerValueField(Gestures.swipeMotion, value: 2)
        event.setDoubleValueField(Gestures.swipeProgress, value: progress)
        target.receive(.dock(Gestures.dockData(event, mirrored: false)!))
    }
    frame(1, 0.007); frame(2, 0.27); frame(4, 0.457)
    expect(wait(1) { target.performed == [.appExpose] }, "unhandled four-finger down opens App Expose")
    frame(1, 0.005); frame(4, 0.54)
    visible = true
    RunLoop.main.run(until: Date().addingTimeInterval(0.36))
    expect(target.performed.count == 1, "successful native swipe does not toggle off")
    frame(1, 0.005); visible = false; frame(4, 0.54)
    RunLoop.main.run(until: Date().addingTimeInterval(0.36))
    expect(target.performed.count == 1, "down to exit Mission Control stays closed")
    for (phase, progress) in [(Int64(4), -0.5), (8, 0.6), (4, 0.02)] {
        frame(1, 0.005); frame(phase, progress)
        RunLoop.main.run(until: Date().addingTimeInterval(0.33))
        expect(target.performed.count == 1, "up, cancellation and reversal do not open App Expose")
    }
    frame(1, 0.005); frame(4, 0.54); target.receive(.stopPointer)
    RunLoop.main.run(until: Date().addingTimeInterval(0.33))
    expect(target.performed.count == 1, "pointer return cancels delayed App Expose")
    target.prepare(mini: true, nativeExpose: true)
    target.receive(.enter(0, 0.5))
    var queries = 0
    target.overviewVisible = { queries += 1; return false }
    let before = target.recorded.count
    frame(1, 0.0057); frame(2, 0.2348); frame(4, 0.8072)
    frame(1, 0.007); frame(2, 0.26); frame(8, 0.049)
    RunLoop.main.run(until: Date().addingTimeInterval(0.32))
    expect(queries == 0 && target.performed.count == 1, "native App Expose skips queries and fallback")
    expect(target.recorded.dropFirst(before).map { $0.getIntegerValueField(Gestures.phase) } == [1,2,4,1,2,8],
        "native finish and cancelled reversal forward every frame")
}
let middle = CGDisplayBounds(CGMainDisplayID())
let here = receiver.testPosition ?? CGEvent(source: nil)?.location ?? .zero
// Move toward the middle of the main display so no screen edge clamps the result.
let sx: Double = here.x < middle.midX ? 1 : -1, sy: Double = here.y < middle.midY ? 1 : -1
receiver.receive(.move(sx, sy, 0))
let beforeFraction = receiver.testPosition ?? .zero
receiver.receive(.move(0.25 * sx, 0.5 * sy, 0))
receiver.receive(.move(0.25 * sx, 0.5 * sy, 0))
expect(
    receiver.testPosition.map { abs($0.x - beforeFraction.x - 0.5 * sx) < 1e-9 && abs($0.y - beforeFraction.y - sy) < 1e-9 } == true
        && receiver.recorded.last?.getIntegerValueField(.mouseEventDeltaY) == Int64(sy),
    "sub-pixel motion accumulates")
// Modifiers held on one Mac apply to clicks, drags and motion on the other, even
// when the pointer event itself does not mention them.
func modifierEvent(_ code: UInt16, _ flags: UInt64) -> CGEvent {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: flags != 0)!
    e.type = .flagsChanged
    e.flags = CGEventFlags(rawValue: flags)
    return e
}
func plainMouse(_ type: CGEventType) -> CGEvent {
    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)!
    e.flags = []
    return e
}
for (code, bits, mask) in [(UInt16(55), UInt64(0x100008), CGEventFlags.maskCommand), (56, 0x20002, .maskShift)] {
    expect(sender.simulate(modifierEvent(code, bits)), "modifier forwarded")
    expect(sender.simulate(plainMouse(.leftMouseDown)) && wait { receiver.recorded.last?.type == .leftMouseDown }, "modified click")
    expect(receiver.recorded.last?.flags.contains(mask) == true, "click keeps the held modifier")
    expect(sender.simulate(plainMouse(.leftMouseDragged)) && wait { receiver.recorded.last?.type == .leftMouseDragged }, "modified drag")
    expect(receiver.recorded.last?.flags.contains(mask) == true, "drag keeps the held modifier")
    expect(sender.simulate(plainMouse(.leftMouseUp)) && wait { receiver.recorded.last?.type == .leftMouseUp }, "modified drop")
    // The receiving Mac's own mouse honours the forwarded modifier as well.
    let own = plainMouse(.leftMouseUp)
    _ = receiver.simulate(own)
    expect(own.flags.contains(mask), "own mouse sees the forwarded modifier")
    // The wheel belongs to the receiving Mac, so no scroll packet is involved.
    let localWheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -3, wheel2: 0, wheel3: 0)!
    localWheel.flags = .maskAlternate
    let focusBefore = receiver.route.keyboardAway
    expect(!receiver.simulate(localWheel) && localWheel.flags.contains([mask, .maskAlternate]), "local wheel merges remote and local modifiers")
    expect(receiver.route.keyboardAway == focusBefore, "modified wheel does not steal focus")
    for t in [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged] {
        let local = plainMouse(t)
        expect(!receiver.simulate(local) && local.flags.contains(mask), "motion preserves other keyboard modifier")
    }
    for _ in 0..<4 {
        sender.reconcile(keyDown: { _ in false }, buttonDown: { _ in false }, flags: bits)
        localWheel.flags = []
        expect(!receiver.simulate(localWheel) && localWheel.flags.contains(mask) && sender.route.held.contains(code), "long hold survives key-state misses with physical flag set")
    }
    expect(sender.simulate(modifierEvent(code, 0)) && wait { receiver.recorded.last?.type == .flagsChanged }, "modifier released")
    localWheel.flags = []
    expect(!receiver.simulate(localWheel) && !localWheel.flags.contains(mask), "plain local wheel after release")
    expect(sender.simulate(plainMouse(.mouseMoved)) && wait { receiver.recorded.last?.type == .mouseMoved }, "plain motion")
    expect(receiver.recorded.last?.flags.contains(mask) == false, "no modifier left behind")
}
// Command pressed while the keyboard was still local goes along with the first click.
let priorMode = sender.route.mode
sender.choose(.follow)
sender.receive(.focus(sender.route.mini, 100_000))
expect(!sender.route.keyboardAway && !sender.simulate(modifierEvent(55, 0x100008)), "modifier starts local")
let beforeCarry = receiver.recorded.count
expect(sender.simulate(plainMouse(.leftMouseDown)) && wait { receiver.recorded.last?.type == .leftMouseDown }, "first click with modifier")
expect(receiver.recorded.dropFirst(beforeCarry).map(\.type) == [.flagsChanged, .leftMouseDown], "modifier precedes the click")
expect(receiver.recorded.last?.flags.contains(.maskCommand) == true && sender.route.keyboardAway, "first click keeps Command")
expect(sender.simulate(plainMouse(.leftMouseUp)) && sender.simulate(modifierEvent(55, 0)), "carried modifier released remotely")
expect(wait { receiver.recorded.last?.type == .flagsChanged } && receiver.recorded.last?.flags.contains(.maskCommand) == false && sender.route.held.isEmpty, "carried modifier cleared")
sender.choose(priorMode)
expect(sender.simulate(press) && wait { receiver.recorded.last?.type == .keyDown }, "hold before protection")
sender.secureInput = true
sender.checkHealth()
expect(wait { receiver.recorded.last?.type == .keyUp } && sender.route.held.isEmpty, "release prior chord")
expect(!sender.simulate(press) && !sender.simulate(release), "protected keys stay local")
expect(sender.simulate(scroll) && wait { receiver.recorded.last?.type == .scrollWheel }, "scroll still shared")
expect(sender.route.pointerAway && sender.route.keyboardAway && a.online && b.online, "preserve routing")
sender.secureInput = false
receiver.secureInput = true
let previous = receiver.recorded.count
expect(sender.simulate(press) && sender.simulate(release) && wait { receiver.recorded.count == previous + 2 },
    "peer input still reaches normal event delivery")
receiver.secureInput = false
let beforeTimeout = receiver.recorded.count
b.simulateExpiredHeartbeat()
expect(sender.simulate(press), "expired remote key must not reach local app")
expect(wait { !a.online && !b.online }, "expired link reset")
expect(wait { a.online && b.online }, "restore after expired link")
expect(beforeTimeout == receiver.recorded.count, "do not replay expired key")
b.simulateQueueFull()
expect(sender.simulate(press), "congested key does not fall through")
expect(wait { !a.online && !b.online }, "congested link resets")
expect(wait { a.online && b.online }, "reconnect after congestion")
sender.simulateTapTimeout()
expect(a.online && b.online, "tap timeout preserves session")
for _ in 0..<3 {
    a.stop()
    expect(wait { !b.online }, "repeat disconnect")
    a.start(key, server: true, host: "")
    expect(wait { a.online && b.online }, "repeat reconnect")
}

a.stop()
b.stop()
var contacts = Contacts()
func fingers(_ x: Double, _ y: Double, count: Int = 3) -> [CGPoint] {
    [-0.12, -0.04, 0.04, 0.12, 0.2].prefix(count).map { CGPoint(x: x + $0, y: y + ($0 == -0.12 ? -0.1 : 0)) }
}
let defaults = GestureMap()
let expected: [Swipe: GestureAction] = [.left: .spaceRight, .right: .spaceLeft, .up: .missionControl, .down: .appExpose]
for count in [3, 4] {
    for (x, y, direction) in [(0.25, 0.5, Swipe.left), (0.75, 0.5, .right), (0.5, 0.75, .up), (0.5, 0.25, .down)] {
        expect(contacts.process(fingers(0.5, 0.5, count: count), time: 1, stepZoom: false) == nil, "swipe begins")
        expect(
            contacts.process(fingers(x, y, count: count), time: 1.03, stepZoom: false)
                == .action(expected[direction]!), "\(count) finger \(direction)")
        expect(contacts.process(fingers(x, y, count: count), time: 1.05, stepZoom: false) == nil, "one step only")
        _ = contacts.process([], time: 1.08, stepZoom: false)
    }
}
// Air settings: three-finger drag, four-finger system swipes.
var air4 = GestureMap()
air4.threeHoriz = 0
air4.threeVert = 0
air4.threeDrag = true
_ = contacts.process(fingers(0.5, 0.5), time: 3, map: air4, stepZoom: false)
expect(contacts.process(fingers(0.2, 0.5), time: 3.03, map: air4, stepZoom: false) == nil, "three finger drag stays a drag")
_ = contacts.process([], time: 3.06, map: air4, stepZoom: false)
_ = contacts.process(fingers(0.5, 0.5, count: 4), time: 3.2, map: air4, stepZoom: false)
expect(
    contacts.process(fingers(0.5, 0.8, count: 4), time: 3.23, map: air4, stepZoom: false) == .action(.missionControl),
    "four finger mission control")
_ = contacts.process([], time: 3.26, map: air4, stepZoom: false)
// Three-finger drag can cross the threshold before the fourth finger lands.
_ = contacts.process(fingers(0.5, 0.8), time: 3.4, map: air4, stepZoom: false)
expect(contacts.process(fingers(0.5, 0.66), time: 3.44, map: air4, stepZoom: false) == nil, "drag before fourth finger")
_ = contacts.process(fingers(0.5, 0.62, count: 4), time: 3.45, map: air4, stepZoom: false)
expect(contacts.process(fingers(0.5, 0.4, count: 4), time: 3.5, map: air4, stepZoom: false)
    == .action(.appExpose), "late fourth finger opens App Expose")
let cutoff = contacts.fallbackCutoff(time: 3.5, uptime: 100)
expect(99.6 < cutoff, "previous swipe does not suppress quick down swipe")
expect(99.92 >= cutoff, "native frames suppress duplicate fallback")
_ = contacts.process([], time: 3.6, map: air4, stepZoom: false)
// Fingers landing one by one re-anchor instead of firing a swipe.
_ = contacts.process(fingers(0.5, 0.5, count: 3), time: 4, map: air4, stepZoom: false)
expect(contacts.process(fingers(0.3, 0.5, count: 4), time: 4.02, map: air4, stepZoom: false) == nil, "count change anchors")
expect(
    contacts.process(fingers(0.1, 0.5, count: 4), time: 4.04, map: air4, stepZoom: false) == .action(.spaceRight),
    "four finger swipe after landing")
_ = contacts.process([], time: 4.06, map: air4, stepZoom: false)
func hand(_ scale: CGFloat) -> [CGPoint] {
    [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.45, y: 0.7), CGPoint(x: 0.55, y: 0.72), CGPoint(x: 0.65, y: 0.68)].map {
        CGPoint(x: 0.5 + ($0.x - 0.5) * scale, y: 0.6 + ($0.y - 0.6) * scale)
    }
}
_ = contacts.process(hand(1), time: 5, map: air4, stepZoom: false)
expect(contacts.process(hand(0.6), time: 5.05, map: air4, stepZoom: false) == .action(.launchpad), "pinch to Apps")
_ = contacts.process([], time: 5.08, map: air4, stepZoom: false)
_ = contacts.process(hand(1), time: 6, map: air4, stepZoom: false)
expect(contacts.process(hand(1.5), time: 6.05, map: air4, stepZoom: false) == .action(.showDesktop), "spread to desktop")
_ = contacts.process([], time: 6.08, map: air4, stepZoom: false)
var tapMap = GestureMap()
tapMap.threeTap = 2
_ = contacts.process(fingers(0.5, 0.5), time: 7, map: tapMap, stepZoom: false)
expect(contacts.process([], time: 7.1, map: tapMap, stepZoom: false) == .action(.lookUp), "three finger tap")
_ = contacts.process([CGPoint(x: 0.95, y: 0.4), CGPoint(x: 0.96, y: 0.5)], time: 8, map: defaults, stepZoom: false)
expect(
    contacts.process([CGPoint(x: 0.82, y: 0.4), CGPoint(x: 0.83, y: 0.5)], time: 8.03, map: defaults, stepZoom: false)
        == .action(.notificationCenter), "right edge opens Notification Center")
_ = contacts.process([], time: 8.06, map: defaults, stepZoom: false)
var pages = GestureMap()
pages.threeHoriz = 1
expect(pages.swipe(fingers: 3, .right) == .pageBack && pages.swipe(fingers: 4, .right) == .spaceLeft, "pages mode")
expect(air4.summary.first?.1 == "三指拖移" && air4.summary.count == 7, "settings summary")
_ = contacts.process([.zero, CGPoint(x: 0.2, y: 0)], time: 9, stepZoom: true)
expect(contacts.process([.zero, CGPoint(x: 0.3, y: 0)], time: 9.02, stepZoom: true) == .zoomStep(true), "spread")
expect(contacts.process([.zero, CGPoint(x: 0.1, y: 0)], time: 9.04, stepZoom: true) == .zoomStep(false), "pinch")
var quick = PathTiming()
var slow = PathTiming()
for n in 1...5 {
    let probe = UInt64(n)
    quick.sent(probe)
    slow.sent(probe)
    _ = quick.pong(probe, at: probe + 9_000_000)
    _ = slow.pong(probe, at: probe + 60_000_000)
}
expect(slow.prefer(quick, at: 100, dwell: 2, unconfirmed: 0), "prefer faster recovered path")
expect(!slow.prefer(quick, at: 100, dwell: 1, unconfirmed: 0), "minimum dwell")
expect(!quick.prefer(slow, at: 100, dwell: 5, unconfirmed: 0), "stable path")
expect(quick.rescueDelay(backup: slow, at: 100, bluetooth: false) == 0.045, "early LAN stall rescue")
expect(quick.rescueDelay(backup: PathTiming(), at: 100, bluetooth: false).isInfinite, "skip unmeasured backup")
quick.sent(101)
expect(quick.prefer(slow, at: 380_000_101, dwell: 2, unconfirmed: 0), "silent primary")
expect(quick.prefer(slow, at: 110, dwell: 2, unconfirmed: 0.15), "missing delivery ACK")
expect(quick.pong(102, at: 105) == nil, "ignore unexpected pong")
var i1: InputStream?
var i2: InputStream?
var o1: OutputStream?
var o2: OutputStream?
Stream.getBoundStreams(withBufferSize: 256, inputStream: &i1, outputStream: &o2)
Stream.getBoundStreams(withBufferSize: 256, inputStream: &i2, outputStream: &o1)
let left = StreamBridge(input: i1!, output: o1!)
let right = StreamBridge(input: i2!, output: o2!)
left.accepted = a.attachRadio
right.accepted = b.attachRadio
left.failed = { print("left stream closed") }
right.failed = { print("right stream closed") }
RunLoop.main.run(until: Date().addingTimeInterval(0.12))
a.start(key, server: true, host: "")
b.start(key, server: false, host: "unavailable-macbridge.local")
try left.start(key, server: true)
try right.start(key, server: false)
expect(
    wait(5) { a.online && b.online && a.viaBluetooth && b.viaBluetooth },
    "TLS on paired fragmented L2CAP substitute streams")
let source = Input(b)
let dest = Input(a)
source.prepare(mini: false)
dest.prepare(mini: true)
a.received = dest.receive
b.received = source.receive
let begin = Gestures.magnify(0, 1, at: .zero)!
expect(!source.simulate(begin), "local pinch stays local")
source.togglePointer()
expect(source.simulate(begin), "pinch starts")
for _ in 0..<60 { expect(source.simulate(Gestures.magnify(0.02, 2, at: .zero)!), "magnify") }
expect(source.simulate(Gestures.magnify(0, 4, at: .zero)!), "pinch ends")
expect(wait { dest.recorded.count == 62 }, "continuous pinch via small buffers")
let ns = NSEvent(cgEvent: dest.recorded[1])!
expect(ns.type == .magnify && ns.phase == .changed && abs(ns.magnification - 0.02) < 0.00001, "AppKit native zoom")
expect(NSEvent(cgEvent: dest.recorded.last!)?.phase == .ended, "AppKit end")
a.send(.swipe(.left))
expect(wait { source.recorded.count == 4 }, "reverse swipe")
expect(
    source.recorded[1].flags.contains(.maskControl)
        && source.recorded[1].getIntegerValueField(.keyboardEventKeycode) == 124
        && source.recorded[1].flags.contains([.maskSecondaryFn, .maskNumericPad]), "swipe left selects next Space")
a.send(.zoomStep(false))
expect(wait { source.recorded.count == 8 } && source.recorded[5].flags.contains(.maskCommand), "zoom compatibility")
a.send(.gesture(.lookUp))
expect(
    wait { source.recorded.count == 14 } && source.performed == [.lookUp]
        && source.recorded[10].getIntegerValueField(.keyboardEventKeycode) == 2
        && source.recorded[10].flags.contains([.maskControl, .maskCommand]), "look up chord")
a.send(.gesture(.missionControl))
expect(wait { source.recorded.count == 18 } && source.performed.last == .missionControl, "mission control fallback")
a.send(.rotate(0, 1))
a.send(.rotate(4.5, 2))
a.send(.rotate(0, 4))
expect(wait { source.recorded.count == 21 }, "rotation forwarded")
let turn = NSEvent(cgEvent: source.recorded[19])!
expect(turn.type == .rotate && abs(turn.rotation - 4.5) < 0.0001, "AppKit native rotation")
var layouts = [(Int, Double)]()
dest.layoutReceived = { layouts.append(($0, $1)) }
b.send(.layout(PeerEdge.top.rawValue, 12.5))
expect(wait { layouts.count == 1 } && layouts[0].0 == -2 && layouts[0].1 == 12.5, "placement reaches the peer")
expect(PeerEdge(rawValue: -layouts[0].0) == .bottom, "peer mirrors top as bottom")
var hardware = [[String]]()
dest.hardwareReceived = { hardware.append($0) }
b.send(.hardware(["d0:11:e5:83:13:a4"]))
expect(wait { hardware.count == 1 } && hardware[0] == ["d0:11:e5:83:13:a4"], "hardware addresses reach the peer")
let magic = Wake.magicPacket("d0:11:e5:83:13:a4") ?? []
expect(magic.count == 102 && magic.prefix(6).allSatisfy { $0 == 0xFF } && magic[6] == 0xD0 && magic[101] == 0xA4, "magic packet layout")
expect(Wake.magicPacket("bad") == nil && Wake.magicPacket("00:11:22:33:44") == nil, "malformed addresses are rejected")
expect(!Wake.localHardware().isEmpty, "this Mac reports a hardware address")
let volumeUp = MediaKey.make(0, down: true, repeated: false)!
let volumeUpRelease = MediaKey.make(0, down: false, repeated: false)!
expect(MediaKey.decode(volumeUp)! == (0, true, false) && MediaKey.decode(volumeUpRelease)!.down == false, "media key codec")
source.choose(.local)
expect(!source.simulate(volumeUp) && !source.simulate(volumeUpRelease), "volume stays local with local keyboard")
source.choose(.keyboard)
let mediaBefore = dest.recorded.count
expect(source.simulate(volumeUp), "volume follows the keyboard")
source.choose(.local)
expect(source.simulate(volumeUpRelease), "release follows its press")
expect(!source.simulate(MediaKey.make(21, down: true, repeated: false)!), "keyboard backlight stays local")
expect(
    wait { dest.recorded.count == mediaBefore + 2 }
        && dest.recorded.suffix(2).compactMap { MediaKey.decode($0) }.map(\.down) == [true, false]
        && MediaKey.decode(dest.recorded.last!)?.code == 0, "volume key replayed on the other Mac")
expect(wait { b.confirmed }, "gesture traffic acknowledged")
var motion = [Packet]()
a.received = { motion.append($0) }
b.send(.move(3, 1, 0))
b.send(.move(2, 2, 0))
b.send(.move(2, 2, 0))
b.send(.button(0, true, 1, 0))
expect(
    wait { motion == [.move(3, 1, 0), .move(4, 4, 0), .button(0, true, 1, 0)] },
    "Bluetooth coalescing preserves click order")
expect(wait { b.confirmed }, "motion barrier acknowledged")
motion.removeAll()
for _ in 0..<10 { b.send(.releaseKeys) }
for _ in 0..<100 { b.send(.move(1, -1, 0)) }
expect(
    wait { motion == Array(repeating: .releaseKeys, count: 10) + [.move(100, -100, 0)] },
    "ACK resumes coalesced motion")
expect(wait { b.confirmed }, "pending displacement acknowledged")
motion.removeAll()
motion.removeAll()
for _ in 0..<10 { b.send(.releaseKeys) }
for _ in 0..<8 { b.send(.move(0.125, -0.25, 0)) }
expect(
    wait { motion == Array(repeating: .releaseKeys, count: 10) + [.move(1, -2, 0)] },
    "fractional motion is not truncated while coalescing")
expect(wait { b.confirmed }, "fractional displacement acknowledged")
motion.removeAll()
for _ in 0..<10 { b.send(.releaseKeys) }
b.send(.move(5, -1, 0))
b.send(.key(12, false, false, false, 0))
expect(
    wait {
        motion == Array(repeating: .releaseKeys, count: 10) + [.move(5, -1, 0), .key(12, false, false, false, 0)]
    }, "key bypasses throttle in order")
left.stop()
expect(wait { !a.online && !b.online }, "stream closed")
right.stop()
a.stop()
b.stop()
// Join a second authenticated stream while the first carries ordered events.
Stream.getBoundStreams(withBufferSize: 512, inputStream: &i1, outputStream: &o2)
Stream.getBoundStreams(withBufferSize: 512, inputStream: &i2, outputStream: &o1)
let dualLeft = StreamBridge(input: i1!, output: o1!)
let dualRight = StreamBridge(input: i2!, output: o2!)
dualLeft.accepted = a.attachRadio
dualRight.accepted = b.attachRadio
var transitions = [Bool]()
a.changed = { transitions.append($0) }
b.changed = { transitions.append($0) }
receivedA = []
receivedB = []
a.received = { receivedA.append($0) }
b.received = { receivedB.append($0) }
a.start(key, server: true, host: "")
b.start(key, server: false, host: "127.0.0.1")
expect(wait { a.online && b.online }, "LAN initial path")
try dualLeft.start(key, server: true)
try dualRight.start(key, server: false)
expect(wait { a.dual && b.dual }, "two TLS connections share a session")
for (i, p) in packets.enumerated() {
    a.send(p)
    b.send(p)
    if i == 2 || i == 7 {
        a.useRadio(true)
        b.useRadio(false)
    }
    if i == 4 || i == 9 {
        a.useRadio(false)
        b.useRadio(true)
    }
}
expect(wait { a.confirmed && b.confirmed }, "acks cover both paths")
RunLoop.main.run(until: Date().addingTimeInterval(0.08))
expect(receivedA == packets && receivedB == packets, "no duplicates on asymmetric handoff")
a.useRadio(false)
a.blackholeLAN(for: 0.8)
a.send(.key(44, true, false, false, 0))
a.cutLAN(1)
a.send(.key(44, false, false, false, 0))
expect(wait { b.viaBluetooth && a.confirmed }, "standby acknowledges lost key and release")
expect(
    receivedB == packets + [.key(44, true, false, false, 0), .key(44, false, false, false, 0)],
    "recover a missing press once before key-up")
expect(wait { a.dual && b.dual }, "rejoin LAN without losing session")
dualLeft.stop()
expect(wait { !a.dual && !b.dual && a.online && b.online }, "BLE disconnect leaves LAN active")
expect(transitions == [true, true], "no tap restart during path changes")
dualRight.stop()
a.stop()
b.stop()
print("PASS", checks, "checks")
