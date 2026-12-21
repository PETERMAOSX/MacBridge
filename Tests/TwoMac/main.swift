// Build with -DTESTING. No event tap or event posting, no saved pairing credentials.
import Cocoa
import Network

#if !TESTING
    #error("Build this harness using -DTESTING")
#endif
let server = CommandLine.arguments[1] == "mini"
let mode = CommandLine.arguments[2]
let host = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : ""
let key = PairKey(readLine()!)!
let link = Link()
link.forceDirect = mode.hasPrefix("tri")
var input = Input(link)
let began = Date()
var samples = [Double]()
var messages = 0
var linked = false
var success = false
var sentMotion = 0
var delivered = 0
var remoteComplete = false
var burst: Timer?
let stress = mode == "stress"
let loading = mode == "load" || stress
let batch = stress ? 28800 : 3600
var motionFrames = 0
var testedCut = false
var cycles = 0
var switchTime: Date?
var readyForExit = false
let payload: [Packet] = [
    .focus(true, 1), .key(12, true, false, false, 0), .key(12, false, false, false, 0), .enter(0, 0.5),
    .move(3, -4, 0), .button(0, true, 1, 0), .move(10, 2, 0), .button(0, false, 1, 0),
    .scroll([1, -1, 4, -4, 0, 0, 1, 0, 0], 0),
    .magnify(0, 1), .magnify(0.02, 2), .magnify(0, 4), .swipe(.left), .zoomStep(false), .stopPointer,
    .focus(false, 2),
]
func logLine(_ message: String) {
    print(String(format: "%.3fs", Date().timeIntervalSince(began)), message)
    fflush(stdout)
}
if mode == "cross" || mode == "tricross" {
    let withDirect = mode == "tricross"
    let frame = CGDisplayBounds(CGMainDisplayID())
    let direction = server ? -1 : 1
    let cyclesPerMac = 12
    var launched = 0
    var returned = 0
    var accepted = 0
    var turn = server
    var height = 0.0
    var startPoint = CGPoint.zero
    var done: Date?
    input.prepare(mini: server)
    input.testScreens([frame])
    input.edge = server ? .left : .right
    func check(_ ok: Bool, _ message: String) {
        if !ok {
            logLine("FAIL " + message)
            exit(2)
        }
    }
    func sendMotion(_ dx: Int) {
        let point = CGPoint(x: server ? frame.minX : frame.maxX - 1, y: frame.minY + height * (frame.height - 1))
        let e = CGEvent(
            mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)!
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        check(input.simulate(e), "motion blocked")
    }
    link.received = { packet in
        input.receive(packet)
        switch packet {
        case .enter(let side, let y):
            check(side == -direction && !input.route.pointerAway, "wrong entry side")
            startPoint = Crossing.landing(left: side > 0, fraction: y, in: frame)
            check(input.testPosition == startPoint, "entry position")
        case .stopPointer:
            check(input.recorded.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp], "event order")
            check(
                input.recorded.allSatisfy { abs($0.location.x - startPoint.x + CGFloat(direction * 48)) < 0.01 },
                "movement and click position")
            input.recorded.removeAll()
            accepted += 1
            turn = true
        case .leave:
            check(!input.route.pointerAway, "pointer still away")
            let target = Crossing.landing(left: server, fraction: height, in: frame)
            check(
                input.testPosition.map { abs($0.x - target.x) < 0.01 && abs($0.y - target.y) < 0.01 } ?? false,
                "return height")
            returned += 1
        default: break
        }
    }
    link.start(key, server: server, host: host, transport: withDirect ? .auto : .lan)
    while Date().timeIntervalSince(began) < 50 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        if link.online && turn && launched < cyclesPerMac && (!withDirect || (link.dual && link.directOnline)) {
            turn = false
            height = Double(launched + 1) / Double(cyclesPerMac + 1)
            launched += 1
            sendMotion(direction * (launched.isMultiple(of: 2) ? 1 : 90))
            sendMotion(direction * 48)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(
                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)!
                check(input.simulate(e), "click not forwarded")
            }
            sendMotion(-direction * 100)
        }
        if accepted == cyclesPerMac && returned == cyclesPerMac && link.confirmed {
            if done == nil { done = Date() }
            if Date().timeIntervalSince(done!) > 0.6 { break }
        }
    }
    logLine("launched=\(launched) returned=\(returned) received=\(accepted)")
    check(done != nil, "incomplete round trips")
    if withDirect {
        logLine("duplicates=\(link.duplicates) directFirst=\(link.directWins)")
        check(link.duplicates > 0 && link.directWins > 0, "missing direct or parallel traffic")
    }
    logLine("PASS")
    link.stop()
    exit(0)
}
let tri = mode.hasPrefix("tri")
let steady = mode.hasSuffix("steady")
if mode == "auto" || mode == "dual" || tri || steady {
    link.disableDirect = !tri
    var directSamples = [Double]()
    link.directSample = { directSamples.append($0) }
    var directCut = false
    var gapsMS = [Double]()
    var begins = 0
    var losses = 0
    var sentCount = 0
    var recvCount = 0
    var stalled = false
    var cut = false
    var resumed = false
    var stallRecovery = false
    var cutRecovery = false
    var passed = false
    var lanSamples = [Double]()
    var bleSamples = [Double]()
    let count = 800
    func event(_ index: Int) -> Packet {
        switch index % 8 {
        case 0: return .focus(true, UInt64(index))
        case 1: return .key(12, true, false, false, 0)
        case 2: return .key(12, false, false, false, 0)
        case 3: return .button(0, true, 1, 0)
        case 4: return .move(Double(index), -Double(index), 0)
        case 5: return .button(0, false, 1, 0)
        case 6: return .swipe(.left)
        default: return .magnify(0.03, 2)
        }
    }
    link.sample = { ble, ms in
        if ble { bleSamples.append(ms) } else { lanSamples.append(ms) }
    }
    link.changed = { on in
        if on {
            begins += 1
        } else {
            losses += 1
            logLine("session lost")
        }
    }
    link.status = logLine
    link.received = { packet in
        guard recvCount < count, event(recvCount) == packet else {
            logLine("ordering failure at \(recvCount)")
            exit(6)
        }
        recvCount += 1
    }
    link.start(key, server: server, host: host, transport: .auto)
    var phase = Date()
    var ready = false
    var finished: Date?
    var cutAt = Date()
    var lastRecv = 0
    var lastInput = Date()
    var maxGap = 0.0
    var lastDual = false
    var lastDirect = false
    while Date().timeIntervalSince(began) < 100 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        if link.dual != lastDual {
            lastDual = link.dual
            logLine("dual=\(lastDual)")
        }
        if lastDirect != link.directOnline {
            lastDirect = link.directOnline
            logLine("direct=\(lastDirect)")
        }
        if !ready, link.dual, !tri || (link.directOnline && directSamples.count >= 4), bleSamples.count >= 4,
            lanSamples.count >= 4
        {
            ready = true
            phase = Date()
            logLine("dual ready; starting ordered traffic")
        }
        if !ready { continue }
        if recvCount != lastRecv {
            if lastRecv > 0 {
                gapsMS.append(Date().timeIntervalSince(lastInput) * 1000)
                maxGap = max(maxGap, Date().timeIntervalSince(lastInput))
            }
            lastInput = Date()
            lastRecv = recvCount
        }
        if losses > 0 { break }
        let elapsed = Date().timeIntervalSince(phase)
        if sentCount < count, Double(sentCount) / 40 < elapsed {
            if server, !steady, sentCount == 120 {
                link.useRadio(false)
                stalled = true
                link.blackholeLAN(for: 0.8)
                cutAt = Date()
                logLine("simulate lost LAN input for 800ms")
            }
            if server, tri, !steady, sentCount == 620 {
                directCut = true
                logLine("stop test direct for 2s")
                link.cutDirect(2)
            }
            if server, !steady, sentCount == 400 {
                link.useRadio(false)
                cut = true
                cutAt = Date()
                logLine("stop test LAN for 3s")
                link.send(event(sentCount))
                sentCount += 1
                link.cutLAN(3)
            } else {
                link.send(event(sentCount))
                sentCount += 1
            }
        }
        if server, stalled, !stallRecovery, link.viaBluetooth || link.viaDirect, !cut {
            stallRecovery = true
            logLine(String(format: "stall selection after %.2fms", Date().timeIntervalSince(cutAt) * 1000))
        }
        if server, cut, !cutRecovery, link.viaBluetooth || link.viaDirect {
            cutRecovery = true
            logLine(String(format: "cut selection after %.2fms", Date().timeIntervalSince(cutAt) * 1000))
        }
        if server, cut, link.dual { resumed = true }
        if sentCount == count, recvCount == count, link.confirmed {
            if finished == nil { finished = Date() }
            if Date().timeIntervalSince(finished!) > 0.6 { break }
        }
    }
    for (name, values) in [("LAN", lanSamples), ("BLE", bleSamples), ("Direct", directSamples), ("Gap", gapsMS)]
    where !values.isEmpty {
        let v = values.sorted()
        logLine(
            String(
                format: "%@ n=%d median=%.2fms p95=%.2fms max=%.2fms", name, v.count, v[v.count / 2],
                v[(v.count - 1) * 95 / 100], v.last!))
    }
    passed =
        begins == 1 && (losses == 0 || finished != nil) && finished != nil
        && (steady || !server
            || ((tri || stallRecovery) && cutRecovery && resumed && (!tri || (directCut && link.directOnline))))
        && (!tri || (link.duplicates > 0 && link.directWins > 0))
    logLine("duplicates=\(link.duplicates) directFirst=\(link.directWins) gaps>50ms=\(gapsMS.filter{$0>50}.count)")
    logLine(
        "sent=\(sentCount) received=\(recvCount) confirmed=\(finished != nil) starts=\(begins) maxGap=\(Int(maxGap * 1000))ms"
    )
    logLine(passed ? "PASS" : "FAIL")
    link.changed = { _ in }
    link.stop()
    exit(passed ? 0 : 1)
}
link.status = logLine

var paths = [[Double](), [Double]()]
var lastReceive = Date()
var gaps = [Double]()
link.sample = { radio, t in paths[radio ? 1 : 0].append(t) }
link.latency = { samples.append($0) }
link.changed = { connected in
    guard connected else {
        if linked {
            logLine("peer disconnected")
            switchTime = Date()
        }
        if loading { readyForExit = true }
        if success && (mode != "cycle" || cycles >= 6) { readyForExit = true }
        return
    }
    if let switchTime { logLine(String(format: "reconnected in %.3fs", Date().timeIntervalSince(switchTime))) }
    linked = true
    messages = 0
    success = false
    input = Input(link)
    samples = []
    input.prepare(mini: server)
    for p in payload { link.send(p) }
    if loading {
        burst = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { timer in
            if stress && server && sentMotion == batch / 2 && link.dual {
                testedCut = true
                logLine("force BLE during motion")
                link.cutLAN(3)
            }
            for _ in 0..<(stress ? 8 : 1) {
                sentMotion += 1
                link.send(.move(1, -1, 0))
            }
            if sentMotion == batch { timer.invalidate() }
        }
    }
}
link.received = { p in
    if loading, messages == payload.count {
        if p == .releaseKeys && sentMotion == batch {
            remoteComplete = true
            return
        }
        guard case .move(let dx, let dy, 0) = p, dx > 0, dx == -dy, let steps = Int(exactly: dx) else {
            logLine("ordering failure")
            exit(6)
        }
        if motionFrames > 0 { gaps.append(Date().timeIntervalSince(lastReceive) * 1000) }
        lastReceive = Date()
        motionFrames += 1
        delivered += steps
        if delivered == batch { link.send(.releaseKeys) }
        return
    }
    guard messages < payload.count, p == payload[messages] else {
        logLine("unexpected sequence")
        exit(4)
    }
    input.receive(p)
    messages += 1
    if messages == 1 && input.route.keyboardAway != !server {
        logLine("mini focus failed")
        exit(5)
    }
    if messages == payload.count {
        success =
            input.route.keyboardAway == server && input.recorded.count == 18
            && NSEvent(cgEvent: input.recorded[8])?.type == .magnify
        if success { cycles += 1 }
        logLine("ordered=\(messages) rendered=\(input.recorded.count) focus/gesture=\(success)")
    }
}
let transport: Transport = stress ? .auto : mode == "ble" ? .bluetooth : .lan
link.start(key, server: server, host: host, transport: transport)
let limit = mode == "lan" ? 16.0 : 115.0
while Date().timeIntervalSince(began) < limit && !readyForExit {
    // The peer also needs our final application marker. Keep servicing the
    // run loop until the transport confirms its receipt before closing BLE.
    if loading && remoteComplete && delivered == batch && link.confirmed {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        break
    }
    if mode == "cycle", server, success, samples.count >= 4, cycles < 6, link.online {
        logLine("forcing test link restart, cycle \(cycles)")
        link.recover("test disconnect")
    }
    if !loading && (mode != "cycle" || cycles >= 6) && success && samples.count >= 10 {
        break
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
if stress {
    for (name, samples) in [("LAN", paths[0]), ("BLE", paths[1]), ("gap", gaps)] where !samples.isEmpty {
        let v = samples.sorted()
        logLine(
            String(
                format: "%@ n=%d median=%.2fms p95=%.2fms max=%.2fms", name, v.count, v[v.count / 2],
                v[(v.count - 1) * 95 / 100], v.last!))
    }
}
let sorted = samples.sorted()
if !sorted.isEmpty {
    logLine(
        String(
            format: "RTT n=%d median=%.2fms p95=%.2fms max=%.2fms", sorted.count, sorted[sorted.count / 2],
            sorted[(sorted.count - 1) * 95 / 100], sorted.last!))
}
if loading { logLine("sent=\(sentMotion) received=\(delivered) frames=\(motionFrames) ACK=\(remoteComplete)") }
let ok =
    (mode != "cycle" || cycles == 6) && (!loading || (remoteComplete && delivered == batch)) && success
    && (!stress || !server || testedCut) && samples.count >= 8

logLine(ok ? "PASS" : "FAIL")
link.stop()
exit(ok ? 0 : 1)
