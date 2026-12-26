import CryptoKit
import Foundation
import Network
import Security

struct PairKey {
    let bytes: Data
    init() {
        let key = SymmetricKey(size: .bits128)
        bytes = key.withUnsafeBytes { Data($0) }
    }
    init?(_ code: String) {
        let clean = code.filter { !$0.isWhitespace && $0 != "-" }
        guard clean.utf8.count == 32, clean.allSatisfy(\.isHexDigit) else { return nil }
        var raw = Data()
        for i in stride(from: 0, to: 32, by: 2) {
            guard let n = UInt8(clean.dropFirst(i).prefix(2), radix: 16) else { return nil }
            raw.append(n)
        }
        bytes = raw
    }
    var code: String {
        bytes.enumerated().map {
            ($0.offset > 0 && $0.offset % 2 == 0 ? "-" : "") + String(format: "%02X", $0.element)
        }.joined()
    }
    var service: String {
        "MacBridge-" + SHA256.hash(data: bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    func parameters(direct: Bool = false) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let identity = Data("MacBridge/1".utf8)
        sec_protocol_options_add_pre_shared_key(
            options, bytes.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
            identity.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let result = NWParameters(tls: tls, tcp: tcp)
        result.allowLocalEndpointReuse = true
        if direct {
            result.includePeerToPeer = true
            result.serviceClass = .responsiveData
        }
        return result
    }
}

enum Packet: Codable, Equatable {
    case swipe(Swipe)
    case gesture(GestureAction)
    case rotate(Double, Int64)
    case media(Int, Bool, Bool)
    // Peer placement (PeerEdge raw value as seen by the sender) and when it was chosen.
    case layout(Int, Double)
    // The sender's Ethernet and Wi-Fi hardware addresses, for Wake-on-LAN.
    case hardware([String])
    case zoomStep(Bool)
    case magnify(Double, Int64)
    // One frame of a system dock swipe, serialized, so the other Mac follows the fingers.
    case dock(Data)
    case focus(Bool, UInt64)
    case key(UInt16, Bool, Bool, Bool, UInt64)
    // Sub-pixel pointer displacement, so slow trackpad motion is not truncated.
    case move(Double, Double, UInt64)
    case button(Int, Bool, Int, UInt64)
    case scroll([Int64], UInt64)
    case enter(Int, Double)
    case leave(Double)
    case stopPointer, releaseKeys
}

private enum Frame: Codable {
    case hello(Int, UUID)
    case confirm(UUID)
    case ping(UInt64)
    case pong(UInt64)
    case event(Int, Packet)
    case ack(Int)
}

// A rolling median ignores isolated spikes. An unanswered probe puts a lower
// bound on the current cost even if the last successful sample was very fast.
struct PathTiming {
    private(set) var samples = [Double]()
    private var probes = [UInt64]()
    var median: Double? { samples.isEmpty ? nil : samples.sorted()[samples.count / 2] }
    mutating func sent(_ stamp: UInt64) { probes.append(stamp) }
    mutating func pong(_ stamp: UInt64, at time: UInt64) -> Double? {
        guard probes.first == stamp, time >= stamp else { return nil }
        probes.removeFirst()
        let ms = Double(time - stamp) / 1e6
        samples.append(ms)
        if samples.count > 5 { samples.removeFirst() }
        return ms
    }
    func cost(_ time: UInt64) -> Double {
        guard let median else { return .infinity }
        guard let stamp = probes.first, time >= stamp else { return median }
        return max(median, Double(time - stamp) / 1e6)
    }
    // On a healthy LAN a delayed ACK is usually a Wi-Fi stall. A rescue
    // copy can arrive before the longer threshold for switching the stream.
    func rescueDelay(backup: PathTiming, at time: UInt64, bluetooth: Bool) -> Double {
        let cost = backup.cost(time)
        guard cost < 200, let median else { return .infinity }
        if bluetooth { return max(0.085, (median + 25) / 1000) }
        return min(0.100, max(0.045, (median * 2 + 18) / 1000))
    }
    func prefer(_ other: PathTiming, at time: UInt64, dwell: Double, unconfirmed: Double) -> Bool {
        let current = cost(time)
        let backup = other.cost(time)
        guard backup.isFinite else { return false }
        // An isolated slow ACK can trigger a rescue copy, without bouncing the
        // entire stream back and forth while both radios are busy.
        if unconfirmed > 0.45 && backup < 250 { return true }
        guard dwell >= 1.5 else { return false }
        if unconfirmed > max(0.14, (backup + 55) / 1000), backup < 250 { return true }
        if current.isFinite && current > 320 && backup < current * 0.5 { return true }
        guard samples.count >= 3, other.samples.count >= 3,
            let primaryMedian = median, let backupMedian = other.median
        else { return false }
        return backupMedian + max(10, primaryMedian * 0.18) < primaryMedian && backup < primaryMedian
    }
}

private final class Lane {
    let bluetooth: Bool
    var socket: NWConnection?
    var peer: UUID?
    var online = false
    var last = 0.0
    var lastPong = 0.0
    var nextProbe = 0.0
    var retry = 0.0
    var pending = 0
    var timing = PathTiming()
    var buffer = Data()
    var ackQueued = false
    init(bluetooth: Bool) { self.bluetooth = bluetooth }
    func expired(_ time: Double) -> Bool {
        online && (time - last > 2 || time - lastPong > 2.5)
    }
    func close() {
        socket?.cancel()
        socket = nil
        online = false
        peer = nil
        pending = 0
        buffer = Data()
        timing = PathTiming()
        ackQueued = false
    }
}

// Each direction has one ordered input stream shared across all authenticated sockets.
// Callbacks run on the main loop, including the event tap and the BLE adapter.
final class Link {
    static let type = "_macbridge._tcp"
    #if TESTING && LOCAL_TEST
        static let port: NWEndpoint.Port = 49285
    #elseif TESTING
        static let port: NWEndpoint.Port = 49284
    #else
        static let port: NWEndpoint.Port = 49167
    #endif
    var status: (String) -> Void = { _ in }
    var changed: (Bool) -> Void = { _ in }
    var interruption: (String) -> Void = { _ in }
    var latency: (Double) -> Void = { _ in }
    var received: (Packet) -> Void = { _ in }
    var radioStatus: (String) -> Void = { _ in }
    var lanStatus: (String) -> Void = { _ in }
    var directStatus: (String) -> Void = { _ in }
    // Reuse the authenticated input peer's scoped address, never its input socket.
    var clipboardDirectPath: NWPath? { direct.online ? direct.socket?.currentPath : nil }
    var clipboardLANOnline: Bool { lan.online }
    private var advertiser: NWListener?
    private var browser: NWBrowser?
    private var browseDeadline = 0.0

    // Bonjour can change the case of the instance name between discoveries.
    // Match the entire paired name, and always pin the connection to AWDL.
    static func matchesDirect(_ service: String, expected: String, interface: String) -> Bool {
        interface.hasPrefix("awdl") && service.caseInsensitiveCompare(expected) == .orderedSame
    }
    private let direct = Lane(bluetooth: false)
    private let lan = Lane(bluetooth: false)
    private let ble = Lane(bluetooth: true)
    private var active: Lane?
    private var switched = 0.0
    private var session = UUID()
    private var radio: Radio?
    private var transport = Transport.lan
    private var listener: NWListener?
    private var timer: Timer?
    private var key: PairKey?
    private var server = false
    // Keep the Wi-Fi direct (AWDL) lane up next to the local network and send every
    // event over both. Off: the lane waits until the local network fails.
    var directAlways = false
    private var host = ""
    private var resetting = false
    // Peer-to-peer Wi-Fi (AWDL) makes the Wi-Fi radio hop between channels,
    // which adds 20 to 370 ms of jitter to the regular network. It is only a
    // standby for when the local network fails, and is released once it recovers.
    private var lanHealthySince: Double?
    private var lanFailingSince: Double?
    private var queuedMotion: (x: Double, y: Double, flags: UInt64)?
    private var motionTask: DispatchWorkItem?
    private var lastMotion = 0.0
    private static let wireEncoder = JSONEncoder()
    private static let wireDecoder = JSONDecoder()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var stamp: UInt64 { DispatchTime.now().uptimeNanoseconds }
    var viaBluetooth: Bool { active === ble }
    var online: Bool { active != nil }
    var dual: Bool { lan.online && ble.online }
    private var paths: [Lane] { [lan, direct, ble] }
    private func backup(for path: Lane) -> Lane? {
        let t = now
        let n = stamp
        return paths.filter { $0 !== path && $0.online && !$0.expired(t) }
            .min { $0.timing.cost(n) < $1.timing.cost(n) }
    }
    private func mirror(for path: Lane) -> Lane? {
        let alternate: Lane
        if path === ble {
            guard direct.online, let wifi = backup(for: path) else { return nil }
            alternate = wifi
        } else {
            alternate = path === lan ? direct : lan
        }
        guard alternate.online, !alternate.expired(now), alternate.pending < 32,
            alternate.timing.cost(stamp) < 400
        else { return nil }
        return alternate
    }

    // Only retain unconfirmed inputs in this live session, with time and count limits.
    private struct Pending {
        let number: Int
        let data: Data
        let created: Double
    }
    private var sent = 0
    private var unacked = [Pending]()
    private var replayedAt = 0.0
    private var rescuedThrough = 0
    private var delivered = 0
    private var waiting = [Int: Packet]()
    private static let window = 512

    func start(_ key: PairKey, server: Bool, host: String, transport: Transport = .lan) {
        stop()
        self.transport = transport
        self.key = key
        self.server = server
        self.host = host
        direct.retry = 0
        lan.retry = 0
        ble.retry = 0
        let timer = Timer(timeInterval: transport == .auto ? 0.02 : 0.04, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        listener?.cancel()
        listener = nil
        advertiser?.cancel()
        advertiser = nil
        browser?.cancel()
        browser = nil
        key = nil
        reset("已暂停")
    }
    // Called inside event tap callbacks. Release held inputs after the callback returns.
    func recover(_ reason: String) {
        guard online, !resetting else { return }
        resetting = true
        DispatchQueue.main.async { [weak self, session] in
            guard let self, self.session == session else { return }
            self.reset(reason)
        }
    }
    private func reset(_ message: String) {
        let wasOnline = online
        active = nil
        resetting = false
        session = UUID()
        stopRadio()
        direct.close()
        direct.retry = now + 0.5
        lanHealthySince = nil
        lanFailingSince = nil
        lan.close()
        ble.close()
        lan.retry = now + 0.25
        ble.retry = now + 1
        motionTask?.cancel()
        motionTask = nil
        queuedMotion = nil
        lastMotion = 0
        rescuedThrough = 0
        sent = 0
        delivered = 0
        waiting.removeAll()
        unacked.removeAll()
        if wasOnline {
            if key != nil { interruption(message) }
            changed(false)
        }
        directStatus("等待连接")
        lanStatus("等待连接")
        radioStatus("等待连接")
        status(message)
    }
    private func stopRadio() {
        let old = radio
        radio = nil
        old?.stop()
    }
    private func note(_ path: Lane, _ info: String) {
        if path === direct {
            directStatus(info)
        } else if path === ble {
            radioStatus(info)
        } else {
            lanStatus(info)
        }
        if !online && (path === lan || transport == .bluetooth) { status(info) }
    }
    private func report(_ path: Lane) {
        let timing = path.timing.samples.last.map { String(format: "%.1f ms", $0) } ?? "测量中"
        let parallel = active.map { mirror(for: $0) === path } ?? false
        let label = active === path ? "本机发送" : parallel ? "并行发送" : "已连接"
        note(path, label + " · " + timing)
    }
    // Discover a second Bonjour endpoint. A regular Wi-Fi route to the same
    // service is not a direct connection and must never occupy this lane.
    private func directTick(_ key: PairKey) {
        guard transport == .auto else { return }
        #if TESTING
            if disableDirect { return }
            let standby = !server && !forceDirect && !directAlways
        #else
            let standby = !server && !directAlways
        #endif
        // The Mac that connects decides whether the peer-to-peer lane exists.
        if standby {
            if let since = lanHealthySince, now - since > (direct.socket == nil ? 0 : 15) {
                if direct.socket != nil { disconnect(direct, "待命 · 局域网正常") }
                if let b = browser {
                    b.cancel()
                    browser = nil
                    note(direct, "待命 · 局域网正常")
                }
                return
            }
            guard direct.socket != nil || now - (lanFailingSince ?? now) >= 1.5 else { return }
        }
        guard now >= direct.retry, direct.socket == nil else { return }
        let name = key.service + "-Direct"
        // A browser may remain ready with stale results after sleep or Wi-Fi
        // changes. Refresh only the idle direct search, never the input session.
        if !server, let old = browser, now >= browseDeadline {
            browser = nil
            old.cancel()
        }
        if server {
            guard advertiser == nil else {
                if lanHealthySince != nil { note(direct, "待命 · 局域网正常") }
                return
            }
            do {
                let l = try NWListener(using: key.parameters(direct: true))
                advertiser = l
                l.service = .init(name: name, type: Self.type)
                l.newConnectionHandler = { [weak self, weak l] c in
                    guard let self, let l, self.advertiser === l, self.direct.socket == nil else {
                        c.cancel()
                        return
                    }
                    self.attach(c, self.direct)
                }
                l.stateUpdateHandler = { [weak self, weak l] state in
                    guard let self, let l, self.advertiser === l else { return }
                    if case .failed = state {
                        l.cancel()
                        self.advertiser = nil
                        self.direct.retry = self.now + 5
                    }
                }
                l.start(queue: .main)
                note(direct, "等待直连")
            } catch { direct.retry = now + 5 }
        } else if browser == nil {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let b = NWBrowser(for: .bonjour(type: Self.type, domain: "local."), using: params)
            browser = b
            browseDeadline = now + 12
            b.stateUpdateHandler = { [weak self, weak b] state in
                guard let self, let b, self.browser === b else { return }
                if case .failed = state {
                    b.cancel()
                    self.browser = nil
                    self.direct.retry = self.now + 5
                }
            }
            b.start(queue: .main)
            note(direct, "搜索直连")
        } else if let results = browser?.browseResults {
            for result in results {
                guard case .service(let service, let type, let domain, _) = result.endpoint,
                    let iface = result.interfaces.first(where: { Self.matchesDirect(service, expected: name, interface: $0.name) })
                else { continue }
                let params = key.parameters(direct: true)
                params.requiredInterface = iface
                let endpoint = NWEndpoint.service(name: service, type: type, domain: domain, interface: iface)
                attach(NWConnection(to: endpoint, using: params), direct)
                return
            }
            direct.retry = now + 0.5
        }
    }

    private func radioTick(_ key: PairKey) {
        guard radio == nil, ble.socket == nil, now >= ble.retry, transport != .lan else { return }
        let r = Radio(key, server: server)
        radio = r
        r.state = { [weak self, weak r] info in
            guard let self, let r, self.radio === r else { return }
            self.note(self.ble, info)
        }
        r.connected = { [weak self, weak r] c in
            guard let self, let r, self.radio === r else {
                c.cancel()
                return
            }
            self.attachRadio(c)
        }
        r.lost = { [weak self, weak r] in
            guard let self, let r, self.radio === r else { return }
            self.disconnect(self.ble, "蓝牙中断，正在重连")
        }
        r.start()
    }
    func attachRadio(_ c: NWConnection) {
        guard ble.socket == nil, key != nil else {
            c.cancel()
            return
        }
        attach(c, ble)
    }
    private func disconnect(_ path: Lane, _ message: String) {
        let backup = backup(for: path)
        if active === path && backup == nil {
            reset(message)
            return
        }
        if path === ble { stopRadio() }
        path.close()
        path.retry = now + (path === ble ? 1 : 0.25)
        note(path, message)
        if active === path, let backup { select(backup) }
    }
    private func select(_ path: Lane) {
        guard active !== path, !resetting else { return }
        let first = !online
        active = path
        switched = now
        replayedAt = switched
        rescuedThrough = sent
        status(path === ble ? "已连接 · 蓝牙" : path === direct ? "已连接 · Wi-Fi 直连" : "已连接 · 局域网")
        report(path)
        for p in paths where p !== path && p.online { report(p) }
        if first {
            changed(true)
            return
        }
        guard fresh else { return }
        // Replay the unacknowledged suffix before sending new events. The peer
        // ignores any duplicates still arriving over the original connection.
        for entry in unacked {
            guard write(entry.data, path) else {
                recover("通道拥塞，正在重连")
                return
            }
        }
        scheduleMotion()
    }
    private var fresh: Bool {
        if let first = unacked.first, now - first.created > 1.2 {
            recover("输入确认超时，正在重连")
            return false
        }
        return !resetting
    }
    private func choose() {
        guard let active, !resetting, let backup = backup(for: active) else { return }
        let age = unacked.first.map { now - max($0.created, replayedAt) } ?? 0
        // With both Wi-Fi copies in flight, occasional slow heartbeats
        // alone should not push the ordered stream onto the slower radio.
        let racing = active !== ble && direct.online && lan.online
        let canSwitch = !racing || age > 0.30 || (backup !== ble && now - switched > 4)
        // Bluetooth is the last resort: measured on a busy Wi-Fi it delivers motion in
        // 30 to 140 ms bursts, far worse than a slow local network. Move the ordered
        // stream onto it only when Wi-Fi has really stalled; delayed rescue copies
        // (below) already cover shorter hiccups without leaving Wi-Fi.
        let preferred =
            backup === ble
            ? age > 0.35
            : active.timing.prefer(backup.timing, at: stamp, dwell: now - switched, unconfirmed: age)
        if active.expired(now) || (canSwitch && preferred) {
            select(backup)
        } else if let first = unacked.first, first.number > rescuedThrough {
            // If both Wi-Fi routes already carry copies, use the independent
            // Bluetooth link for the delayed rescue, not another Wi-Fi copy.
            let rescue = racing && ble.online && !ble.expired(now) ? ble : backup
            let delay = active.timing.rescueDelay(backup: rescue.timing, at: stamp, bluetooth: active === ble)
            let early = racing && rescue === ble && delay.isFinite && unacked.count <= 6
            guard age > (early ? 0.025 : delay),
                rescue.pending + unacked.count < 128
            else { return }
            for entry in unacked {
                guard write(entry.data, rescue) else { return }
                rescuedThrough = entry.number
            }
        }
    }
    private func tick() {
        guard let key, fresh else { return }
        for path in paths where path.socket != nil {
            if path.expired(now) || (!path.online && now - path.last > 6) {
                disconnect(path, "连接超时，正在重试")
            } else if path.online && now >= path.nextProbe {
                let n = stamp
                path.timing.sent(n)
                path.nextProbe = now + (path === ble ? 0.32 : 0.2)
                control(.ping(n), path)
            }
        }
        choose()
        // Only a local network that is down calls up the peer-to-peer lane. When
        // the Wi-Fi is merely slow, AWDL makes it slower still: it takes the radio
        // off the router's channel. Bluetooth covers those stretches instead.
        if lan.online && !lan.expired(now) {
            lanFailingSince = nil
            if lanHealthySince == nil { lanHealthySince = now }
        } else {
            lanHealthySince = nil
            if lanFailingSince == nil { lanFailingSince = now }
        }
        directTick(key)
        radioTick(key)
        guard transport != .bluetooth, lan.socket == nil, now >= lan.retry else { return }
        if server {
            guard listener == nil else { return }
            do {
                let l = try NWListener(using: key.parameters(), on: Self.port)
                listener = l
                l.service = .init(name: key.service, type: Self.type)
                l.newConnectionHandler = { [weak self, weak l] c in
                    guard let self, let l, self.listener === l, self.key != nil, self.lan.socket == nil else {
                        c.cancel()
                        return
                    }
                    self.attach(c, self.lan)
                }
                l.stateUpdateHandler = { [weak self, weak l] state in
                    guard let self, let l, self.listener === l else { return }
                    switch state {
                    case .failed(let e):
                        if !self.lan.online { self.note(self.lan, "监听失败 \(e)，正在重试") }
                        l.cancel()
                        self.listener = nil
                        self.lan.retry = self.now + (e == .posix(.EADDRINUSE) ? 0.35 : 2)
                    case .ready: if self.lan.socket == nil { self.note(self.lan, "等待 MacBook Air 连接") }
                    case .waiting: if !self.lan.online { self.note(self.lan, "请检查本地网络权限") }
                    default: break
                    }
                }
                l.start(queue: .main)
            } catch {
                note(lan, "端口不可用，正在重试")
                lan.retry = now + 2
            }
        } else {
            let endpoint: NWEndpoint =
                host.isEmpty
                ? .service(name: key.service, type: Self.type, domain: "local.", interface: nil)
                : .hostPort(host: .init(host), port: Self.port)
            attach(NWConnection(to: endpoint, using: key.parameters()), lan)
        }
    }
    private func attach(_ c: NWConnection, _ path: Lane) {
        path.socket = c
        path.last = now
        note(path, "正在建立加密连接")
        c.stateUpdateHandler = { [weak self, weak c, weak path] state in
            guard let self, let c, let path, path.socket === c else { return }
            switch state {
            case .ready:
                guard let tls = c.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                    sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue
                        == 0x00A8
                else {
                    self.disconnect(path, "未能验证配对")
                    return
                }
                if path === self.direct,
                    c.currentPath?.availableInterfaces.contains(where: {
                        $0.name.hasPrefix("awdl")
                    }) != true
                {
                    self.disconnect(path, "等待直连")
                    return
                }
                self.read(c, path)
                self.control(.hello(7, self.session), path)
            case .waiting(.tls): self.disconnect(path, "验证失败，请核对两端配对码")
            case .waiting(.posix(.ECONNREFUSED)): self.disconnect(path, "对端暂未启动，正在重试")
            case .waiting(let e):
                if path.online { self.disconnect(path, "网络不可用，正在重连") } else { self.note(path, "等待网络 \(e)") }
            case .failed(let e): self.disconnect(path, "连接失败 \(e)，请检查配对码和网络")
            default: break
            }
        }
        c.start(queue: .main)
    }
    @discardableResult func send(_ p: Packet) -> Bool {
        guard online else { return false }
        guard fresh else { return true }
        // First motion after a pause leaves immediately. Bound subsequent
        // motion traffic and never defer a key, click or change of modifiers.
        if case .move(let x, let y, let flags) = p {
            if let m = queuedMotion, m.flags == flags {
                queuedMotion = (m.x + x, m.y + y, flags)
                return true
            }
            flushMotion()
            queuedMotion = (x, y, flags)
            scheduleMotion()
            return true
        } else {
            flushMotion()
        }
        transmit(p)
        return true
    }
    // Keep the cursor responsive on a bandwidth-limited radio. Coalesce the
    // unsent displacement while the in-flight window is full. A cumulative
    // ACK re-opens the window. Ordered actions always bypass this throttle.
    private func scheduleMotion() {
        guard queuedMotion != nil, motionTask == nil,
            unacked.count < (viaBluetooth ? 10 : 16)
        else { return }
        let delay = (viaBluetooth ? 0.008 : 0.004) - (now - lastMotion)
        guard delay > 0 else {
            flushMotion()
            return
        }
        let task = DispatchWorkItem { [weak self] in self?.flushMotion() }
        motionTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }
    private func flushMotion() {
        guard let m = queuedMotion else { return }
        motionTask?.cancel()
        motionTask = nil
        queuedMotion = nil
        lastMotion = now
        transmit(.move(m.x, m.y, m.flags))
    }
    private func transmit(_ p: Packet) {
        guard fresh, let path = active else { return }
        guard unacked.count < Self.window, let data = encode(.event(sent + 1, p)) else {
            recover("输入队列已满，正在重连")
            return
        }
        sent += 1
        unacked.append(Pending(number: sent, data: data, created: now))
        #if TESTING
            if path === lan && now < mutedUntil {
                if let alternate = mirror(for: path) { _ = write(data, alternate) }
                return
            }
        #endif
        if path.expired(now) || !write(data, path) {
            if let backup = backup(for: path) { select(backup) } else { recover("连接超时或拥塞，正在重连") }
        } else if let alternate = mirror(for: path) {
            // Identical sequence number. The first copy wins, including for
            // clicks and releases. Never wait for the slower socket to drain.
            _ = write(data, alternate)
        }
    }
    private func encode(_ frame: Frame) -> Data? {
        guard var data = try? Self.wireEncoder.encode(frame), data.count < 1024 else { return nil }
        data.append(10)
        return data
    }
    private func control(_ frame: Frame, _ path: Lane) {
        guard let data = encode(frame), write(data, path) else {
            disconnect(path, "通道拥塞，正在重试")
            return
        }
    }
    private func write(_ data: Data, _ path: Lane) -> Bool {
        guard let c = path.socket, path.pending < 256 else { return false }
        path.pending += 1
        c.send(
            content: data,
            completion: .contentProcessed { [weak self, weak c, weak path] error in
                guard let self, let c, let path, path.socket === c else { return }
                path.pending -= 1
                if error != nil { self.disconnect(path, "连接中断，正在重试") }
            })
        return true
    }
    private func read(_ c: NWConnection, _ path: Lane) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
            [weak self, weak c, weak path] data, _, done, error in
            guard let self, let c, let path, path.socket === c, self.fresh else { return }
            if path.expired(self.now) {
                self.disconnect(path, "连接超时，正在重试")
                return
            }
            if let data { path.buffer.append(data) }
            while let end = path.buffer.firstIndex(of: 10) {
                guard end - path.buffer.startIndex < 1024,
                    let frame = try? Self.wireDecoder.decode(Frame.self, from: path.buffer[..<end])
                else {
                    self.disconnect(path, path.online ? "数据格式错误" : "请在两台 Mac 使用同一版本")
                    return
                }
                path.buffer.removeSubrange(...end)
                path.last = self.now
                self.handle(frame, path)
                guard path.socket === c, !self.resetting else { return }
            }
            if done || error != nil || path.buffer.count > 1024 {
                self.disconnect(path, "连接中断，正在重试")
            } else {
                self.read(c, path)
            }
        }
    }
    private func handle(_ frame: Frame, _ path: Lane) {
        if !path.online {
            switch frame {
            case .hello(7, let peer) where path.peer == nil && (active == nil || active?.peer == peer):
                path.peer = peer
                control(.confirm(peer), path)
            case .confirm(session) where path.peer != nil:
                guard active == nil || active?.peer == path.peer else {
                    disconnect(path, "会话已更换，正在重试")
                    return
                }
                path.lastPong = now
                path.nextProbe = 0
                path.online = true
                if active == nil { select(path) } else { report(path) }
            default: disconnect(path, "请在两台 Mac 使用同一版本")
            }
            return
        }
        switch frame {
        case .ping(let n): control(.pong(n), path)
        case .pong(let n):
            guard let ms = path.timing.pong(n, at: stamp) else { return }
            #if TESTING
                if path === direct { directSample(ms) } else { sample(path === ble, ms) }
            #endif
            if ms < 2000 { path.lastPong = now }
            report(path)
            if path === active { latency(ms) }
        case .ack(let number):
            guard number >= 0, number <= sent else {
                disconnect(path, "确认序号异常")
                return
            }
            if let first = unacked.first, number >= first.number {
                let rescued =
                    !(lan.online && direct.online) && path !== active && number <= rescuedThrough
                    && first.created > switched
                    && now - switched >= 1.5 && now - first.created > 0.14
                unacked.removeFirst(number - first.number + 1)
                if rescued { select(path) }
                scheduleMotion()
            }
        case .event(let number, let packet):
            guard number > 0, number <= delivered + Self.window else {
                disconnect(path, "事件序号异常")
                return
            }
            #if TESTING
                if number <= delivered { duplicates += 1 } else if path === direct { directWins += 1 }
            #endif
            let epoch = session
            if number > delivered {
                waiting[number] = packet
                while let p = waiting.removeValue(forKey: delivered + 1) {
                    delivered += 1
                    received(p)
                    guard epoch == session, !resetting else { return }
                }
            }
            guard !path.ackQueued, let c = path.socket else { return }
            path.ackQueued = true
            let ackDelay = path === ble ? 0.012 : 0.004
            DispatchQueue.main.asyncAfter(deadline: .now() + ackDelay) { [weak self, weak c, weak path] in
                guard let self, let c, let path, path.socket === c else { return }
                path.ackQueued = false
                self.control(.ack(self.delivered), path)
            }
        default: disconnect(path, "会话协议错误")
        }
    }
    #if TESTING
        private(set) var duplicates = 0
        private(set) var directWins = 0
        var viaDirect: Bool { active === direct }
        func cutDirect(_ duration: Double) {
            advertiser?.cancel()
            advertiser = nil
            disconnect(direct, "测试断开直连")
            direct.retry = now + duration
        }
        var disableDirect = false
        var forceDirect = false
        var directSample: (Double) -> Void = { _ in }
        var directOnline: Bool { direct.online }
        func simulateQueueFull() { active?.pending = 256 }
        func simulateExpiredHeartbeat() { active?.lastPong = now - 3 }
        func cutLAN(_ duration: Double) {
            listener?.cancel()
            listener = nil
            disconnect(lan, "测试断开局域网")
            lan.retry = now + duration
        }
        func useRadio(_ on: Bool) {
            let path = on ? ble : lan
            if path.online { select(path) }
        }
        var confirmed: Bool { unacked.isEmpty && queuedMotion == nil }
        var sample: (Bool, Double) -> Void = { _, _ in }
        private var mutedUntil = 0.0
        func blackholeLAN(for duration: Double) { mutedUntil = now + duration }
    #endif
}
