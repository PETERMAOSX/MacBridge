// Standalone test only. No desktop input, no persistent credentials.
import Foundation
import Network

#if !TESTING
    #error("Use -DTESTING")
#endif
let server = CommandLine.arguments[1] == "mini"
let mode = CommandLine.arguments[2]
let key = PairKey(readLine()!)!
let p2p = mode.hasPrefix("peer")
let responsive = mode.contains("qos")
let port: NWEndpoint.Port = 49286
func params() -> NWParameters {
    let p = key.parameters()
    p.includePeerToPeer = p2p
    if responsive { p.serviceClass = .responsiveData }
    return p
}
func log(_ s: String) {
    print(s)
    fflush(stdout)
}
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
var listener: NWListener?
var browser: NWBrowser?
var connections = [String: NWConnection]()
var complete = false
final class Trial {
    let label: String
    let c: NWConnection
    var times = [Double]()
    var sent = 0
    var last: UInt64?
    var gaps = [Double]()
    var start: UInt64 = 0
    var timer: DispatchSourceTimer?
    init(_ label: String, _ c: NWConnection) {
        self.label = label
        self.c = c
    }
    func ready() {
        let path = c.currentPath
        log(
            "\(label) path \(path?.availableInterfaces.map{$0.name} ?? []) \(String(describing:path?.localEndpoint))"
        )
        read()
        if server { return }
        start = now()
        let t = DispatchSource.makeTimerSource(queue: .main)
        timer = t
        t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
        t.setEventHandler { [self] in
            let stamp = now()
            if stamp - start > 20_000_000_000 {
                t.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.finish() }
                return
            }
            if sent - times.count >= 64 { return }
            sent += 1
            var data = withUnsafeBytes(of: stamp.bigEndian) { Data($0) }
            data.append(Data(repeating: 0, count: 56))
            c.send(content: data, completion: .idempotent)
        }
        t.resume()
    }
    func read() {
        c.receive(minimumIncompleteLength: 64, maximumLength: 64) { [self] data, _, done, error in
            if let data, data.count == 64 {
                if server {
                    c.send(content: data, completion: .idempotent)
                } else {
                    let stamp = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.bigEndian
                    let end = now()
                    guard end >= stamp else { exit(5) }
                    if let last { gaps.append(Double(end - last) / 1e6) }
                    last = end
                    times.append(Double(end - stamp) / 1e6)
                }
            }
            if !done && error == nil {
                read()
            } else if server {
                connections.removeValue(forKey: label)
                if connections.isEmpty { complete = true }
            }
        }
    }
    func finish() {
        let v = times.sorted()
        if v.isEmpty {
            log(label + " no replies")
            return
        }
        log(
            String(
                format: "%@ sent=%d received=%d median=%.2f p95=%.2f p99=%.2f max=%.2f >50ms=%d gapMax=%.2f", label,
                sent, v.count, v[v.count / 2], v[(v.count - 1) * 95 / 100], v[(v.count - 1) * 99 / 100], v.last!,
                v.filter { $0 > 50 }.count, gaps.max() ?? 0))
        c.cancel()
        connections.removeValue(forKey: label)
        if connections.isEmpty { complete = true }
    }
}
func attach(_ c: NWConnection, _ label: String) {
    connections[label] = c
    c.stateUpdateHandler = { state in
        switch state {
        case .ready: Trial(label, c).ready()
        case .waiting(let e), .failed(let e): log("\(label) \(e)")
        default: break
        }
    }
    c.start(queue: .main)
}
if server {
    let l = try NWListener(using: params(), on: port)
    l.service = .init(name: key.service, type: Link.type)
    listener = l
    l.stateUpdateHandler = { log("listen \($0)") }
    var count = 0
    l.newConnectionHandler = { c in
        count += 1
        attach(c, "incoming-\(count)")
    }
    l.start(queue: .main)
} else if p2p {
    let p = NWParameters.tcp
    p.includePeerToPeer = true
    let b = NWBrowser(for: .bonjour(type: Link.type, domain: "local."), using: p)
    browser = b
    var tried = Set<String>()
    b.browseResultsChangedHandler = { results, _ in
        for r in results {
            guard case .service(let name, let type, let domain, _) = r.endpoint, name == key.service else {
                continue
            }
            for i in r.interfaces where tried.insert(i.name).inserted {
                log("discovered \(i.name)")
                let options = params()
                options.requiredInterface = i
                attach(
                    NWConnection(
                        to: .service(name: name, type: type, domain: domain, interface: i), using: options), i.name)
            }
        }
    }
    b.stateUpdateHandler = { log("browse \($0)") }
    b.start(queue: .main)
} else {
    attach(
        NWConnection(
            to: .service(name: key.service, type: Link.type, domain: "local.", interface: nil), using: params()),
        mode)
}
let end = Date().addingTimeInterval(server ? 37 : 33)
while !complete && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
if !complete {
    log("timeout")
    exit(3)
}
